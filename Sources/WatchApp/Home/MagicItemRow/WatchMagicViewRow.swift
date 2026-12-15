import SFSafeSymbols
import Shared
import SwiftUI

struct WatchMagicViewRow: View {
    @StateObject private var viewModel: WatchMagicViewRowViewModel
    @Environment(\.watchNavigate) private var navigate
    private let subtitle: String?
    private let areaName: String?
    private let layout: WatchLayout
    private let compactScene: Bool

    init(
        item: MagicItem,
        itemInfo: MagicItem.Info,
        subtitle: String? = nil,
        areaName: String? = nil,
        layout: WatchLayout = .list,
        compactScene: Bool = false
    ) {
        self._viewModel = .init(wrappedValue: .init(item: item, itemInfo: itemInfo))
        self.subtitle = subtitle
        self.areaName = areaName
        self.layout = layout
        self.compactScene = compactScene
    }

    var body: some View {
        // The confirmation dialog and alerts hang off this per-row container (not a shared parent
        // list): which button triggers them depends on the row variant below.
        Group {
            if layout == .grid, viewModel.item.type == .entity, viewModel.item.domain == .light {
                holkenLightGridControl
            } else if let rowDestination = viewModel.wholeRowNavigationDestination {
                // Locks, climate and vacuums: the whole row (icon included) opens their screen, in both
                // layouts.
                Button {
                    navigate(rowDestination)
                } label: {
                    label
                }
            } else if layout == .list, let controlsDestination = viewModel.controlsDestination {
                // Two sibling tap targets — the icon toggles, the body opens the controls
                // screen. Not wrapped in a row `Button`: SwiftUI doesn't support nested buttons.
                splitControlsLabel(destination: controlsDestination)
            } else {
                Button {
                    if layout == .grid, holkenIsPower {
                        holkenToggle()
                    } else {
                        viewModel.executeItem()
                    }
                } label: {
                    label
                }
            }
        }
        .confirmationDialog(
            L10n.Watch.Home.Run.Confirmation.title(viewModel.item.name(info: viewModel.itemInfo)),
            isPresented: $viewModel.showConfirmationDialog,
            actions: {
                Button(action: {
                    viewModel.confirmationAction()
                }, label: {
                    Text(verbatim: L10n.yesLabel)
                })
                Button(action: {}, label: {
                    Text(verbatim: L10n.cancelLabel)
                })
                .tint(.red)
            }
        )
        .alert(
            Text(verbatim: L10n.Watch.Home.Unsupported.title),
            isPresented: $viewModel.showUnsupportedAlert
        ) {
            Button(role: .cancel) {} label: { Text(verbatim: L10n.okLabel) }
        } message: {
            Text(verbatim: L10n.Watch.Home.Unsupported.message(viewModel.domainName))
        }
        .onAppear {
            viewModel.startStateUpdates()
        }
        .onDisappear {
            viewModel.stopStateUpdates()
        }
        .modify { view in
            if layout == .grid {
                view.holkenWatchTileStyle(active: holkenActive, compact: compactScene)
            } else {
                view
                    .frame(maxWidth: .infinity)
                    .watchHomeItemRowStyle(tint: backgroundForWatchItem)
            }
        }
        .onChange(of: viewModel.state) { newValue in
            // TODO: On watchOS 10 this can be replaced by '.sensoryFeedback' modifier
            let currentDevice = WKInterfaceDevice.current()
            switch newValue {
            case .success:
                currentDevice.play(.success)
            case .failure:
                currentDevice.play(.failure)
            case .loading:
                currentDevice.play(.click)
            default:
                break
            }
        }
        // Full screen (not an alert) so the failure reason — and what to do about it — stays
        // readable on the small display.
        .fullScreenCover(isPresented: Binding(
            get: { viewModel.errorMessage != nil },
            set: { if !$0 { viewModel.errorMessage = nil } }
        )) {
            MagicItemExecutionErrorView(
                itemName: viewModel.item.name(info: viewModel.itemInfo),
                message: viewModel.errorMessage ?? "",
                onDismiss: { viewModel.errorMessage = nil }
            )
        }
        // Sensors run nothing when tapped: they open their own read-only details screen instead.
        // (A capable light's or a climate's controls screen is not a sheet — the row pushes it.)
        .sheet(isPresented: $viewModel.showDetails) {
            WatchEntityDetailsView(viewModel: .init(item: viewModel.item, itemInfo: viewModel.itemInfo))
        }
        // Developer "Verbose item execution": a live log of the run, dismissed explicitly so the
        // steps stay readable after the execution finishes.
        .fullScreenCover(isPresented: $viewModel.showTrace) {
            if let trace = viewModel.trace {
                MagicItemExecutionTraceView(
                    trace: trace,
                    itemName: viewModel.item.name(info: viewModel.itemInfo)
                ) {
                    viewModel.showTrace = false
                }
            }
        }
    }

    @ViewBuilder
    private var label: some View {
        if layout == .grid {
            gridIcon
                .animation(.bouncy, value: viewModel.state)
        } else {
            WatchHomeItemLabel(
                name: viewModel.item.name(info: viewModel.itemInfo),
                subtitle: subtitleToDisplay,
                textColor: textColor,
                icon: { iconToDisplay.animation(.bouncy, value: viewModel.state) },
                accessory: {
                    // Rows that navigate as a whole (locks, climate, vacuums) show the same chevron as
                    // folders.
                    if viewModel.wholeRowNavigationDestination != nil {
                        Image(systemSymbol: .chevronRight)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }
            )
        }
    }

    /// A capable entity (light, cover, fan) splits the row in two sibling tap targets: the icon
    /// keeps toggling while the row body pushes its controls screen — the chevron promises a
    /// push, so it must not be presented modally. The pushed screen resolves in `WatchHomeView`'s
    /// destination registration.
    private func splitControlsLabel(destination: WatchHomeNavigation) -> some View {
        WatchHomeItemLabel(
            name: viewModel.item.name(info: viewModel.itemInfo),
            subtitle: subtitleToDisplay,
            textColor: textColor,
            icon: { iconToDisplay.animation(.bouncy, value: viewModel.state) },
            accessory: {
                // Same chevron as folder rows: the row body navigates somewhere.
                Image(systemSymbol: .chevronRight)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            },
            onIconTap: { viewModel.executeItem() },
            onBodyTap: { navigate(destination) }
        )
    }

    /// A row whose domain reports a meaningful state leads with it, followed by the server name the
    /// caller passes (multi-server configs only). The domains whose state says nothing about what
    /// the item controls — a script's last-triggered time, an automation's enabled flag — show where
    /// the item lives instead: server and area, whichever exist.
    private var subtitleToDisplay: String? {
        let parts = viewModel.displaysState ? [viewModel.stateText, subtitle] : [subtitle, areaName]
        let combined = parts.compactMap { $0 }.joined(separator: " • ")
        return combined.isEmpty ? nil : combined
    }

    private var iconToDisplay: some View {
        VStack {
            stateIcon(size: 24)
                .padding()
        }
        .watchRowIconContainer(color: holkenIconColor)
        .overlay(alignment: .bottomTrailing) {
            staleStateBadge
        }
    }

    private var gridIcon: some View {
        VStack(spacing: 3) {
            stateIcon(size: compactScene ? 21 : 29)
            Text(verbatim: viewModel.item.name(info: viewModel.itemInfo))
                .font(.system(size: compactScene ? 10 : 11, weight: .semibold))
                .foregroundStyle(holkenIsPower && !holkenActive ? HolkenWatchPalette.muted : textColor)
                .lineLimit(compactScene ? 1 : 2)
                .minimumScaleFactor(0.75)
                .multilineTextAlignment(.center)
            if !compactScene, let status = holkenStatusText {
                Text(verbatim: status)
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(holkenIsPower ? holkenPower.accent : HolkenWatchPalette.muted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
        }
        .padding(5)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .accessibilityLabel(Text(viewModel.item.name(info: viewModel.itemInfo)))
        .accessibilityValue(Text(verbatim: holkenStatusText ?? ""))
        .overlay(alignment: .bottomTrailing) { staleStateBadge }
    }

    private var holkenIsPower: Bool {
        viewModel.item.type == .entity && (viewModel.item.domain == .light || viewModel.item.domain == .switch)
    }

    private var holkenPower: HolkenWatchPower {
        HolkenWatchPower.resolve(viewModel.liveEntity?.state, stale: viewModel.isStateStale)
    }

    private var holkenActive: Bool { holkenIsPower && holkenPower.isActive }

    private var holkenIconColor: UIColor {
        if compactScene { return UIColor(HolkenWatchPalette.gold) }
        guard holkenIsPower else { return viewModel.iconColor }
        return UIColor(holkenPower.accent)
    }

    private var holkenStatusText: String? {
        if holkenIsPower {
            let brightness = viewModel.item.domain == .light
                ? viewModel.liveEntity.flatMap { LightCapabilities(entity: $0).brightnessPercentage }
                : nil
            return holkenPower.subtitle(brightness: brightness)
        }
        return viewModel.displaysState ? viewModel.stateText : nil
    }

    private func holkenToggle() {
        guard holkenPower.canControl, viewModel.state == .idle else { return }
        viewModel.executeItem()
    }

    // Exclusive recognition keeps the short press from running after a long press.
    private var holkenLightGridControl: some View {
        gridIcon
            .gesture(
                LongPressGesture(minimumDuration: 0.45).exclusively(before: TapGesture())
                    .onEnded { value in
                        switch value {
                        case .first(true): holkenToggle()
                        case .second: navigate(.lightControls(viewModel.item))
                        default: break
                        }
                    }
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(viewModel.item.name(info: viewModel.itemInfo)))
            .accessibilityValue(Text(verbatim: holkenStatusText ?? holkenPower.title))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { navigate(.lightControls(viewModel.item)) }
            .accessibilityAction(named: Text("Växla belysning")) { holkenToggle() }
    }

    /// Warns that the displayed state may be outdated (no successful refresh recently).
    @ViewBuilder
    private var staleStateBadge: some View {
        if viewModel.isStateStale {
            Image(systemSymbol: .exclamationmarkCircleFill)
                .symbolRenderingMode(.palette)
                .foregroundStyle(.black, .orange)
                .font(.system(size: 12))
        }
    }

    @ViewBuilder
    private func stateIcon(size: CGFloat) -> some View {
        switch viewModel.state {
        case .idle:
            Image(uiImage: viewModel.icon.image(
                ofSize: .init(width: size, height: size),
                color: holkenIconColor
            ))
            .foregroundStyle(Color(uiColor: holkenIconColor))
        case .loading:
            ProgressView()
                .progressViewStyle(.circular)
                .frame(width: size, height: size)
                .shadow(color: .white, radius: 10)
        case .success:
            Image(systemSymbol: .checkmarkCircleFill)
                .font(.system(size: size))
                .foregroundStyle(.white)
        case .failure:
            Image(systemSymbol: .xmarkCircle)
                .font(.system(size: size))
                .foregroundStyle(.white)
        }
    }

    private var textColor: Color {
        if let textColor = viewModel.itemInfo.customization?.textColor {
            .init(uiColor: .init(hex: textColor))
        } else {
            .white
        }
    }

    private var backgroundForWatchItem: Color? {
        if holkenIsPower {
            return holkenActive ? HolkenWatchPalette.activeSurface : HolkenWatchPalette.surface
        }
        if let backgroundColor = viewModel.itemInfo.customization?.backgroundColor {
            return Color(uiColor: .init(hex: backgroundColor))
        }
        return nil
    }
}

// MARK: - Holken native watch design system

enum HolkenWatchPower: Equatable {
    case on, off, pending, unavailable, stale

    static func resolve(_ state: String?, stale: Bool) -> Self {
        if stale { return .stale }
        switch state?.lowercased() {
        case "on": return .on
        case "off": return .off
        case "unknown", "unavailable": return .unavailable
        default: return .pending
        }
    }

    var isActive: Bool { self == .on }

    var canControl: Bool { self == .on || self == .off }

    func subtitle(brightness: Double?) -> String {
        guard isActive, let brightness, brightness.isFinite else { return title }
        let bounded = min(100, max(0, brightness))
        return "\(title) · \(Int(bounded.rounded())) %"
    }

    var title: String {
        switch self {
        case .on: return "På"
        case .off: return "Av"
        case .pending: return "Hämtar"
        case .unavailable: return "Otillgänglig"
        case .stale: return "Inaktuell"
        }
    }
}

extension HolkenWatchPower {
    var accent: Color {
        switch self {
        case .on: return HolkenWatchPalette.gold
        case .unavailable, .stale: return HolkenWatchPalette.warning
        case .off, .pending: return HolkenWatchPalette.muted
        }
    }
}

enum HolkenWatchPalette {
    static let gold = Color(red: 228.0 / 255, green: 195.0 / 255, blue: 107.0 / 255)
    static let muted = Color(red: 0.57, green: 0.59, blue: 0.63)
    static let warning = Color(red: 0.94, green: 0.59, blue: 0.30)
    static let surface = Color(red: 0.095, green: 0.10, blue: 0.115)
    static let activeSurface = Color(red: 0.19, green: 0.15, blue: 0.085)
}

extension View {
    func holkenWatchTileStyle(active: Bool, compact: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: compact ? 12 : 16, style: .continuous)
        return buttonStyle(.plain)
            .frame(maxWidth: .infinity)
            .aspectRatio(1, contentMode: .fit)
            .frame(minHeight: 44)
            .background {
                shape.fill(HolkenWatchPalette.surface)
                    .overlay {
                        if active {
                            shape.fill(RadialGradient(
                                colors: [HolkenWatchPalette.gold.opacity(0.32), HolkenWatchPalette.activeSurface],
                                center: .top, startRadius: 0, endRadius: 85
                            ))
                        }
                    }
                    .allowsHitTesting(false)
            }
            .overlay {
                shape.strokeBorder(
                    active ? HolkenWatchPalette.gold.opacity(0.38) : Color.white.opacity(0.08),
                    lineWidth: 1
                )
                .allowsHitTesting(false)
            }
            .clipShape(shape)
            .contentShape(shape)
            .animation(.easeInOut(duration: 0.20), value: active)
    }
}

#Preview {
    MaterialDesignIcons.register()
    return List {
        WatchMagicViewRow(
            item: .init(id: "1", serverId: "1", type: .script),
            itemInfo: .init(
                id: "1",
                name: "New script",
                iconName: "mdi:door-closed-lock",
                customization: .init(backgroundColor: "#ff00ff")
            )
        )
        WatchMagicViewRow(
            item: .init(id: "scene.one", serverId: "1", type: .scene),
            itemInfo: .init(id: "1", name: "New scene", iconName: "earth")
        )
        // No state worth showing: the subtitle carries where the item lives instead.
        WatchMagicViewRow(
            item: .init(id: "automation.bedroom_light_control", serverId: "1", type: .entity),
            itemInfo: .init(id: "1", name: "Bedroom light", iconName: "mdi:ceiling-light"),
            subtitle: "Home",
            areaName: "Bedroom"
        )
        WatchMagicViewRow(
            item: .init(id: "sensor.living_room_temperature", serverId: "1", type: .entity),
            itemInfo: .init(id: "1", name: "Living room temperature", iconName: "mdi:thermometer")
        )
        WatchMagicViewRow(
            item: .init(id: "light.kitchen", serverId: "1", type: .entity),
            itemInfo: .init(id: "1", name: "Kitchen light", iconName: "mdi:lightbulb")
        )
        WatchMagicViewRow(
            item: .init(id: "climate.living_room", serverId: "1", type: .entity),
            itemInfo: .init(id: "1", name: "Living room thermostat", iconName: "mdi:thermostat")
        )
    }
    .background(Color.red)
}
