import HAKit
import SFSafeSymbols
import Shared
import SwiftUI

/// Controls screen a light row pushes when its body is tapped: power, brightness and — when the
/// light supports it — color temperature. Lights without any of these capabilities never get
/// here; their row toggles directly. Pushed (not presented modally) to honor the row's chevron,
/// so it relies on the home screen's `NavigationStack` for the bar and back button.
struct WatchLightControlsView: View {
    @StateObject private var viewModel: WatchLightControlsViewModel

    /// The view model is built inside `StateObject`'s autoclosure, so creation (and its poller)
    /// is deferred until the screen is actually pushed.
    init(item: MagicItem, itemInfo: MagicItem.Info, initialEntity: HAEntity? = nil) {
        self._viewModel = .init(
            wrappedValue: WatchLightControlsViewModel(item: item, itemInfo: itemInfo, initialEntity: initialEntity)
        )
    }

    var body: some View {
        List {
            header
            if viewModel.isStale {
                staleWarning
            }
            // No controls until the first snapshot: a toggle rendered before the state is known
            // would show "off" for a light that may well be on.
            if holkenPower.canControl {
                Section {
                    Toggle(isOn: powerBinding) {
                        Text(verbatim: L10n.Watch.LightControls.power)
                    }
                    .tint(HolkenWatchPalette.gold)
                }
            }
            if holkenPower.canControl, viewModel.capabilities?.supportsBrightness == true {
                brightnessSection
            }
            if holkenPower.canControl, viewModel.capabilities?.supportsColor == true {
                colorSection
            }
            if holkenPower.canControl, viewModel.capabilities?.supportsColorTemp == true {
                colorTempSection
            }
        }
        .navigationTitle(Text(verbatim: viewModel.name))
        .watchNativeNavigationBar()
        .onAppear {
            viewModel.startStateUpdates()
        }
        .onDisappear {
            viewModel.stopStateUpdates()
        }
    }

    private var holkenPower: HolkenWatchPower {
        HolkenWatchPower.resolve(viewModel.entity?.state, stale: viewModel.isStale)
    }

    private var header: some View {
        Section {
            VStack(spacing: DesignSystem.Spaces.half) {
                if let key = HolkenGlyphCatalog.key(
                    entityID: viewModel.item.id,
                    icon: viewModel.item.customization?.icon ?? viewModel.itemInfo.iconName
                ), let commands = HolkenGlyphCatalog.commands[key] {
                    HolkenWatchGlyph(commands: commands)
                        .fill(holkenPower.accent)
                        .frame(width: 34, height: 34)
                        .accessibilityHidden(true)
                } else {
                    Image(uiImage: viewModel.icon.image(
                        ofSize: .init(width: 34, height: 34),
                        color: UIColor(holkenPower.accent)
                    ))
                }
                if holkenPower == .pending {
                    ProgressView().progressViewStyle(.circular)
                }
                Text(verbatim: holkenPower.title)
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundStyle(holkenPower.accent)
                    .multilineTextAlignment(.center)
                if holkenPower.canControl, let stateText = viewModel.stateText {
                    Text(verbatim: stateText)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                }
            }
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity)
            .background {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(holkenPower.isActive ? HolkenWatchPalette.activeSurface : HolkenWatchPalette.surface)
            }
            .animation(.easeInOut(duration: 0.20), value: holkenPower)
            .listRowBackground(Color.clear)
        }
    }

    private var staleWarning: some View {
        Label {
            Text(verbatim: L10n.Watch.EntityDetails.stale)
                .font(.caption2)
        } icon: {
            Image(systemSymbol: .exclamationmarkCircleFill)
                .symbolRenderingMode(.palette)
                .foregroundStyle(.black, .orange)
        }
    }

    private var brightnessSection: some View {
        Section {
            VStack(spacing: DesignSystem.Spaces.half) {
                WatchGradientSlider(
                    value: brightnessBinding,
                    range: 0 ... 100,
                    gradient: [HolkenWatchPalette.surface, HolkenWatchPalette.gold]
                )
                Text(verbatim: "\(Int(viewModel.brightnessPercentage))%")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .listRowBackground(Color.clear)
        } header: {
            Text(verbatim: L10n.Watch.LightControls.brightness)
        }
    }

    /// Vivid hues covering the color wheel — the watch-sized stand-in for the frontend's full
    /// color wheel. Tapping a swatch sends it as `rgb_color`.
    private static let colorPalette: [String] = [
        "#FF0000", "#FF7F00", "#FFBF00", "#FFFF00",
        "#7FFF00", "#00FF00", "#00FFBF", "#00FFFF",
        "#007FFF", "#0000FF", "#7F00FF", "#FF00FF",
    ]

    private var colorSection: some View {
        Section {
            LazyVGrid(
                columns: Array(
                    repeating: GridItem(.flexible(), spacing: DesignSystem.Spaces.one),
                    count: 4
                ),
                spacing: DesignSystem.Spaces.one
            ) {
                ForEach(Self.colorPalette, id: \.self) { hex in
                    Button {
                        viewModel.setColor(hex: hex)
                    } label: {
                        Circle()
                            .fill(Color(uiColor: .init(hex: hex)))
                            .frame(width: 32, height: 32)
                    }
                    .buttonStyle(.plain)
                }
            }
            .listRowBackground(Color.clear)
        } header: {
            Text(verbatim: L10n.Watch.LightControls.color)
        }
    }

    private var colorTempSection: some View {
        Section {
            VStack(spacing: DesignSystem.Spaces.half) {
                // Warm-to-cool, matching how Home Assistant's frontend paints the same control.
                WatchGradientSlider(
                    value: colorTempBinding,
                    range: viewModel.colorTempRange,
                    gradient: [
                        Color(uiColor: .init(hex: "#FFA757")),
                        .white,
                        Color(uiColor: .init(hex: "#BFDDFF")),
                    ]
                )
                Text(verbatim: "\(Int(viewModel.colorTempKelvin)) K")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .listRowBackground(Color.clear)
        } header: {
            Text(verbatim: L10n.Watch.LightControls.temperature)
        }
    }

    private var powerBinding: Binding<Bool> {
        Binding(
            get: { viewModel.isOn },
            set: { viewModel.setPower($0) }
        )
    }

    private var brightnessBinding: Binding<Double> {
        Binding(
            get: { viewModel.brightnessPercentage },
            set: { viewModel.setBrightness($0) }
        )
    }

    private var colorTempBinding: Binding<Double> {
        Binding(
            get: { viewModel.colorTempKelvin },
            set: { viewModel.setColorTemp($0) }
        )
    }
}

#Preview {
    MaterialDesignIcons.register()
    let item = MagicItem(id: "light.living_room", serverId: "1", type: .entity)
    let info = MagicItem.Info(
        id: "1-light.living_room",
        name: "Living room",
        iconName: "mdi:lightbulb"
    )
    let entity = try? HAEntity(
        entityId: "light.living_room",
        state: "on",
        lastChanged: Date(timeIntervalSinceNow: -600),
        lastUpdated: Date(timeIntervalSinceNow: -60),
        attributes: [
            "friendly_name": "Living room",
            "supported_color_modes": ["color_temp", "xy"],
            "brightness": 128,
            "color_temp_kelvin": 3200,
            "min_color_temp_kelvin": 2000,
            "max_color_temp_kelvin": 6500,
        ],
        context: .init(id: "", userId: "", parentId: "")
    )
    // In the app this screen is pushed by a row inside the home's NavigationStack.
    return NavigationStack {
        WatchLightControlsView(item: item, itemInfo: info, initialEntity: entity)
    }
}
