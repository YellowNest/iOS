#!/usr/bin/env python3
"""Compile the production watch power model and parse the patched Swift files."""
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
watch = root / "Sources/WatchApp"
row = watch / "Home/MagicItemRow/WatchMagicViewRow.swift"
source = row.read_text()
model = source.split("enum HolkenWatchPower: Equatable {", 1)[1]
model = "enum HolkenWatchPower: Equatable {" + model.split("\nextension HolkenWatchPower {", 1)[0]
room_source = (watch / "Home/MagicItemRow/WatchFolderRow.swift").read_text()
room_model = "struct HolkenRoomSummary {" + room_source.split("struct HolkenRoomSummary {", 1)[1]
room_model = room_model.split("\n/// One authenticated state request", 1)[0]
glyph_model = source.split("// MARK: - Holken SVG silhouettes", 1)[1]
glyph_model = glyph_model.split("// MARK: - Native vector rendering", 1)[0]
tests = r'''
let cases: [(String?, Bool, HolkenWatchPower)] = [
    ("on", false, .on), ("off", false, .off), ("ON", false, .on),
    ("OFF", false, .off), (nil, false, .pending),
    ("unknown", false, .unavailable), ("unavailable", false, .unavailable),
    ("other", false, .pending), ("on", true, .stale), ("off", true, .stale),
    (nil, true, .stale), ("unavailable", true, .stale),
]
for (raw, stale, expected) in cases {
    let result = HolkenWatchPower.resolve(raw, stale: stale)
    precondition(result == expected, "Wrong state: \(String(describing: raw)) / \(stale)")
    precondition(result.isActive == (expected == .on))
    precondition(result.canControl == (expected == .on || expected == .off))
}
precondition(HolkenWatchPower.on.title == "På")
precondition(HolkenWatchPower.off.title == "Av")
print("PASS: 12 state cases, 24 active/control assertions, 2 labels")
precondition(HolkenWatchPower.on.subtitle(brightness: 42.6) == "På · 43 %")
precondition(HolkenWatchPower.on.subtitle(brightness: nil) == "På")
precondition(HolkenWatchPower.off.subtitle(brightness: 80) == "Av")
precondition(HolkenWatchPower.stale.subtitle(brightness: 80) == "Inaktuell")
precondition(HolkenWatchPower.on.subtitle(brightness: 150) == "På · 100 %")
precondition(HolkenWatchPower.on.subtitle(brightness: -1) == "På · 0 %")
precondition(HolkenWatchPower.on.subtitle(brightness: .nan) == "På")
precondition(HolkenWatchPower.on.subtitle(brightness: .infinity) == "På")
print("PASS: 8 brightness label assertions")
let rooms: [([String?], Int, Int, Bool, String)] = [
    ([], 0, 0, false, ""),
    (["off", "off"], 0, 0, false, "Släckt"),
    (["on", "off"], 1, 0, true, "1 av 2 tända"),
    (["on", "on"], 2, 0, true, "2 av 2 tända"),
    (["on", nil], 1, 1, true, "1 tänd · ?"),
    (["ON"], 1, 0, true, "Tänd"),
    (["OFF"], 0, 0, false, "Släckt"),
    (["off", "unavailable"], 0, 1, false, "Delvis okänd"),
    ([nil, "unknown"], 0, 2, false, "Status okänd"),
]
for (states, on, unknown, active, label) in rooms {
    let summary = HolkenRoomSummary(states: states)
    precondition(summary.total == states.count)
    precondition(summary.on == on)
    precondition(summary.unknown == unknown)
    precondition(summary.isActive == active)
    precondition(summary.hasUnknown == (unknown > 0))
    precondition(summary.title == label)
}
print("PASS: 9 room cases, 54 room assertions")
func light(_ id: String, _ state: String, _ members: [String] = []) -> [String: Any] {
    ["entity_id": id, "state": state, "attributes": ["entity_id": members]]
}
let payload = [
    light("light.room", "on", ["light.spots", "light.window"]),
    light("light.spots", "on", ["light.a", "light.b"]),
    light("light.a", "on"),
    light("light.b", "off"),
    light("light.window", "off"),
    light("light.unrelated", "on"),
    light("light.cycleA", "off", ["light.cycleB"]),
    light("light.cycleB", "off", ["light.cycleA"]),
    light("light.missing", "on", ["light.absent"]),
]
let roots: Set<String> = ["light.room", "light.spots", "light.a", "light.b", "light.window",
                          "light.cycleA", "light.missing", "light.notfound"]
let snapshot = HolkenRoomLightingSnapshot(entities: payload, roots: roots)
func check(_ ids: Set<String>, total: Int, on: Int, unknown: Int) {
    let summary = HolkenRoomSummary(states: snapshot.leafStates(for: ids))
    precondition(summary.total == total)
    precondition(summary.on == on)
    precondition(summary.unknown == unknown)
}
check(["light.room", "light.spots", "light.a", "light.window"], total: 3, on: 1, unknown: 0)
check(["light.spots"], total: 2, on: 1, unknown: 0)
check(["light.cycleA"], total: 1, on: 0, unknown: 1)
check(["light.missing", "light.notfound"], total: 2, on: 0, unknown: 2)
precondition(snapshot.records["light.unrelated"] == nil)
precondition(snapshot.covered == roots)
print("PASS: 14 group expansion assertions")
precondition(HolkenGlyphCatalog.source.count == 7)
precondition(HolkenGlyphCatalog.commands.count == 7)
for (key, commands) in HolkenGlyphCatalog.commands {
    precondition(commands.first?.code == "M", key)
    precondition(commands.last?.code == "Z", key)
    precondition(commands.count > 5, key)
}
let implicit = HolkenSVGParser.parse("M1 2 3 4H5V6Q7 8 9 10C1 2 3 4 5 6Z")
precondition(implicit?.map(\.code) == ["M", "L", "H", "V", "Q", "C", "Z"])
precondition(implicit?[1].values == [3, 4])
for bad in ["L1 2", "M1", "M1 2Z3", "M1 2A4 5", "M1 2<script>", "M1 2L1e99 1"] {
    precondition(HolkenSVGParser.parse(bad) == nil)
}
precondition(HolkenGlyphCatalog.key(entityID: "light.example_rum_fonsterlampa", icon: "mdi:lamp") == "table-lamp")
precondition(HolkenGlyphCatalog.key(entityID: "light.kok_fonsterlampa", icon: "mdi:lamp") == "window-lamp")
precondition(HolkenGlyphCatalog.key(entityID: "light.other", icon: "holken:globe-lamp") == "globe-lamp")
precondition(HolkenGlyphCatalog.key(entityID: "light.other", icon: "mdi:lamp") == nil)
print("PASS: 35 original SVG path and mapping assertions")
let originalHashes: [String: UInt32] = [
    "table-lamp": 0x275b13c9, "window-lamp": 0xd294015a,
    "pendant": 0x2a937dc2, "living-room-pendant": 0x30ed0672,
    "globe-lamp": 0x106db200, "nymane-spotlight": 0x0150565e,
    "daikin-sensira-ftxf35e": 0x2121ec94,
]
for (name, expected) in originalHashes {
    let path = HolkenGlyphCatalog.source[name]!
    let hash = path.utf8.reduce(UInt32(2166136261)) { ($0 ^ UInt32($1)) &* 16777619 }
    precondition(hash == expected, name)
}
print("PASS: 7 original path checksum assertions")
func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 0.00000001 }
let black = HolkenGlassTone(rgb: 0)
let white = HolkenGlassTone(rgb: 0xffffff)
precondition(black.mixed(with: white, weight: 0) == black)
precondition(black.mixed(with: white, weight: 1) == white)
precondition(black.mixed(with: white, weight: -1) == black)
precondition(black.mixed(with: white, weight: 2) == white)
precondition(near(black.mixed(with: white, weight: 0.26).red, 0.26))
precondition(near(HolkenGlassTone.active[0].red, (39 * 0.74 + 228 * 0.26) / 255))
precondition(near(HolkenGlassTone.active[1].green, (42 * 0.62 + 195 * 0.38) / 255))
precondition(near(HolkenGlassTone.active[2].blue, (37 * 0.70 + 107 * 0.30) / 255))
precondition(near(HolkenGlassTone.rim.red, (112 * 0.58 + 228 * 0.42) / 255))
precondition(near(HolkenGlassTone.rest.red, ((32 * 0.84 + 9 * 0.16) * 0.72 + 13 * 0.28) / 255))
print("PASS: 10 dark-glass material assertions")
'''
with tempfile.TemporaryDirectory() as temp:
    file = Path(temp) / "main.swift"
    binary = Path(temp) / "state-tests"
    file.write_text("import Foundation\n" + model + "\n" + room_model + "\n" + glyph_model + "\n" + tests)
    # Linux needs libm for Double.rounded() in the extracted production model.
    linker_flags = ["-Xlinker", "-lm"] if sys.platform.startswith("linux") else []
    subprocess.run(["swiftc", str(file), *linker_flags, "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
for path in [
    "Home/MagicItemRow/WatchMagicViewRow.swift",
    "Home/MagicItemRow/WatchMagicViewRowViewModel.swift",
    "Home/MagicItemRow/WatchFolderRow.swift",
    "Home/WatchHomeView.swift",
    "Home/WatchFolderContentView.swift",
    "Home/WatchHomeHeaderView.swift",
    "Home/EntityDetails/Light/WatchLightControlsView.swift",
    "Home/EntityDetails/Light/WatchLightControlsViewModel.swift",
    "Utilities/WatchEntityStatePoller.swift",
]:
    subprocess.run(["swiftc", "-frontend", "-parse", str(watch / path)], check=True)
    print("PARSE PASS:", path)
