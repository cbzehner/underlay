from __future__ import annotations

from pathlib import Path
import sys
import unittest

SCRIPTS_DIR = Path(__file__).resolve().parent
if str(SCRIPTS_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPTS_DIR))

import audit_bundle  # noqa: E402


class AuditBundleTests(unittest.TestCase):
    def test_clean_appkit_imports_pass(self) -> None:
        libs = [
            "/System/Library/Frameworks/AppKit.framework/Versions/C/AppKit",
            "/System/Library/Frameworks/CoreGraphics.framework/Versions/A/CoreGraphics",
            "/System/Library/Frameworks/IOKit.framework/Versions/A/IOKit",
            "/System/Library/Frameworks/SystemConfiguration.framework/Versions/A/SystemConfiguration",
            "/usr/lib/libSystem.B.dylib",
        ]
        syms = [
            "_objc_msgSend",
            "_objc_msgSendSuper2",
            "_proc_pid_rusage",
            "_proc_pidinfo",
            "_sysctl",
            "_host_processor_info",
            "_disconnect_helper",
        ]
        self.assertEqual(audit_bundle.audit_imports(libs, syms), [])

    def test_rejects_network_swiftui_and_tcc_imports(self) -> None:
        libs = [
            "/System/Library/Frameworks/CFNetwork.framework/Versions/A/CFNetwork",
            "/usr/lib/libnetwork.dylib",
            "/System/Library/Frameworks/SwiftUI.framework/Versions/A/SwiftUI",
            "@rpath/Sparkle.framework/Versions/B/Sparkle",
            "/System/Library/Frameworks/ScreenCaptureKit.framework/Versions/A/ScreenCaptureKit",
        ]
        syms = [
            "_connect$UNIX2003",
            "_socket",
            "_getaddrinfo",
            "_OBJC_CLASS_$_NSURLSession",
            "_CGEventTapCreate",
            "_AXUIElementCreateSystemWide",
            "_nw_connection_create",
        ]
        findings = audit_bundle.audit_imports(libs, syms)
        self.assertEqual(len(findings), 12)
        joined = "\n".join(findings)
        for expected in ("CFNetwork", "libnetwork", "SwiftUI", "Sparkle", "ScreenCaptureKit", "_connect$UNIX2003", "_socket", "NSURLSession", "CGEventTapCreate", "AXUIElement"):
            self.assertIn(expected, joined)

    def test_parse_otool_and_nm_output(self) -> None:
        otool_sample = (
            "dist/Underlay.app/Contents/MacOS/Underlay:\n"
            "\t/System/Library/Frameworks/AppKit.framework/Versions/C/AppKit (compatibility version 45.0.0)\n"
            "\t/usr/lib/libSystem.B.dylib (compatibility version 1.0.0)\n"
        )
        self.assertEqual(
            audit_bundle.parse_otool_libraries(otool_sample),
            [
                "/System/Library/Frameworks/AppKit.framework/Versions/C/AppKit",
                "/usr/lib/libSystem.B.dylib",
            ],
        )
        nm_sample = "\n_objc_msgSend\n                 U _proc_pid_rusage\n"
        self.assertEqual(
            audit_bundle.parse_nm_symbols(nm_sample),
            ["_objc_msgSend", "_proc_pid_rusage"],
        )


if __name__ == "__main__":
    unittest.main()
