#!/usr/bin/env python3
"""Compile the production watch power model and parse the patched Swift files."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
watch = root / "Sources/WatchApp"
row = watch / "Home/MagicItemRow/WatchMagicViewRow.swift"
source = row.read_text()
model = source.split("enum HolkenWatchPower: Equatable {", 1)[1]
model = "enum HolkenWatchPower: Equatable {" + model.split("\nextension HolkenWatchPower {", 1)[0]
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
    precondition(result == expected, "Wrong state: \\(String(describing: raw)) / \\(stale)")
    precondition(result.isActive == (expected == .on))
    precondition(result.canControl == (expected == .on || expected == .off))
}
precondition(HolkenWatchPower.on.title == "På")
precondition(HolkenWatchPower.off.title == "Av")
print("PASS: 12 state cases, 24 active/control assertions, 2 labels")
'''
with tempfile.TemporaryDirectory() as temp:
    file = Path(temp) / "main.swift"
    binary = Path(temp) / "state-tests"
    file.write_text(model + "\n" + tests)
    subprocess.run(["swiftc", str(file), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
for path in [
    "Home/MagicItemRow/WatchMagicViewRow.swift",
    "Home/MagicItemRow/WatchFolderRow.swift",
    "Home/WatchHomeView.swift",
    "Home/WatchFolderContentView.swift",
    "Home/WatchHomeHeaderView.swift",
    "Home/EntityDetails/Light/WatchLightControlsView.swift",
    "Utilities/WatchEntityStatePoller.swift",
]:
    subprocess.run(["swiftc", "-frontend", "-parse", str(watch / path)], check=True)
    print("PARSE PASS:", path)
