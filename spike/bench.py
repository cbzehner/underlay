#!/usr/bin/env python3
"""Automated A/B hardware benchmark harness for DesktopSpike."""

from __future__ import annotations

import json
import os
import re
import subprocess
import sys
import time
from pathlib import Path

DIR = Path(__file__).resolve().parent
BIN = DIR / "DesktopSpike"
SRC = DIR / "DesktopSpike.swift"


def ensure_built():
    if not BIN.exists() or SRC.stat().st_mtime > BIN.stat().st_mtime:
        clean_env = {
            k: v for k, v in os.environ.items()
            if k not in ("SDKROOT", "DEVELOPER_DIR", "MACOSX_DEPLOYMENT_TARGET")
        }
        subprocess.run(
            [
                "/usr/bin/swiftc", "-O", "-swift-version", "5",
                "-framework", "AppKit",
                "-framework", "CoreGraphics",
                "-framework", "CoreText",
                "-framework", "CoreVideo",
                "-framework", "IOSurface",
                "-framework", "Metal",
                "-framework", "QuartzCore",
                str(SRC), "-o", str(BIN),
            ],
            env=clean_env,
            check=True,
        )


def parse_size_mb(tok: str) -> float:
    tok = tok.strip().rstrip("+-")
    m = re.match(r"^([0-9.]+)([KMGTP]?)$", tok)
    if not m:
        return 0.0
    val = float(m.group(1))
    unit = m.group(2)
    scale = {"": 1 / 1048576, "K": 1 / 1024, "M": 1.0, "G": 1024.0, "T": 1048576.0}
    return round(val * scale.get(unit, 1.0), 2)


def get_ws_pid() -> int:
    out = subprocess.check_output(["pgrep", "-x", "WindowServer"], text=True).strip()
    return int(out.splitlines()[0])


def sample_top(pid: int) -> dict:
    out = subprocess.check_output(
        ["top", "-l", "2", "-s", "1", "-pid", str(pid), "-stats", "pid,cpu,idlew,mem"],
        text=True,
        stderr=subprocess.DEVNULL,
    )
    lines = [ln.strip() for ln in out.splitlines() if ln.strip()]
    for ln in reversed(lines):
        parts = ln.split()
        if parts and parts[0] == str(pid) and len(parts) >= 4:
            return {
                "cpu_pct": float(parts[1]),
                "idlew": int(parts[2].rstrip("+-")),
                "mem_mb": parse_size_mb(parts[3]),
                "mem_raw": parts[3],
            }
    return {"cpu_pct": 0.0, "idlew": 0, "mem_mb": 0.0, "mem_raw": "?"}


def sample_vmmap_regions(pid: int) -> dict:
    try:
        out = subprocess.check_output(["vmmap", "--summary", str(pid)], text=True, stderr=subprocess.DEVNULL)
    except Exception:
        return {}
    regions = {}
    for ln in out.splitlines():
        for key in ("IOSurface", "CoreAnimation", "CG backing stores", "IOAccelerator", "IOKit"):
            if ln.startswith(key):
                parts = ln[len(key):].split()
                # Columns: VIRTUAL RESIDENT DIRTY SWAPPED ...
                if len(parts) >= 3:
                    regions[key] = {
                        "virtual": parts[0],
                        "resident": parts[1],
                        "dirty": parts[2],
                    }
    return regions


def parse_footprint_output_mb(output: str) -> float | None:
    for ln in output.splitlines():
        if "phys_footprint:" in ln:
            m = re.search(r"phys_footprint:\s*([0-9.]+)\s*([KMG]?B)", ln)
            if m:
                val = float(m.group(1))
                unit = m.group(2)
                if unit == "KB":
                    return round(val / 1024.0, 2)
                if unit == "MB":
                    return round(val, 2)
                if unit == "GB":
                    return round(val * 1024.0, 2)
                return round(val / 1048576.0, 2)
    return None


def sample_footprint_mb(pid: int) -> float | None:
    try:
        out = subprocess.check_output(["footprint", "-p", str(pid)], text=True, stderr=subprocess.DEVNULL)
    except Exception:
        return None
    return parse_footprint_output_mb(out)


def compute_slope_mb(samples: list[dict]) -> float | None:
    valid = [s["physFootprintMB"] for s in samples if s.get("physFootprintMB") is not None]
    if len(valid) < 2:
        return None
    return round(valid[-1] - valid[0], 2)


def run_case(ws_pid: int, name: str, args: list[str], duration_s: float, probe_at_s: float) -> dict:
    ws_before = sample_top(ws_pid)
    proc = subprocess.Popen(
        [str(BIN), *args, "--duration-s", str(duration_s), "--json"],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    time.sleep(probe_at_s)
    ws_during = sample_top(ws_pid)
    app_top = sample_top(proc.pid)
    vm_regions = sample_vmmap_regions(proc.pid)
    stdout, stderr = proc.communicate(timeout=duration_s + 15)
    time.sleep(1.0)
    ws_after = sample_top(ws_pid)

    data = {}
    for ln in stdout.splitlines():
        ln = ln.strip()
        if ln.startswith("{"):
            data = json.loads(ln)
            break

    ws_baseline = round((ws_before["mem_mb"] + ws_after["mem_mb"]) / 2.0, 2)
    ws_delta = round(ws_during["mem_mb"] - ws_baseline, 2)

    return {
        "case": name,
        "exit": proc.returncode,
        "stderr": stderr.strip(),
        "app": data,
        "appTop": app_top,
        "vmmap": vm_regions,
        "wsBeforeMB": ws_before["mem_mb"],
        "wsDuringMB": ws_during["mem_mb"],
        "wsAfterMB": ws_after["mem_mb"],
        "wsDeltaMB": ws_delta,
    }


def run_torture(mode: str, duration_s: float = 45.0, interval_ms: int = 50) -> dict:
    proc = subprocess.Popen(
        [str(BIN), "--mode", mode, "--interval-ms", str(interval_ms), "--duration-s", str(duration_s), "--json"],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    samples = []
    t0 = time.monotonic()
    for target in (5.0, 15.0, 25.0, 35.0, 42.0):
        wait = target - (time.monotonic() - t0)
        if wait > 0:
            time.sleep(wait)
        if proc.poll() is not None:
            break
        fp = sample_footprint_mb(proc.pid)
        samples.append({"t_s": round(time.monotonic() - t0, 1), "physFootprintMB": fp})

    stdout, stderr = proc.communicate(timeout=duration_s + 15)
    data = {}
    for ln in stdout.splitlines():
        ln = ln.strip()
        if ln.startswith("{"):
            data = json.loads(ln)
            break
    slope = compute_slope_mb(samples)
    return {
        "mode": mode,
        "exit": proc.returncode,
        "stderr": stderr.strip(),
        "intervalMs": interval_ms,
        "durationS": duration_s,
        "samples": samples,
        "slopeMB": slope,
        "app": data,
    }


def main():
    ensure_built()
    ws_pid = get_ws_pid()
    print(f"WindowServer PID: {ws_pid}", flush=True)

    cases = [
        ("shell", ["--mode", "shell", "--interval-ms", "2000"]),
        ("horizon-iosurface", ["--mode", "horizon-iosurface", "--interval-ms", "2000"]),
        ("horizon-ca", ["--mode", "horizon-ca", "--interval-ms", "2000"]),
        ("horizon-fullwin", ["--mode", "horizon-fullwin", "--interval-ms", "2000"]),
        ("canvas-iosurface", ["--mode", "canvas-iosurface", "--interval-ms", "2000"]),
        ("canvas-ca", ["--mode", "canvas-ca", "--interval-ms", "2000"]),
        ("canvas-fullbitmap", ["--mode", "canvas-fullbitmap", "--interval-ms", "2000"]),
        ("metal-empty", ["--mode", "metal-empty", "--interval-ms", "2000"]),
        ("horizon-iosurface-unchanged", ["--mode", "horizon-iosurface", "--interval-ms", "500", "--unchanged"]),
    ]

    failures = []
    results = []
    for name, args in cases:
        print(f"Running {name}...", flush=True)
        res = run_case(ws_pid, name, args, duration_s=10.0, probe_at_s=5.5)
        app = res["app"]
        if res["exit"] != 0 or not app:
            failures.append(f"case {name}: exit={res['exit']} stderr={res['stderr']!r}")
        print(
            f"  exit={res['exit']} fp={app.get('physFootprintMB')} MiB (peak {app.get('physFootprintPeakMB')}) | "
            f"steadyCPU={app.get('steadyCpuPctOneCore')}% | render={app.get('avgRenderUs')} us | "
            f"blits={app.get('blits')} skipUnch={app.get('skippedUnchanged')} | "
            f"WS delta={res['wsDeltaMB']:+.1f} MB | vmmap={res['vmmap']}",
            flush=True,
        )
        results.append(res)

    torture = []
    for mode in ("horizon-iosurface", "horizon-ca", "canvas-iosurface"):
        print(f"Running 20Hz torture ({mode}, 45s = 900 ticks = 30m of 2s ticks)...", flush=True)
        t = run_torture(mode, duration_s=45.0, interval_ms=50)
        slope_str = f"{t['slopeMB']:+.2f} MB" if t["slopeMB"] is not None else "unavailable"
        if t["exit"] != 0 or not t["app"] or t["slopeMB"] is None:
            failures.append(f"torture {mode}: exit={t['exit']} slope={slope_str} stderr={t['stderr']!r}")
        print(
            f"  exit={t['exit']} samples={t['samples']} | slope={slope_str} | "
            f"ticks={t['app'].get('ticks')} blits={t['app'].get('blits')} | "
            f"steadyCPU={t['app'].get('steadyCpuPctOneCore')}% | avgRender={t['app'].get('avgRenderUs')} us",
            flush=True,
        )
        torture.append(t)

    out_path = DIR / "bench-results.json"
    out_path.write_text(json.dumps({"cases": results, "torture": torture, "failures": failures}, indent=2))
    print(f"Saved full results to {out_path}", flush=True)
    if failures:
        print("FAILURES:", flush=True)
        for f in failures:
            print(f"  - {f}", flush=True)
        sys.exit(1)


if __name__ == "__main__":
    main()
