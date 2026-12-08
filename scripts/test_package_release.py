from __future__ import annotations

import hashlib
import os
from pathlib import Path
import plistlib
import subprocess
import tempfile
import unittest
from urllib.parse import unquote, urlparse

ROOT = Path(__file__).resolve().parent.parent


class PackageReleaseTests(unittest.TestCase):
    def test_info_plist(self) -> None:
        plist = plistlib.loads((ROOT / 'packaging/Info.plist.template').read_bytes())
        self.assertEqual(plist['CFBundleIdentifier'], 'com.cbzehner.underlay')
        self.assertEqual(plist['CFBundleExecutable'], 'Underlay')
        self.assertIs(plist['LSUIElement'], True)
        self.assertEqual(plist['LSMinimumSystemVersion'], '14.0')

    def test_empty_entitlements(self) -> None:
        self.assertEqual(plistlib.loads((ROOT / 'packaging/Underlay.entitlements').read_bytes()), {})

    def test_cask_template(self) -> None:
        template = (ROOT / 'packaging/underlay.rb.template').read_text(encoding='utf-8')
        for expected in ('@VERSION@', '@DMG_SHA256@', '@DMG_URL@', 'arm64', 'sonoma'):
            self.assertIn(expected, template)

    def test_local_file_uri_encodes_spaces_and_hash(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            directory = Path(tmp) / 'Underlay #1'
            directory.mkdir()
            dmg = directory / 'Underlay-0.1.0-arm64.dmg'
            dmg.write_bytes(b'dummy dmg')
            output = directory / 'underlay.rb'
            subprocess.run(['bash', 'scripts/package-release.sh', '--local', '--version',
                            '0.1.0', '--render-cask', str(dmg), str(output)],
                           cwd=ROOT, check=True, capture_output=True, text=True)
            lines = output.read_text(encoding='utf-8').splitlines()
            fields = dict(line.strip().split(' ', 1) for line in lines
                          if line.strip().startswith(('url ', 'sha256 ')))
            uri = fields['url'].strip('"')
            self.assertTrue(uri.startswith('file://'))
            self.assertEqual(unquote(urlparse(uri).path), str(dmg.resolve()))
            self.assertIn('%20', uri)
            self.assertIn('%23', uri)
            self.assertNotIn(' ', uri)
            self.assertNotIn('#', uri)
            self.assertEqual(fields['sha256'].strip('"'), hashlib.sha256(dmg.read_bytes()).hexdigest())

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
