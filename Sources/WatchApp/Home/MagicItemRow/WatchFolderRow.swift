import Foundation
import SFSafeSymbols
import Shared
import SwiftUI

struct WatchFolderRow: View {
    let item: MagicItem
    let itemInfo: MagicItem.Info
    var layout: WatchLayout = .list
    @Environment(\.watchNavigate) private var navigate
    @ObservedObject private var roomStates = HolkenRoomStateStore.shared
    @State private var observationID = UUID()

    private var lightKeys: Set<HolkenRoomEntityKey> {
        Set((item.items ?? []).compactMap { child in
            guard child.type == .entity, child.domain == .light, !child.serverId.isEmpty else { return nil }
            return HolkenRoomEntityKey(serverID: child.serverId, entityID: child.id)
        })
    }

    private var roomSummary: HolkenRoomSummary {
        HolkenRoomSummary(states: lightKeys.map { roomStates.state(for: $0) })
    }

    private var roomAccent: Color {
        if roomSummary.isActive { return HolkenWatchPalette.gold }
        if roomSummary.hasUnknown { return HolkenWatchPalette.warning }
        return lightKeys.isEmpty ? HolkenWatchPalette.gold : HolkenWatchPalette.muted
    }

    private var roomSubtitle: String {
        lightKeys.isEmpty ? "\(item.items?.count ?? 0) enheter" : roomSummary.title
    }

    var body: some View {
        Button {
            navigate(.folder(item.id))
        } label: {
            label
        }
        .modify { view in
            if layout == .grid {
                view.holkenWatchTileStyle(active: roomSummary.isActive)
            } else {
                view
                    .frame(maxWidth: .infinity)
                    .watchHomeItemRowStyle(tint: backgroundForWatchItem)
            }
        }
        .onAppear { roomStates.observe(observationID, keys: lightKeys) }
        .onChange(of: lightKeys) { keys in roomStates.observe(observationID, keys: keys) }
        .onDisappear { roomStates.remove(observationID) }
    }

    @ViewBuilder
    private var label: some View {
        if layout == .grid {
            gridIcon
        } else {
            WatchHomeItemLabel(
                name: item.name(info: itemInfo),
                subtitle: roomSubtitle,
                textColor: textColor,
                icon: { iconView },
                accessory: {
                    Image(systemSymbol: .chevronRight)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            )
        }
    }

    private var iconColor: UIColor {
        if !lightKeys.isEmpty { return UIColor(roomAccent) }
        if let hex = item.customization?.iconColor {
            .init(hex: hex)
        } else {
            .white
        }
    }

    private var iconView: some View {
        VStack {
            Image(uiImage: item.icon(info: itemInfo).image(
                ofSize: .init(width: 24, height: 24),
                color: iconColor
            ))
            .foregroundStyle(Color(uiColor: iconColor))
            .padding()
        }
        .watchRowIconContainer(color: iconColor)
    }

    private var gridIcon: some View {
        VStack(spacing: 3) {
            Image(uiImage: item.icon(info: itemInfo).image(
                ofSize: .init(width: 29, height: 29),
                color: UIColor(roomAccent)
            ))
            Text(verbatim: item.name(info: itemInfo))
                .font(.system(size: 11, weight: .semibold))
                .lineLimit(2)
                .minimumScaleFactor(0.75)
                .multilineTextAlignment(.center)
                .foregroundStyle(.white)
            Text(verbatim: roomSubtitle)
                .font(.system(size: 9))
                .foregroundStyle(lightKeys.isEmpty ? HolkenWatchPalette.muted : roomAccent)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .padding(5)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .accessibilityLabel(Text(item.name(info: itemInfo)))
        .accessibilityValue(Text(roomSubtitle))
    }

    private var textColor: Color {
        if let textColor = item.customization?.textColor {
            .init(uiColor: .init(hex: textColor))
        } else {
            .white
        }
    }

    private var backgroundForWatchItem: Color? {
        if !lightKeys.isEmpty {
            return roomSummary.isActive ? HolkenWatchPalette.activeSurface : HolkenWatchPalette.surface
        }
        if let backgroundColor = item.customization?.backgroundColor {
            Color(uiColor: .init(hex: backgroundColor))
        } else {
            nil
        }
    }
}

// MARK: - Room lighting status

struct HolkenRoomEntityKey: Hashable {
    let serverID: String
    let entityID: String
}

struct HolkenRoomSummary {
    let total: Int
    let on: Int
    let unknown: Int

    init(states: [String?]) {
        total = states.count
        on = states.filter { $0 == "on" }.count
        unknown = states.filter { $0 != "on" && $0 != "off" }.count
    }

    var isActive: Bool { on > 0 }
    var hasUnknown: Bool { unknown > 0 }

    var title: String {
        if total == 0 { return "" }
        if on > 0 {
            return unknown > 0 ? "\(on) tända · ?" : "\(on) av \(total) tända"
        }
        if unknown == total { return "Status okänd" }
        if unknown > 0 { return "Delvis okänd" }
        return "Släckt"
    }
}

/// One authenticated state request per server, shared by every visible room tile.
/// Retains only the requested lighting states, never the entire HA response.
/// All observations and published updates run on the main queue.
final class HolkenRoomStateStore: ObservableObject {
    static let shared = HolkenRoomStateStore()

    private struct Snapshot {
        let states: [String: String]
        let receivedAt: Date
    }

    @Published private var snapshots: [String: Snapshot] = [:]
    private var observers: [UUID: Set<HolkenRoomEntityKey>] = [:]
    private var requests: [String: UUID] = [:]
    private var timer: Timer?
    private let interval: TimeInterval = 15
    private let maximumAge: TimeInterval = 30

    private init() {}

    func state(for key: HolkenRoomEntityKey) -> String? {
        guard let snapshot = snapshots[key.serverID],
              Date().timeIntervalSince(snapshot.receivedAt) < maximumAge else { return nil }
        return snapshot.states[key.entityID]
    }

    func observe(_ id: UUID, keys: Set<HolkenRoomEntityKey>) {
        if keys.isEmpty {
            remove(id)
            return
        }
        guard observers[id] != keys else { return }
        observers[id] = keys
        if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
                self?.refresh()
            }
        }
        // Coalesce multiple tile appearances into a single server request.
        DispatchQueue.main.async { [weak self] in self?.refresh(onlyMissing: true) }
    }

    func remove(_ id: UUID) {
        observers.removeValue(forKey: id)
        if observers.isEmpty {
            timer?.invalidate()
            timer = nil
            requests.removeAll()
            snapshots.removeAll()
        }
    }

    private var wanted: [String: Set<String>] {
        var result: [String: Set<String>] = [:]
        for keys in observers.values {
            for key in keys {
                result[key.serverID, default: []].insert(key.entityID)
            }
        }
        return result
    }

    private func refresh(onlyMissing: Bool = false) {
        let wanted = wanted
        let now = Date()
        let expired = snapshots.filter { now.timeIntervalSince($0.value.receivedAt) >= maximumAge }
        for serverID in expired.keys { snapshots.removeValue(forKey: serverID) }

        for (serverID, ids) in wanted {
            if requests[serverID] != nil { continue }
            if onlyMissing, let snapshot = snapshots[serverID],
               ids.isSubset(of: Set(snapshot.states.keys)) { continue }
            guard let server = Current.servers.all.first(where: { $0.identifier.rawValue == serverID }) else {
                continue
            }
            let request = UUID()
            requests[serverID] = request
            Task {
                let payload = try? await HomeAssistantRESTClient.sendForJSON(
                    server: server, path: ["states"], timeout: 8
                )
                let entities = payload as? [[String: Any]]
                // The response contains all accessible states; filter before caching it.
                var values: [String: String] = [:]
                if let entities {
                    for entity in entities {
                        if let id = entity["entity_id"] as? String, ids.contains(id),
                           let state = entity["state"] as? String {
                            values[id] = state
                        }
                    }
                }
                let success = entities != nil
                DispatchQueue.main.async { [weak self] in
                    self?.finish(serverID: serverID, request: request, values: success ? values : nil)
                }
            }
        }
    }

    private func finish(serverID: String, request: UUID, values: [String: String]?) {
        guard requests[serverID] == request else { return }
        requests.removeValue(forKey: serverID)
        guard let ids = wanted[serverID] else {
            snapshots.removeValue(forKey: serverID)
            return
        }
        if let values {
            snapshots[serverID] = Snapshot(
                states: values.filter { ids.contains($0.key) },
                receivedAt: Date()
            )
        } else {
            // A failed request must not paint a room as confidently on or off.
            snapshots.removeValue(forKey: serverID)
        }
    }
}

#Preview("List") {
    MaterialDesignIcons.register()
    return List {
        WatchFolderRow(
            item: .init(
                id: "folder1",
                serverId: "",
                type: .folder,
                customization: .init(iconColor: "#03A9F4"),
                displayText: "Living Room"
            ),
            itemInfo: .init(
                id: "folder1",
                name: "Living Room",
                iconName: "mdi:folder",
                customization: .init(iconColor: "#03A9F4")
            )
        )
    }
}

#Preview("Grid") {
    MaterialDesignIcons.register()
    return List {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 60), spacing: DesignSystem.Spaces.one)],
            spacing: DesignSystem.Spaces.one
        ) {
            WatchFolderRow(
                item: .init(
                    id: "folder1",
                    serverId: "",
                    type: .folder,
                    customization: .init(iconColor: "#03A9F4"),
                    displayText: "Living Room"
                ),
                itemInfo: .init(
                    id: "folder1",
                    name: "Living Room",
                    iconName: "mdi:folder",
                    customization: .init(iconColor: "#03A9F4")
                ),
                layout: .grid
            )
        }
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets())
    }
}
