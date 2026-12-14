#!/usr/bin/env python3
"""Optional demand-driven feed collector companion for Underlay.

Runs strictly outside Underlay.app so Underlay.app stays 100% network-free and
passes scripts/audit_bundle.py. Reads ~/.config/underlay/demand.json and writes
hardened atomic 0600 JSON feeds into ~/.config/underlay/feeds/ (0700).

Supported feeds:
  - dev-pulse.json: local container runtime counts + git worktree counts
  - net-rtt.json:   ICMP ping RTT/jitter/loss to a configured target (default 1.1.1.1)
"""
from __future__ import annotations

import argparse
import errno
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import sys
import time
import uuid

MAX_FEED_BYTES = 65_536
DEFAULT_RTT_TARGET = "1.1.1.1"
SUPPORTED_FEEDS = ("dev-pulse", "net-rtt")


def default_config_dir(env: dict[str, str] | None = None) -> Path:
    env = env if env is not None else os.environ
    cfg = env.get("UNDERLAY_CONFIG", "").strip()
    if cfg:
        return Path(cfg).expanduser().parent
    xdg = env.get("XDG_CONFIG_HOME", "").strip()
    if xdg:
        return Path(xdg).expanduser() / "underlay"
    return Path.home() / ".config" / "underlay"


def default_feeds_dir(config_dir: Path, env: dict[str, str] | None = None) -> Path:
    env = env if env is not None else os.environ
    explicit = env.get("UNDERLAY_FEEDS_DIR", "").strip()
    if explicit:
        return Path(explicit).expanduser()
    return config_dir / "feeds"


def read_demand(demand_path: Path) -> dict | None:
    try:
        fd = os.open(
            str(demand_path),
            os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_CLOEXEC", 0),
        )
    except OSError:
        return None
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode) or st.st_size > MAX_FEED_BYTES:
            return None
        raw = os.read(fd, MAX_FEED_BYTES + 1)
    finally:
        os.close(fd)
    if len(raw) > MAX_FEED_BYTES:
        return None
    try:
        parsed = json.loads(raw.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError):
        return None
    if not isinstance(parsed, dict) or parsed.get("schemaVersion") != 1:
        return None
    return parsed


def resolve_demanded_feeds(
    demand: dict | None,
    requested: list[str] | None,
    force: bool,
) -> list[str]:
    allowed = list(SUPPORTED_FEEDS)
    if requested:
        allowed = [f for f in requested if f in SUPPORTED_FEEDS]
    if force:
        return allowed
    if not demand or demand.get("isPaused", False):
        return []
    active = demand.get("activeFeeds", [])
    if not isinstance(active, list):
        return []
    active_set = {str(x) for x in active}
    return [f for f in allowed if f in active_set]


def write_hardened_feed(feeds_dir: Path, filename: str, payload: dict) -> Path:
    if "/" in filename or "\\" in filename or filename in ("", ".", ".."):
        raise ValueError(f"Invalid feed filename: {filename}")
    encoded = (json.dumps(payload, sort_keys=True, separators=(",", ":")) + "\n").encode("utf-8")
    if len(encoded) > MAX_FEED_BYTES:
        raise ValueError(f"Feed {filename} exceeds 64 KiB cap ({len(encoded)} bytes)")

    feeds_dir.parent.mkdir(parents=True, exist_ok=True)
    try:
        os.mkdir(str(feeds_dir), 0o700)
    except FileExistsError:
        pass

    dir_flags = os.O_RDONLY | os.O_DIRECTORY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_CLOEXEC", 0)
    dir_fd = os.open(str(feeds_dir), dir_flags)
    try:
        dir_st = os.fstat(dir_fd)
        if not stat.S_ISDIR(dir_st.st_mode) or dir_st.st_uid != os.geteuid():
            raise PermissionError(f"Feeds directory rejected: {feeds_dir}")
        if (dir_st.st_mode & 0o077) != 0:
            os.fchmod(dir_fd, 0o700)

        tmp_name = f".{filename}.{uuid.uuid4().hex}.tmp"
        file_flags = (
            os.O_CREAT
            | os.O_EXCL
            | os.O_WRONLY
            | getattr(os, "O_NOFOLLOW", 0)
            | getattr(os, "O_CLOEXEC", 0)
        )
        fd = os.open(tmp_name, file_flags, 0o600, dir_fd=dir_fd)
        renamed = False
        try:
            view = memoryview(encoded)
            written = 0
            while written < len(encoded):
                n = os.write(fd, view[written:])
                written += n
            os.fchmod(fd, 0o600)
        finally:
            os.close(fd)
        try:
            os.replace(tmp_name, filename, src_dir_fd=dir_fd, dst_dir_fd=dir_fd)
            renamed = True
        finally:
            if not renamed:
                try:
                    os.unlink(tmp_name, dir_fd=dir_fd)
                except OSError:
                    pass
    finally:
        os.close(dir_fd)
    return feeds_dir / filename


def parse_macos_ping_output(stdout: str) -> tuple[float | None, float | None, float | None]:
    """Parses BSD/macOS `/sbin/ping` output into (rtt_ms, jitter_ms, loss_fraction)."""
    loss_fraction: float | None = None
    loss_match = re.search(r"([0-9]+(?:\.[0-9]+)?)%\s+packet\s+loss", stdout)
    if loss_match:
        try:
            loss_fraction = max(0.0, min(1.0, float(loss_match.group(1)) / 100.0))
        except ValueError:
            loss_fraction = None

    rtt_ms: float | None = None
    jitter_ms: float | None = None
    rtt_match = re.search(
        r"round-trip\s+min/avg/max/stddev\s*=\s*([0-9.]+)/([0-9.]+)/([0-9.]+)/([0-9.]+)\s*ms",
        stdout,
    )
    if rtt_match:
        try:
            rtt_ms = float(rtt_match.group(2))
            jitter_ms = float(rtt_match.group(4))
        except ValueError:
            rtt_ms = None
            jitter_ms = None
    return rtt_ms, jitter_ms, loss_fraction


def validate_rtt_target(target: str) -> str:
    cleaned = target.strip()
    if not cleaned or cleaned.startswith("-") or len(cleaned) > 64:
        raise ValueError("Invalid RTT target")
    if not re.fullmatch(r"[A-Za-z0-9._:-]+", cleaned):
        raise ValueError("RTT target contains forbidden characters")
    return cleaned


def collect_net_rtt(
    target: str = DEFAULT_RTT_TARGET,
    ttl_seconds: float = 60.0,
    now_unix: float | None = None,
) -> dict | None:
    safe_target = validate_rtt_target(target)
    try:
        proc = subprocess.run(
            ["/sbin/ping", "-c", "3", "-W", "1000", safe_target],
            capture_output=True,
            text=True,
            timeout=6.0,
            check=False,
        )
    except (OSError, subprocess.SubprocessError):
        return None
    rtt_ms, jitter_ms, loss = parse_macos_ping_output(proc.stdout)
    if rtt_ms is None:
        return None
    payload: dict = {
        "schemaVersion": 1,
        "generatedAt": now_unix if now_unix is not None else time.time(),
        "ttlSeconds": ttl_seconds,
        "target": safe_target,
        "rttMs": round(rtt_ms, 2),
    }
    if jitter_ms is not None:
        payload["jitterMs"] = round(jitter_ms, 2)
    if loss is not None:
        payload["lossFraction"] = round(loss, 4)
    return payload


def detect_container_runtime() -> tuple[str | None, int | None]:
    docker_exe = shutil.which("docker")
    if docker_exe:
        try:
            proc = subprocess.run(
                [docker_exe, "ps", "-q"],
                capture_output=True,
                text=True,
                timeout=2.0,
                check=False,
            )
            if proc.returncode == 0:
                lines = [ln.strip() for ln in proc.stdout.splitlines() if ln.strip()]
                label = "Docker"
                try:
                    info = subprocess.run(
                        [docker_exe, "info", "--format", "{{.OperatingSystem}}"],
                        capture_output=True,
                        text=True,
                        timeout=1.5,
                        check=False,
                    )
                    if info.returncode == 0 and "orbstack" in info.stdout.lower():
                        label = "OrbStack"
                except (OSError, subprocess.SubprocessError):
                    pass
                return label, len(lines)
        except (OSError, subprocess.SubprocessError):
            pass
    return None, None


def count_git_worktrees(roots: list[Path], max_repos: int = 48) -> tuple[int, int]:
    git_exe = shutil.which("git")
    if not git_exe or not roots:
        return 0, 0
    seen_dirs: list[Path] = []
    for root in roots:
        if not root.is_dir():
            continue
        # Inspect up to depth 2 under each root so scanning stays fast and bounded.
        candidates = [root]
        try:
            for child in sorted(root.iterdir()):
                if child.name.startswith(".") or not child.is_dir() or child.is_symlink():
                    continue
                candidates.append(child)
                if not (child / ".git").exists():
                    try:
                        for grand in sorted(child.iterdir()):
                            if grand.name.startswith(".") or not grand.is_dir() or grand.is_symlink():
                                continue
                            candidates.append(grand)
                    except OSError:
                        pass
        except OSError:
            pass
        for cand in candidates:
            if len(seen_dirs) >= max_repos:
                break
            if (cand / ".git").exists():
                seen_dirs.append(cand)
        if len(seen_dirs) >= max_repos:
            break

    total = 0
    dirty = 0
    for repo in seen_dirs:
        try:
            proc = subprocess.run(
                [git_exe, "-C", str(repo), "--no-optional-locks", "status", "--porcelain", "--untracked-files=no"],
                capture_output=True,
                text=True,
                timeout=1.5,
                check=False,
            )
            if proc.returncode == 0:
                total += 1
                if proc.stdout.strip():
                    dirty += 1
        except (OSError, subprocess.SubprocessError):
            continue
    return total, dirty


def collect_dev_pulse(
    repo_roots: list[Path],
    ttl_seconds: float = 120.0,
    now_unix: float | None = None,
) -> dict:
    runtime, containers = detect_container_runtime()
    worktrees, dirty = count_git_worktrees(repo_roots)
    payload: dict = {
        "schemaVersion": 1,
        "generatedAt": now_unix if now_unix is not None else time.time(),
        "ttlSeconds": ttl_seconds,
    }
    if runtime is not None:
        payload["containerRuntime"] = runtime
    if containers is not None:
        payload["runningContainers"] = containers
    if repo_roots:
        payload["worktreeCount"] = worktrees
        payload["dirtyWorktreeCount"] = dirty
    return payload


def run_once(
    feeds_dir: Path,
    demand_path: Path,
    requested_feeds: list[str] | None,
    force: bool,
    rtt_target: str,
    repo_roots: list[Path],
) -> list[str]:
    demand = None if force else read_demand(demand_path)
    to_run = resolve_demanded_feeds(demand, requested_feeds, force=force)
    written: list[str] = []
    if "dev-pulse" in to_run:
        payload = collect_dev_pulse(repo_roots=repo_roots)
        write_hardened_feed(feeds_dir, "dev-pulse.json", payload)
        written.append("dev-pulse.json")
    if "net-rtt" in to_run:
        payload = collect_net_rtt(target=rtt_target)
        if payload is not None:
            write_hardened_feed(feeds_dir, "net-rtt.json", payload)
            written.append("net-rtt.json")
    return written


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Optional demand-driven feed collector companion for Underlay."
    )
    parser.add_argument("--once", action="store_true", help="Collect demanded feeds once and exit (default).")
    parser.add_argument("--watch", action="store_true", help="Poll demand.json and refresh demanded feeds periodically.")
    parser.add_argument("--interval-s", type=float, default=30.0, help="Refresh interval in seconds for --watch (default: 30).")
    parser.add_argument("--feeds", type=str, default="", help="Comma-separated feed subset (dev-pulse,net-rtt).")
    parser.add_argument("--force", action="store_true", help="Ignore demand.json and collect requested/all feeds.")
    parser.add_argument("--feeds-dir", type=Path, default=None, help="Override feeds output directory.")
    parser.add_argument("--demand", type=Path, default=None, help="Override demand.json path.")
    parser.add_argument("--rtt-target", type=str, default=DEFAULT_RTT_TARGET, help="Ping target for net-rtt.json.")
    parser.add_argument(
        "--repos-dir",
        action="append",
        default=[],
        help="Git workspace root directory to scan for worktree counts (repeatable).",
    )
    parser.add_argument("--json", action="store_true", help="Print JSON summary.")
    args = parser.parse_args(argv)

    cfg_dir = default_config_dir()
    feeds_dir = args.feeds_dir.expanduser() if args.feeds_dir else default_feeds_dir(cfg_dir)
    demand_path = args.demand.expanduser() if args.demand else (cfg_dir / "demand.json")
    requested = [s.strip() for s in args.feeds.split(",") if s.strip()] or None
    env_repos = os.environ.get("UNDERLAY_REPOS_DIR", "").strip()
    repo_roots = [Path(p).expanduser() for p in args.repos_dir]
    if env_repos:
        repo_roots.extend(Path(p).expanduser() for p in env_repos.split(":") if p.strip())

    try:
        validate_rtt_target(args.rtt_target)
    except ValueError as exc:
        print(f"underlay-feeds: {exc}", file=sys.stderr)
        return 2

    def cycle() -> list[str]:
        return run_once(
            feeds_dir=feeds_dir,
            demand_path=demand_path,
            requested_feeds=requested,
            force=args.force,
            rtt_target=args.rtt_target,
            repo_roots=repo_roots,
        )

    if args.watch:
        interval = max(5.0, min(3600.0, args.interval_s))
        try:
            while True:
                written = cycle()
                if args.json:
                    print(json.dumps({"written": written}), flush=True)
                time.sleep(interval)
        except KeyboardInterrupt:
            return 0
    else:
        written = cycle()
        if args.json:
            print(json.dumps({"written": written, "feedsDir": str(feeds_dir)}))
        elif written:
            print(f"Updated {', '.join(written)} in {feeds_dir}")
        else:
            print("No feeds demanded (Underlay paused or no matching active feeds).")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
