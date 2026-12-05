from pathlib import Path
import hashlib
import json
import plistlib
import re
import sqlite3
import subprocess
import time
from run import cmd, d, h, start, snap, match

app = d / "install/BitSpring.app"
contents = app / "Contents"
old_binary = contents / "MacOS/hifi-desktop"
swift_binary = contents / "MacOS/BitSpring"
support = h / "Library/Application Support/dev.local.hifi"
baseline = json.loads((d / "seed-before.json").read_text())
core_names = ["library", "playlists", "marks", "eq"]
expected = {name: json.loads((support / (name + ".json")).read_text()) for name in core_names}
assert all(expected[k] == baseline[k] for k in ("library", "playlists", "marks"))
assert not (support / "ui-settings.json").exists()
assert old_binary.is_file() and not swift_binary.exists()

def executable_pids(path):
    processes = subprocess.check_output(["ps", "-Ao", "pid=,comm="], text=True).splitlines()
    return [int(process.split()[0]) for process in processes if process.strip().endswith(str(path))]

def web_settings():
    db = next((h / "Library/WebKit/dev.local.hifi").rglob("localstorage.sqlite3"))
    with sqlite3.connect(f"file:{db}?mode=ro", uri=True) as conn:
        decoded = {}
        for name, value in conn.execute("SELECT key, value FROM ItemTable"):
            if isinstance(value, bytes):
                value = value.decode("utf-16le")
            try:
                value = json.loads(value)
            except ValueError:
                pass
            decoded[name] = value
        return decoded

def wait_for(poll, label, seconds=40):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        value = poll()
        if value:
            return value
        time.sleep(0.45)
    raise RuntimeError(label)

process = start("tauri", old_binary.name)
success = False
try:
    def find_offer():
        if process.poll() is not None:
            raise RuntimeError(f"Tauri exited {process.returncode}")
        try:
            tree = snap("update-offer")
        except subprocess.CalledProcessError:
            return None
        if "Version 0.27.3 is available" in tree and "Install and restart" in tree:
            return tree
        return None
    offer = wait_for(find_offer, "No private update offer in Tauri; inspect update-offer.txt", 45)
    if "You have 0.27.2" not in offer:
        raise RuntimeError("unexpected original version text")
    WebKit = web_settings()
    (d / "web-before.json").write_text(json.dumps(WebKit, indent=2) + "\n")
    assert WebKit["shuffle"] is True and WebKit["repeat"] == "all"
    print("Tauri 0.27.2 proposed 0.27.3 using the private feed", flush=True)

    click = cmd("press", match(offer, r"AXButton \| Install and restart"))
    print("Install and restart:", click.strip(), flush=True)
    new_pids = wait_for(lambda: executable_pids(swift_binary) if process.poll() is not None else None,
                        "Swift did not auto-restart; inspect tauri.log.", 80)
    assert len(new_pids) == 1
    new = new_pids[0]
    (d / "pid").write_text(str(new))
    info = plistlib.loads((contents/"Info.plist").read_bytes())
    actual_sha = hashlib.file_digest(swift_binary.open("rb"), "sha256").hexdigest()
    reported_sha = json.loads((d.parent/"candidate-metadata.log").read_text().split("\n",1)[1])["executableSHA256"]
    assert actual_sha == reported_sha
    assert info["CFBundleShortVersionString"] == "0.27.3" and info["CFBundleIdentifier"] == "dev.local.hifi"
    subprocess.run(["codesign", "--verify", "--strict", "--deep", "--all-architectures", app], check=True)
    wait_for(lambda: (support/"ui-settings.json").is_file(), "Swift did not write migrated settings", 20)
    native_settings = json.loads((support/"ui-settings.json").read_text())
    (d/"swift-settings.json").write_text(json.dumps(native_settings, indent=2)+"\n")
    result = {
        "from": "0.27.2",
        "to": info["CFBundleShortVersionString"],
        "oldPID": process.pid,
        "swiftPID": new,
        "executableSHA256": actual_sha,
        "unchangedCoreFiles": [name for name, values in expected.items() if json.loads((support/(name+".json")).read_text())==values],
        "matchedWebPrefs": [key for key,value in WebKit.items() if key in native_settings and native_settings[key] == value],
        "differentOrMissingWebPrefs": {key: {"tauri": value, "swift": native_settings.get(key)} for key,value in WebKit.items() if key not in native_settings or native_settings[key]!=value},
    }
    (d/"result.json").write_text(json.dumps(result, indent=2)+"\n")
    print(json.dumps(result, indent=2), flush=True)
    for _ in range(12):
        ui = snap("swift-ui")
        if "Library" in ui and "Now Playing" in ui:
            break
        time.sleep(0.45)
    print("Swift UI snapshot captured", flush=True)
    success = True
finally:
    if not success:
        for exe in (old_binary, swift_binary):
            for pid in executable_pids(exe):
                (d/"pid").write_text(str(pid))
                try:
                    cmd("quit")
                except subprocess.CalledProcessError:
                    pass
