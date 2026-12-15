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
        roomStates.summary(for: lightKeys)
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
            return .init(hex: hex)
        }
        return .white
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
            return Color(uiColor: .init(hex: backgroundColor))
        }
        return nil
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
        let normalized = states.map { $0?.lowercased() }
        on = normalized.filter { $0 == "on" }.count
        unknown = normalized.filter { $0 != "on" && $0 != "off" }.count
    }

    var isActive: Bool { on > 0 }
    var hasUnknown: Bool { unknown > 0 }

    var title: String {
        if total == 0 { return "" }
        if on > 0 {
            if unknown > 0 { return on == 1 ? "1 tänd · ?" : "\(on) tända · ?" }
            return total == 1 ? "Tänd" : "\(on) av \(total) tända"
        }
        if unknown == total { return "Status okänd" }
        if unknown > 0 { return "Delvis okänd" }
        return "Släckt"
    }
}

/// A group's exposed entity_id attribute is the only membership information we trust.
struct HolkenRoomLightRecord {
    let state: String
    let members: [String]
}

/// Pure, testable room expansion. Keeps only selected light entities and their dependencies.
struct HolkenRoomLightingSnapshot {
    let records: [String: HolkenRoomLightRecord]
    let covered: Set<String>

    init(entities: [[String: Any]], roots: Set<String>) {
        var all: [String: HolkenRoomLightRecord] = [:]
        for entity in entities {
            guard let id = entity["entity_id"] as? String, id.hasPrefix("light."),
                  let state = entity["state"] as? String else { continue }
            let attributes = entity["attributes"] as? [String: Any]
            let raw = attributes?["entity_id"]
            let members = (raw as? [String] ?? (raw as? String).map { [$0] } ?? [])
                .filter { $0.hasPrefix("light.") }
            all[id] = HolkenRoomLightRecord(state: state.lowercased(), members: members)
        }

        // Iterative traversal terminates even with cyclic group configurations.
        var seen = Set<String>()
        var queue = Array(roots)
        var selected: [String: HolkenRoomLightRecord] = [:]
        while let id = queue.popLast() {
            guard seen.insert(id).inserted, let record = all[id] else { continue }
            selected[id] = record
            queue.append(contentsOf: record.members)
        }
        records = selected
        covered = roots
    }

    /// Count each exposed leaf entity at most once in a room; unknown leaves remain unknown.
    /// A missing group definition is not guessed, and a cycle is explicitly unknown.
    func leafStates(for roots: Set<String>) -> [String?] {
        var leaves: [String: String] = [:]
        var finished = Set<String>()
        var visiting = Set<String>()
        func visit(_ id: String) {
            if visiting.contains(id) {
                leaves[id] = "unknown"
                return
            }
            guard finished.insert(id).inserted else { return }
            guard let record = records[id] else {
                leaves[id] = "unknown"
                return
            }
            guard !record.members.isEmpty else {
                leaves[id] = record.state
                return
            }
            visiting.insert(id)
            for member in record.members.sorted() { visit(member) }
            visiting.remove(id)
        }
        for root in roots.sorted() { visit(root) }
        return leaves.keys.sorted().map { leaves[$0] }
    }
}

/// One authenticated state request per server, shared by every visible room tile.
/// Retains only selected light states and group dependencies, not the entire HA response.
/// Observations and published updates run on the main queue.
final class HolkenRoomStateStore: ObservableObject {
    static let shared = HolkenRoomStateStore()

    private struct Snapshot {
        let lighting: HolkenRoomLightingSnapshot
        let receivedAt: Date
    }

    private struct Request {
        let id: UUID
        let startedAt: Date
    }

    @Published private var snapshots: [String: Snapshot] = [:]
    private var observers: [UUID: Set<HolkenRoomEntityKey>] = [:]
    private var requests: [String: Request] = [:]
    private var timer: Timer?
    private let interval: TimeInterval = 15
    private let maximumAge: TimeInterval = 30
    private let requestDeadline: TimeInterval = 25

    private init() {}

    func summary(for keys: Set<HolkenRoomEntityKey>) -> HolkenRoomSummary {
        let groups = Dictionary(grouping: keys, by: \.serverID)
        var states: [String?] = []
        for (serverID, entries) in groups {
            let ids = Set(entries.map(\.entityID))
            if let snapshot = snapshots[serverID],
               Date().timeIntervalSince(snapshot.receivedAt) < maximumAge {
                states += snapshot.lighting.leafStates(for: ids)
            } else {
                states += Array(repeating: nil, count: ids.count)
            }
        }
        return HolkenRoomSummary(states: states)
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
        DispatchQueue.main.async { [weak self] in self?.refresh(onlyMissing: true) }
    }

    func remove(_ id: UUID) {
        observers.removeValue(forKey: id)
        let activeServers = Set(wanted.keys)
        for serverID in Array(snapshots.keys) where !activeServers.contains(serverID) {
            snapshots.removeValue(forKey: serverID)
        }
        for serverID in Array(requests.keys) where !activeServers.contains(serverID) {
            requests.removeValue(forKey: serverID)
        }
        if observers.isEmpty {
            timer?.invalidate()
            timer = nil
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
            if let request = requests[serverID],
               now.timeIntervalSince(request.startedAt) < requestDeadline { continue }
            requests.removeValue(forKey: serverID)
            if onlyMissing, let snapshot = snapshots[serverID],
               ids.isSubset(of: snapshot.lighting.covered) { continue }
            guard let server = Current.servers.all.first(where: { $0.identifier.rawValue == serverID }) else {
                snapshots.removeValue(forKey: serverID)
                continue
            }
            let request = UUID()
            requests[serverID] = Request(id: request, startedAt: now)
            Task {
                let payload = try? await HomeAssistantRESTClient.sendForJSON(
                    server: server, path: ["states"], timeout: 8
                )
                let lighting = (payload as? [[String: Any]]).map {
                    HolkenRoomLightingSnapshot(entities: $0, roots: ids)
                }
                DispatchQueue.main.async { [weak self] in
                    self?.finish(serverID: serverID, request: request, lighting: lighting)
                }
            }
        }
    }

    private func finish(serverID: String, request: UUID, lighting: HolkenRoomLightingSnapshot?) {
        guard requests[serverID]?.id == request else { return }
        requests.removeValue(forKey: serverID)
        guard let ids = wanted[serverID] else {
            snapshots.removeValue(forKey: serverID)
            return
        }
        if let lighting {
            snapshots[serverID] = Snapshot(lighting: lighting, receivedAt: Date())
            // A room may have appeared while the request was in flight. Fill the new coverage
            // once; a missing entity in a successful response is already covered as unknown.
            if !ids.isSubset(of: lighting.covered) { refresh(onlyMissing: true) }
        } else {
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
