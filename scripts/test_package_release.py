from __future__ import annotations

import os
from pathlib import Path
import plistlib
import subprocess
import unittest

ROOT = Path(__file__).resolve().parent.parent


class PackageReleaseTests(unittest.TestCase):
    def test_info_plist(self) -> None:
        plist = plistlib.loads((ROOT / 'packaging/Info.plist.template').read_bytes())
        self.assertEqual(plist['CFBundleIdentifier'], 'com.cbzehner.stratum')
        self.assertEqual(plist['CFBundleExecutable'], 'Stratum')
        self.assertIs(plist['LSUIElement'], True)
        self.assertEqual(plist['LSMinimumSystemVersion'], '14.0')

    def test_empty_entitlements(self) -> None:
        self.assertEqual(plistlib.loads((ROOT / 'packaging/Stratum.entitlements').read_bytes()), {})

    def test_cask_template(self) -> None:
        template = (ROOT / 'packaging/stratum.rb.template').read_text(encoding='utf-8')
        for expected in ('@VERSION@', '@DMG_SHA256@', '@DMG_URL@', 'arm64', 'sonoma'):
            self.assertIn(expected, template)

    def test_release_requires_credentials(self) -> None:
        env = os.environ.copy()
        env.pop('APPLE_DEVELOPER_ID_IDENTITY', None)
        env.pop('APPLE_NOTARY_KEYCHAIN_PROFILE', None)
        result = subprocess.run(['bash', 'scripts/package-release.sh', '--release'], cwd=ROOT,
                                env=env, capture_output=True, text=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('APPLE_DEVELOPER_ID_IDENTITY', result.stderr)
        self.assertIn('APPLE_NOTARY_KEYCHAIN_PROFILE', result.stderr)

    def test_help(self) -> None:
        result = subprocess.run(['bash', 'scripts/package-release.sh', '--help'], cwd=ROOT,
                                capture_output=True, text=True)
        self.assertEqual(result.returncode, 0)
        self.assertIn('Usage:', result.stdout)


if __name__ == '__main__':
    unittest.main()
