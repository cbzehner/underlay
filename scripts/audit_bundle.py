#!/usr/bin/env python3
"""Audit Underlay Mach-O binaries for forbidden networking, SwiftUI, or TCC imports.

Enforces Underlay's offline, pure-AppKit, zero-TCC invariants by inspecting
`otool -L` linked libraries and `nm -u` undefined external symbols.
"""
from __future__ import annotations

import argparse
from pathlib import Path
import re
import subprocess
import sys
from typing import Iterable

FORBIDDEN_LIBRARY_TOKENS: tuple[tuple[str, str], ...] = (
    # Network / web / embedded updaters
    ("CFNetwork", "networking framework"),
    ("Network.framework", "Network.framework"),
    ("libnetwork", "libnetwork networking library"),
    ("Sparkle", "embedded updater framework"),
    ("WebKit", "web engine framework"),
    ("JavaScriptCore", "JS runtime framework"),
    # Non-AppKit UI
    ("SwiftUI", "SwiftUI violates pure-AppKit memory budget"),
    # TCC-triggering frameworks
    ("ScreenCaptureKit", "Screen Recording TCC framework"),
    ("AVFoundation", "Camera/Mic TCC framework"),
    ("UserNotifications", "Notifications permission framework"),
    ("Contacts", "Contacts TCC framework"),
    ("EventKit", "Calendar/Reminders TCC framework"),
    ("Photos", "Photos TCC framework"),
    ("CoreLocation", "Location TCC framework"),
    ("AddressBook", "Contacts TCC framework"),
)

# Exact C symbol names (matched after stripping leading `_` and `$UNIX2003`/`$INODE64` suffixes).
FORBIDDEN_EXACT_SYMBOLS: dict[str, str] = {
    "connect": "raw POSIX network connect()",
    "socket": "raw POSIX network socket()",
    "getaddrinfo": "DNS resolution getaddrinfo()",
    "gethostbyname": "DNS resolution gethostbyname()",
    "sendto": "raw POSIX network sendto()",
    "recvfrom": "raw POSIX network recvfrom()",
    "sendmsg": "raw POSIX network sendmsg()",
    "recvmsg": "raw POSIX network recvmsg()",
}

# Substring/prefix matches for Apple/Swift/ObjC symbols.
FORBIDDEN_SYMBOL_PATTERNS: tuple[tuple[str, str], ...] = (
    ("NSURLSession", "URLSession network client"),
    ("URLSession", "URLSession network client"),
    ("CFHTTP", "CFNetwork HTTP client"),
    ("CFReadStreamCreateForHTTPRequest", "CFNetwork HTTP stream"),
    ("CFSocket", "CFSocket networking"),
    ("nw_connection_", "Network.framework connection"),
    ("nw_listener_", "Network.framework listener"),
    ("nw_browser_", "Network.framework browser"),
    ("curl_easy_", "libcurl network client"),
    ("CGEventTapCreate", "Input Monitoring / Accessibility TCC"),
    ("CGWindowListCreateImage", "Screen Recording TCC"),
    ("SCStream", "ScreenCaptureKit TCC"),
    ("SCShareableContent", "ScreenCaptureKit TCC"),
    ("AXUIElement", "Accessibility TCC"),
    ("AXIsProcessTrusted", "Accessibility TCC"),
    ("UNUserNotificationCenter", "Notifications permission API"),
    ("TCCAccess", "private TCC API"),
)

MACH_O_MAGICS = {
    b"\xcf\xfa\xed\xfe",  # MH_MAGIC_64
    b"\xfe\xed\xfa\xcf",  # MH_CIGAM_64
    b"\xca\xfe\xba\xbe",  # FAT_MAGIC
    b"\xbe\xba\xfe\xca",  # FAT_CIGAM
}


def is_mach_o(path: Path) -> bool:
    if not path.is_file() or path.is_symlink():
        return False
    try:
        with path.open("rb") as fh:
            return fh.read(4) in MACH_O_MAGICS
    except OSError:
        return False


def discover_binaries(targets: Iterable[Path]) -> list[Path]:
    binaries: list[Path] = []
    for target in targets:
        if target.is_dir():
            # For an .app bundle, inspect Contents/MacOS and Contents/Frameworks/PlugIns/XPCServices.
            search_root = target / "Contents" if (target / "Contents").is_dir() else target
            for candidate in sorted(search_root.rglob("*")):
                if is_mach_o(candidate):
                    binaries.append(candidate)
        elif is_mach_o(target):
            binaries.append(target)
        else:
            raise FileNotFoundError(f"Not a Mach-O binary or bundle directory: {target}")
    return binaries


def parse_otool_libraries(otool_output: str) -> list[str]:
    libs: list[str] = []
    for line in otool_output.splitlines()[1:]:
        stripped = line.strip()
        if not stripped:
            continue
        # Format: "/System/Library/Frameworks/AppKit.framework/... (compatibility version ...)"
        lib_path = stripped.split(" (", 1)[0].strip()
        if lib_path:
            libs.append(lib_path)
    return libs


def parse_nm_symbols(nm_output: str) -> list[str]:
    symbols: list[str] = []
    for line in nm_output.splitlines():
        stripped = line.strip()
        if not stripped or stripped.endswith(":"):
            continue
        # `nm -u` prints symbol names (optionally prefixed by address/type on some flags).
        parts = stripped.split()
        symbols.append(parts[-1])
    return symbols


def _normalize_c_symbol(sym: str) -> str:
    s = sym[1:] if sym.startswith("_") else sym
    return re.sub(r"\$[A-Z0-9_]+$", "", s)


def audit_imports(linked_libs: Iterable[str], undefined_symbols: Iterable[str]) -> list[str]:
    findings: list[str] = []

    for lib in linked_libs:
        for token, reason in FORBIDDEN_LIBRARY_TOKENS:
            # Match framework/dylib component boundaries (e.g. /CFNetwork.framework or libSwiftUI).
            if re.search(rf"(^|/|lib){re.escape(token)}(\.framework|\.dylib|/|$)", lib):
                findings.append(f"forbidden library '{lib}' ({reason})")

    for sym in undefined_symbols:
        norm = _normalize_c_symbol(sym)
        if norm in FORBIDDEN_EXACT_SYMBOLS:
            findings.append(f"forbidden symbol '{sym}' ({FORBIDDEN_EXACT_SYMBOLS[norm]})")
            continue
        for pat, reason in FORBIDDEN_SYMBOL_PATTERNS:
            if pat in sym:
                findings.append(f"forbidden symbol '{sym}' ({reason})")
                break

    return findings


def audit_binary(binary: Path) -> list[str]:
    otool = subprocess.run(
        ["/usr/bin/otool", "-L", str(binary)],
        check=True,
        capture_output=True,
        text=True,
    )
    nm = subprocess.run(
        ["/usr/bin/nm", "-u", str(binary)],
        check=True,
        capture_output=True,
        text=True,
    )
    libs = parse_otool_libraries(otool.stdout)
    syms = parse_nm_symbols(nm.stdout)
    return audit_imports(libs, syms)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Verify Underlay binaries import no forbidden networking, SwiftUI, or TCC symbols."
    )
    parser.add_argument(
        "targets",
        nargs="+",
        type=Path,
        help="Mach-O binary or .app bundle path(s) to audit.",
    )
    args = parser.parse_args(argv)

    try:
        binaries = discover_binaries(args.targets)
    except FileNotFoundError as exc:
        print(f"audit_bundle: {exc}", file=sys.stderr)
        return 2

    if not binaries:
        print("audit_bundle: no Mach-O binaries found in target(s)", file=sys.stderr)
        return 2

    failed = False
    for binary in binaries:
        findings = audit_binary(binary)
        if findings:
            failed = True
            print(f"FAIL {binary}:", file=sys.stderr)
            for item in findings:
                print(f"  - {item}", file=sys.stderr)
        else:
            print(f"OK   {binary}")

    return 1 if failed else 0


if __name__ == "__main__":
    raise SystemExit(main())
