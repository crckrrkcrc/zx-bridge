"""Verify Win+Tab placement on an interactive Windows 11 desktop."""
import argparse
import ctypes
import json
from pathlib import Path
import shutil
import subprocess
import tempfile
import time
import uuid

root = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("emulator_dir", type=Path, help="UnrealSpeccy Spectrum 48K directory")
args = parser.parse_args()
api = ctypes.CDLL(str(root / "bin/VirtualDesktopAccessor.dll"))
api.GetWindowDesktopNumber.argtypes = [ctypes.c_void_p]

def names():
    result = []
    for index in range(api.GetDesktopCount()):
        name = ctypes.create_string_buffer(65536)
        if api.GetDesktopName(index, name, len(name)) != 1:
            raise RuntimeError("Cannot read desktop name")
        result.append(name.value.decode())
    return result

def wait_current(index):
    limit = time.monotonic() + 5
    while api.GetCurrentDesktopNumber() != index:
        if time.monotonic() >= limit:
            raise RuntimeError("Desktop switch timed out")
        time.sleep(0.1)

def run(*arguments, error=None):
    with (work / "response.json").open("w+b") as output:
        p = subprocess.run([root / "bin/zxbridge.exe", *map(str, arguments), "--config", config, "--json"],
                           stdout=output, cwd=root, timeout=25)
        output.seek(0)
        data = json.load(output)
    if error:
        if not p.returncode or data.get("error", {}).get("code") != error:
            raise RuntimeError(data)
    elif p.returncode or not data["ok"]:
        raise RuntimeError(data)
    return data

(root / ".tmp").mkdir(exist_ok=True)
work = Path(tempfile.mkdtemp(prefix="taskview-", dir=root / ".tmp"))
runtime = work / "emulator"
runtime.mkdir()
for path in args.emulator_dir.iterdir():
    if path.is_file():
        shutil.copyfile(path, runtime / path.name)
config = work / "config.json"
state = work / "state.json"
profile = {"emulator": {"exe": str(runtime / "emul.exe"), "workingDir": str(runtime),
                        "windowTitle": "UnrealSpeccy", "arguments": ["-i", "unreal.ini", "{file}"]},
           "output": {"dir": str(work), "stateFile": str(state)}}
config.write_text(json.dumps({"defaultProfile": "test", "profiles": {"test": profile}}))
desk = "ZXBridge-test-" + uuid.uuid4().hex[:10]
original = api.GetCurrentDesktopNumber()
initial_count = api.GetDesktopCount()
assert original >= 0 and initial_count > 0
try:
    launch = ["launch", "--desktop", desk, "--file", root / "tests/fixtures/keyboard.sna"]
    assert run(*launch, "--dry-run")["wouldLaunch"]["desktop"] == desk
    assert desk not in names()
    result = run(*launch)
    index = names().index(desk)
    assert result["desktop"] == desk and api.GetWindowDesktopNumber(result["window"]["hwnd"]) == index
    assert api.GetCurrentDesktopNumber() == original and index != original
    assert run(*launch, "--reuse")["pid"] == result["pid"]
    run("screenshot", "--out", work / "inactive.png", error="DESKTOP_INACTIVE")
    run("keys", "Enter", error="DESKTOP_INACTIVE")
    assert not (work / "inactive.png").exists()
    reset = run("reset")
    assert reset["desktop"] == desk and api.GetWindowDesktopNumber(reset["window"]["hwnd"]) == index
    assert api.GetDesktopCount() == initial_count + 1 and api.GetCurrentDesktopNumber() == original
    assert api.GoToDesktopNumber(index) == 1
    wait_current(index)
    run("wait-image", "--golden", "tests/golden/before-enter.png", "--crop", "312,232,312,232")
    run("keys", "Enter", "--hold-ms", "350")
    run("wait-image", "--golden", "tests/golden/after-enter.png", "--crop", "312,232,312,232")
finally:
    try:
        if state.exists():
            run("kill")
    finally:
        all_names = names()
        if desk in all_names:
            index = all_names.index(desk)
            if api.GetCurrentDesktopNumber() == index:
                if api.GoToDesktopNumber(original) != 1:
                    raise RuntimeError("Cannot restore original desktop")
                wait_current(original)
            if api.RemoveDesktop(index, original) != 1:
                raise RuntimeError("Cannot remove test desktop")
print("PASS: named desktop placement, reuse, reset, capture and keyboard input")
