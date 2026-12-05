"""Measure the section 16 CLI targets on an interactive Windows desktop (Python 3 + Tk)."""
import ctypes
from ctypes import wintypes
import json
from pathlib import Path
import statistics
import subprocess
import sys
import tempfile
import time
import uuid

ROOT = Path(__file__).resolve().parents[1]
BRIDGE = ROOT / "bin/zxbridge.exe"
SAMPLES = 5
KEYS = 64


def show_window(title):
    import tkinter as tk

    ctypes.windll.user32.SetProcessDPIAware()
    form = tk.Tk()
    form.title(title)
    form.overrideredirect(True)
    form.geometry("1920x1080+0+0")
    canvas = tk.Canvas(form, highlightthickness=0, bg="#192332")
    canvas.pack(fill="both", expand=True)
    for x in range(0, 1920, 64):
        canvas.create_rectangle(x, 20, x + 24, 1040, fill="#7cb6d2")
    form.lift()
    form.focus_force()
    form.after(60000, form.destroy)
    form.mainloop()


class MemoryCounters(ctypes.Structure):
    _fields_ = [
        ("cb", wintypes.DWORD), ("faults", wintypes.DWORD),
        ("peak_ws", ctypes.c_size_t), ("working_set", ctypes.c_size_t),
        ("other", ctypes.c_size_t * 6),
    ]


def measure(config, args):
    started = time.perf_counter()
    with subprocess.Popen([BRIDGE, *args, "--config", config, "--json"],
                          cwd=ROOT, stdout=subprocess.PIPE, stderr=subprocess.PIPE) as proc:
        # Keep a process handle for the Windows peak-working-set counter.
        open_process = ctypes.windll.kernel32.OpenProcess
        open_process.restype = wintypes.HANDLE
        handle = open_process(0x0410, False, proc.pid)
        if not handle:
            raise ctypes.WinError()
        try:
            stdout, stderr = proc.communicate(timeout=15)
            elapsed = (time.perf_counter() - started) * 1000
            memory = MemoryCounters()
            memory.cb = ctypes.sizeof(memory)
            if not ctypes.windll.psapi.GetProcessMemoryInfo(
                    wintypes.HANDLE(handle), ctypes.byref(memory), memory.cb):
                raise ctypes.WinError()
        finally:
            ctypes.windll.kernel32.CloseHandle(wintypes.HANDLE(handle))
    reply = json.loads(stdout)
    if proc.returncode or not reply["ok"]:
        raise RuntimeError((reply, stderr.decode("utf-8", "replace")))
    return elapsed, memory.peak_ws, reply


def main():
    title = "ZXBridge benchmark " + uuid.uuid4().hex
    scratch = ROOT / ".tmp"
    scratch.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=scratch) as directory:
        config = Path(directory) / "config.json"
        config.write_text(json.dumps({"defaultProfile": "bench", "profiles": {"bench": {
            "emulator": {"exe": sys.executable, "windowTitle": title},
            "output": {"dir": directory}}}}), encoding="utf-8")
        with subprocess.Popen([sys.executable, __file__, "--window", title]) as window:
            try:
                measure(config, ["wait-window", "--timeout-ms", "5000"])
                cases = {
                    "version": ["version"], "doctor": ["doctor"],
                    "config_and_launch_preview": ["launch", "--dry-run"],
                    "screenshot_png": ["screenshot"], "keys": [
                        "keys", "A", "--repeat", str(KEYS), "--delay-ms", "0", "--hold-ms", "0"],
                }
                report = {}
                for name, args in cases.items():
                    samples = [measure(config, args) for _ in range(SAMPLES)]
                    times = [s[0] for s in samples]
                    result = {"medianMs": round(statistics.median(times), 2),
                              "maxMs": round(max(times), 2),
                              "peakWorkingSetBytes": max(s[1] for s in samples)}
                    if name == "screenshot_png":
                        assert all((s[2]["width"], s[2]["height"]) == (1920, 1080) for s in samples)
                    if name == "keys":
                        assert all(len(s[2]["sent"]) == KEYS for s in samples)
                        result["medianMsPerKey"] = round(statistics.median(times) / KEYS, 3)
                    report[name] = result
                print(json.dumps({"runsPerCommand": SAMPLES, "results": report}, indent=2))
            finally:
                window.terminate()


if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[1] == "--window":
        show_window(sys.argv[2])
    else:
        main()
