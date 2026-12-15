import Foundation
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
            if let key = HolkenGlyphCatalog.key(
                entityID: viewModel.item.id,
                icon: viewModel.item.customization?.icon ?? viewModel.itemInfo.iconName
            ), let commands = HolkenGlyphCatalog.commands[key] {
                HolkenWatchGlyph(commands: commands)
                    .fill(Color(uiColor: holkenIconColor))
                    .frame(width: size, height: size)
                    .accessibilityHidden(true)
            } else {
                Image(uiImage: viewModel.icon.image(
                    ofSize: .init(width: size, height: size),
                    color: holkenIconColor
                ))
                .foregroundStyle(Color(uiColor: holkenIconColor))
            }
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

/// sRGB color mixing shared with the Holken dark-glass CSS material.
struct HolkenGlassTone: Equatable {
    let red: Double
    let green: Double
    let blue: Double

    init(rgb: UInt32) {
        red = Double((rgb >> 16) & 255) / 255
        green = Double((rgb >> 8) & 255) / 255
        blue = Double(rgb & 255) / 255
    }

    private init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    func mixed(with other: Self, weight: Double) -> Self {
        let w = min(1, max(0, weight))
        return Self(
            red: red * (1 - w) + other.red * w,
            green: green * (1 - w) + other.green * w,
            blue: blue * (1 - w) + other.blue * w
        )
    }

    static let gold = Self(rgb: 0xE4C36B)
    static let active = [
        Self(rgb: 0x27313A).mixed(with: gold, weight: 0.26),
        Self(rgb: 0x1F2A33).mixed(with: gold, weight: 0.38),
        Self(rgb: 0x151D25).mixed(with: gold, weight: 0.30),
    ]
    static let rest = Self(rgb: 0x202020)
        .mixed(with: Self(rgb: 0x090E13), weight: 0.16)
        .mixed(with: Self(rgb: 0x0D141A), weight: 0.28)
    static let rim = Self(rgb: 0x708392).mixed(with: gold, weight: 0.42)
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

extension HolkenGlassTone {
    var color: Color { Color(red: red, green: green, blue: blue) }
}

enum HolkenWatchPalette {
    static let gold = Color(red: 228.0 / 255, green: 195.0 / 255, blue: 107.0 / 255)
    static let muted = Color(red: 0.57, green: 0.59, blue: 0.63)
    static let warning = Color(red: 0.94, green: 0.59, blue: 0.30)
    static let surface = HolkenGlassTone.rest.color
    static let activeSurface = HolkenGlassTone.active[1].color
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
                            shape.fill(LinearGradient(
                                stops: [
                                    .init(color: HolkenGlassTone.active[0].color, location: 0),
                                    .init(color: HolkenGlassTone.active[1].color, location: 0.53),
                                    .init(color: HolkenGlassTone.active[2].color, location: 1),
                                ],
                                startPoint: .topLeading, endPoint: .bottomTrailing
                            ))
                        }
                    }
                    .overlay {
                        shape.fill(RadialGradient(
                            colors: [.white.opacity(active ? 0.18 : 0.09), .clear],
                            center: UnitPoint(x: 0.35, y: 0),
                            startRadius: 0, endRadius: compact ? 25 : 45
                        ))
                    }
                    .overlay {
                        shape.fill(LinearGradient(
                            colors: [.white.opacity(active ? 0.03 : 0.025), .clear, .black.opacity(0.13)],
                            startPoint: .top, endPoint: .bottom
                        ))
                    }
                    .allowsHitTesting(false)
            }
            .overlay {
                shape.strokeBorder(
                    active ? HolkenGlassTone.rim.color.opacity(0.85) : Color.white.opacity(0.05),
                    lineWidth: 1
                )
                .allowsHitTesting(false)
            }
            .clipShape(shape)
            .shadow(color: active ? HolkenWatchPalette.gold.opacity(0.22) : .black.opacity(0.22),
                    radius: active ? 5 : 2, x: 0, y: 1)
            .contentShape(shape)
            .animation(.easeInOut(duration: 0.20), value: active)
    }
}

// MARK: - Holken SVG silhouettes

/// Restricted absolute SVG path grammar used by the bundled Holken artwork.
/// No HTML, remote SVG, script, or unsupported command is interpreted.
struct HolkenSVGCommand: Equatable {
    let code: String
    let values: [Double]
}

enum HolkenSVGParser {
    static func parse(_ source: String) -> [HolkenSVGCommand]? {
        let pattern = #"[MLHVQCZ]|[-+]?(?:[0-9]+\.?[0-9]*|\.[0-9]+)(?:[eE][-+]?[0-9]+)?"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let input = source as NSString
        let matches = regex.matches(in: source, range: NSRange(location: 0, length: input.length))
        var previousEnd = 0
        var tokens: [String] = []
        for match in matches {
            let gap = input.substring(with: NSRange(location: previousEnd, length: match.range.location - previousEnd))
            guard gap.allSatisfy({ $0.isWhitespace || $0 == "," }) else { return nil }
            tokens.append(input.substring(with: match.range))
            previousEnd = NSMaxRange(match.range)
        }
        let tail = input.substring(from: previousEnd)
        guard tail.allSatisfy({ $0.isWhitespace || $0 == "," }),
              tokens.first == "M" else { return nil }
        let arity = ["M": 2, "L": 2, "H": 1, "V": 1, "Q": 4, "C": 6, "Z": 0]
        var commands: [HolkenSVGCommand] = []
        var index = 0
        var code = ""
        while index < tokens.count {
            if arity[tokens[index]] != nil {
                code = tokens[index]
                index += 1
            }
            guard let count = arity[code], index + count <= tokens.count else { return nil }
            let values = tokens[index ..< index + count].compactMap { Double($0) }
            guard values.count == count, values.allSatisfy({ $0.isFinite && abs($0) <= 1024 }) else { return nil }
            commands.append(HolkenSVGCommand(code: code, values: values))
            index += count
            // SVG interprets coordinate pairs following a move as implicit line commands.
            if code == "M" { code = "L" }
            if code == "Z" { code = "" }
        }
        return commands
    }
}

enum HolkenGlyphCatalog {
    // Original 24×24 paths from Holken's holken-device-icons.js.
    static let source: [String: String] = [
        "table-lamp": "M8.1866 1H15.8134L18.3676 12.9491H12.9755V21.3508H16.1504V23H7.8496V21.3508H11.0245V12.9491H5.6324L8.1866 1Z",
        "window-lamp": "M11.38 1.2Q12 0.96 12.62 1.2V2.05C16.9 2.36 20.25 6.03 20.3 10.45H13.25V12.65Q13.25 12.95 12.95 12.95H12.65V21.45H16.35V22.65H7.65V21.45H11.35V12.95H11.05Q10.75 12.95 10.75 12.65V10.45H3.7C3.75 6.03 7.1 2.36 11.38 2.05V1.2Z",
        "pendant": "M10.118 7.3H11.35V3.1H12.65V7.3H13.882C13.903 8.568 14.039 10.008 14.54 10.827C15.325 11.968 17.123 12.486 19.37 13.639C21.566 14.757 22.475 15.656 22.925 17.765L23.5 20.9H0.5L1.075 17.765C1.525 15.656 2.434 14.757 4.63 13.639C6.877 12.486 8.675 11.968 9.46 10.827C9.961 10.008 10.097 8.568 10.118 7.3Z",
        "living-room-pendant": "M11.59 2.65H12.41V7.92H11.59V2.65ZM10.86 5.85Q10.54 7.02 10.36 9.62C10.15 12.62 10.36 15.41 10.77 17.86C9.67 17.02 8.48 16.97 7.03 17.42Q6.05 16.51 5.51 15.65C4.12 13.55 3.85 9.91 5.01 8.19C6.05 6.76 8.52 5.92 10.86 5.85ZM4.93 7.55Q2.73 9.14 2.59 11.46C2.45 13.74 3.65 16.13 5.88 17.91L4.01 18.59C2.12 17.55 0.88 15.81 0.85 13.65C0.82 10.94 2.53 8.4 4.93 7.55ZM13.14 5.85C15.48 5.92 17.95 6.76 18.99 8.19C20.15 9.91 19.88 13.55 18.49 15.65Q17.95 16.51 16.97 17.42C15.52 16.97 14.33 17.02 13.23 17.86C13.64 15.41 13.85 12.62 13.64 9.62Q13.46 7.02 13.14 5.85ZM19.07 7.55C21.47 8.4 23.18 10.94 23.15 13.65C23.12 15.81 21.88 17.55 19.99 18.59L18.12 17.91C20.35 16.13 21.55 13.74 21.41 11.46Q21.27 9.14 19.07 7.55ZM9.25 17.62 8.94 18.18 5.51 17.76 6.85 17.26Q8.07 16.73 9.25 17.62ZM9.02 18.13 9.2 18.77 4.85 19.13 4.01 18.36Q6.5 17.82 9.02 18.13ZM9.28 18.87 9.88 19.34 6.64 20.24Q5.92 20.02 5.33 19.53ZM10 19.42 11.14 19.77 9.39 21.06Q8.49 21.02 7.66 20.66ZM11.11 19.75 11.83 19.79 11.56 21.27Q10.84 21.31 10.05 21.12ZM14.75 17.62Q15.93 16.73 17.15 17.26L18.49 17.76L15.06 18.18L14.75 17.62ZM14.98 18.13Q17.5 17.82 19.99 18.36L19.15 19.13L14.8 18.77L14.98 18.13ZM14.72 18.87 18.67 19.53Q18.08 20.02 17.36 20.24L14.12 19.34L14.72 18.87ZM14 19.42 16.34 20.66Q15.51 21.02 14.61 21.06L12.86 19.77L14 19.42ZM12.89 19.75 13.95 21.12Q13.16 21.31 12.44 21.27L12.17 19.79L12.89 19.75ZM8.94 18.48H8.94C8.94 17.66262 10.31001 17 12 17C13.68999 17 15.06 17.66262 15.06 18.48C15.06 19.29738 13.68999 19.96 12 19.96C10.31001 19.96 8.94 19.29738 8.94 18.48ZM9.85 18.48C9.85 18.90526 10.81259 19.25 12 19.25C13.18741 19.25 14.15 18.90526 14.15 18.48C14.15 18.05474 13.18741 17.71 12 17.71C10.81259 17.71 9.85 18.05474 9.85 18.48Z",
        "globe-lamp": "M7.05 19.65C2.95489 17.39155 0.90768 12.64765 2.07373 8.11876C3.23979 3.58987 7.32341 0.42448 12 0.42448C16.67659 0.42448 20.76021 3.58987 21.92627 8.11876C23.09232 12.64765 21.04511 17.39155 16.95 19.65L7.05 19.65ZM6.8 20.55H17.2V22.6H6.8V20.55Z",
        "nymane-spotlight": "M2.1 5.79C2.1 4.21599 6.53238 2.94 12 2.94C17.46762 2.94 21.9 4.21599 21.9 5.79L21.9 7.28C21.9 8.85401 17.46762 10.13 12 10.13C6.53238 10.13 2.1 8.85401 2.1 7.28L2.1 5.79ZM2.45 6.59V7.31C2.45 5.77465 6.72568 4.53 12 4.53C17.27432 4.53 21.55 5.77465 21.55 7.31L21.55 6.59C21.55 5.05465 17.27432 3.81 12 3.81C6.72568 3.81 2.45 5.05465 2.45 6.59ZM4.15 8.86H8.25V9.33C8.25 9.88 7.34 10.27 6.2 10.27C5.06 10.27 4.15 9.88 4.15 9.33V8.86ZM10.15 9.12H14.25V10.6C14.25 11.15 13.34 11.54 12.2 11.54C11.06 11.54 10.15 11.15 10.15 10.6L10.15 9.12ZM15.75 8.86H19.85V9.33C19.85 9.88 18.94 10.27 17.8 10.27C16.66 10.27 15.75 9.88 15.75 9.33V8.86ZM5.76 9.7H6.64V11.21H5.76V9.7ZM11.76 10.98H12.64V12.49H11.76V10.98ZM17.36 9.7H18.24V11.21H17.36V9.7ZM3.28973 10.8752C3.50984 10.35665 4.76804 10.39462 6.1 10.96C7.43196 11.52538 8.33329 12.40408 8.11318 12.92263L6.01886 17.85654C5.68869 18.63436 4.34127 18.80658 3.00932 18.24119C1.67736 17.67581 0.86525 16.58693 1.19541 15.80911L3.28973 10.8752ZM1.67408 16.01229C1.42375 16.60201 2.08629 17.44744 3.15389 17.90061C4.22149 18.35378 5.28987 18.24308 5.5402 17.65336C5.79052 17.06363 5.12798 16.2182 4.06038 15.76504C2.99278 15.31187 1.9244 15.42256 1.67408 16.01229ZM2.42889 16.33269H2.42889C2.53031 16.09375 3.14005 16.12397 3.79078 16.40018C4.44151 16.6764 4.88681 17.09402 4.78538 17.33296C4.68396 17.5719 4.07422 17.54168 3.42349 17.26546C2.77276 16.98924 2.32747 16.57162 2.42889 16.33269ZM9.50107 13.00777C9.55017 12.44658 10.75852 12.09389 12.2 12.22C13.64148 12.34611 14.77023 12.90328 14.72113 13.46447L14.25398 18.80407C14.18033 19.64585 12.95208 20.22601 11.5106 20.0999C10.06912 19.97379 8.96027 19.18915 9.03392 18.34737L9.50107 13.00777ZM9.55194 18.3927C9.4961 19.03091 10.38746 19.63022 11.54285 19.73131C12.69823 19.83239 13.68012 19.39696 13.73596 18.75875C13.79179 18.12054 12.90043 17.52122 11.74505 17.42014C10.58966 17.31905 9.60777 17.75448 9.55194 18.3927ZM10.36882 18.46416V18.46416C10.39144 18.20558 10.98068 18.0459 11.68491 18.10751C12.38914 18.16912 12.9417 18.4287 12.91908 18.68728C12.89645 18.94587 12.30722 19.10555 11.60298 19.04393C10.89875 18.98232 10.34619 18.72275 10.36882 18.46416ZM15.88682 12.92263C15.66671 12.40408 16.56804 11.52538 17.9 10.96C19.23196 10.39462 20.49016 10.35665 20.71027 10.8752L22.80459 15.80911C23.13475 16.58693 22.32264 17.67581 20.99068 18.24119C19.65873 18.80658 18.31131 18.63436 17.98114 17.85654L15.88682 12.92263ZM18.4598 17.65336C18.71013 18.24308 19.77851 18.35378 20.84611 17.90061C21.91371 17.44744 22.57625 16.60201 22.32592 16.01229C22.0756 15.42256 21.00722 15.31187 19.93962 15.76504C18.87202 16.2182 18.20948 17.06363 18.4598 17.65336ZM19.21462 17.33296C19.11319 17.09402 19.55849 16.6764 20.20922 16.40018C20.85995 16.12397 21.46969 16.09375 21.57111 16.33269C21.67253 16.57162 21.22724 16.98924 20.57651 17.26546C19.92578 17.54168 19.31604 17.5719 19.21462 17.33296Z",
        "daikin-sensira-ftxf35e": "M2.55 7.45H21.45Q22.08 7.45 22.16 8.06L22.72 11.57C22.93 13.07 22.67 14.66 22.02 15.96Q21.82 16.4 21.33 16.4H2.67Q2.18 16.4 1.98 15.96C1.33 14.66 1.07 13.07 1.28 11.57L1.84 8.06Q1.92 7.45 2.55 7.45Z M2.45 11.68 2.49 12.02C7.62 12.49 16.38 12.49 21.51 12.02L21.55 11.68C16.39 12.12 7.61 12.12 2.45 11.68Z M2.68 13.04 2.96 14.85Q3.02 15.13 3.32 15.13H19.27Q19.57 15.13 19.63 14.85L19.91 13.04Z M3.1 13.38H19.49L19.27 14.77H3.32Z M20.51 13.83Q20.51 14.02 20.7 14.02H21.28Q21.47 14.02 21.47 13.83Q21.47 13.64 21.28 13.64H20.7Q20.51 13.64 20.51 13.83Z M20.51 14.64Q20.51 14.83 20.7 14.83H21.06Q21.25 14.83 21.25 14.64Q21.25 14.45 21.06 14.45H20.7Q20.51 14.45 20.51 14.64Z",
    ]

    static let commands: [String: [HolkenSVGCommand]] = source.compactMapValues(HolkenSVGParser.parse)

    /// An explicit Holken icon wins. Otherwise only known device patterns select an original
    /// silhouette. Unrecognised items continue using their existing native icon.
    static func key(entityID: String, icon: String) -> String? {
        let icon = icon.lowercased().replacingOccurrences(of: "_", with: "-")
        if icon.hasPrefix("holken:") {
            let name = String(icon.dropFirst("holken:".count))
            return source[name] == nil ? nil : name
        }
        let id = entityID.lowercased()
        if id.hasPrefix("light.") {
            if id.hasSuffix("_rum_fonsterlampa") { return "table-lamp" }
            if id.hasSuffix("kok_fonsterlampa") || id.hasSuffix("vardagsrum_fonsterlampa") {
                return "window-lamp"
            }
            if id.hasSuffix("kok_koksbord") { return "pendant" }
            if id.hasSuffix("vardagsrum_soffbord") { return "living-room-pendant" }
            if id.hasSuffix("hall_klotlampa") || icon == "phu:ikea-fado" { return "globe-lamp" }
            if id.hasSuffix("hall_spots") || icon == "phu:ceiling-fugato-three-alt" {
                return "nymane-spotlight"
            }
        }
        if id == "climate.luftvarmepump" { return "daikin-sensira-ftxf35e" }
        return nil
    }
}

// MARK: - Native vector rendering

struct HolkenWatchGlyph: Shape {
    let commands: [HolkenSVGCommand]

    func path(in rect: CGRect) -> Path {
        let scale = min(rect.width, rect.height) / 24
        let offset = CGPoint(x: rect.midX - 12 * scale, y: rect.midY - 12 * scale)
        func point(_ x: Double, _ y: Double) -> CGPoint {
            CGPoint(x: offset.x + CGFloat(x) * scale, y: offset.y + CGFloat(y) * scale)
        }
        var path = Path()
        var x = 0.0
        var y = 0.0
        var startX = 0.0
        var startY = 0.0
        for command in commands {
            let v = command.values
            switch command.code {
            case "M":
                x = v[0]; y = v[1]; startX = x; startY = y
                path.move(to: point(x, y))
            case "L":
                x = v[0]; y = v[1]
                path.addLine(to: point(x, y))
            case "H":
                x = v[0]
                path.addLine(to: point(x, y))
            case "V":
                y = v[0]
                path.addLine(to: point(x, y))
            case "Q":
                x = v[2]; y = v[3]
                path.addQuadCurve(to: point(x, y), control: point(v[0], v[1]))
            case "C":
                x = v[4]; y = v[5]
                path.addCurve(to: point(x, y), control1: point(v[0], v[1]), control2: point(v[2], v[3]))
            case "Z":
                path.closeSubpath()
                x = startX; y = startY
            default: break
            }
        }
        return path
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
