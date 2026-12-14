#!/usr/bin/env python3
import importlib.util
import json
import os
from pathlib import Path
import stat
import tempfile
import unittest

SCRIPT_PATH = Path(__file__).resolve().parent / "underlay-feeds.py"
SPEC = importlib.util.spec_from_file_location("underlay_feeds", SCRIPT_PATH)
assert SPEC is not None and SPEC.loader is not None
MOD = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MOD)


class UnderlayFeedsTests(unittest.TestCase):
    def test_resolve_demanded_feeds_respects_pause_and_active_list(self) -> None:
        paused = {"schemaVersion": 1, "activeFeeds": ["dev-pulse", "net-rtt"], "isPaused": True}
        self.assertEqual(MOD.resolve_demanded_feeds(paused, None, force=False), [])

        active = {"schemaVersion": 1, "activeFeeds": ["ai-quotas", "dev-pulse"], "isPaused": False}
        self.assertEqual(MOD.resolve_demanded_feeds(active, None, force=False), ["dev-pulse"])
        self.assertEqual(MOD.resolve_demanded_feeds(active, ["net-rtt"], force=False), [])
        self.assertEqual(MOD.resolve_demanded_feeds(None, ["net-rtt"], force=True), ["net-rtt"])

    def test_parse_macos_ping_output(self) -> None:
        sample = """
PING 1.1.1.1 (1.1.1.1): 56 data bytes
64 bytes from 1.1.1.1: icmp_seq=0 ttl=57 time=12.412 ms
--- 1.1.1.1 ping statistics ---
3 packets transmitted, 3 packets received, 0.0% packet loss
round-trip min/avg/max/stddev = 11.200/12.850/14.900/1.512 ms
"""
        rtt, jitter, loss = MOD.parse_macos_ping_output(sample)
        self.assertAlmostEqual(rtt, 12.85, places=3)
        self.assertAlmostEqual(jitter, 1.512, places=3)
        self.assertAlmostEqual(loss, 0.0, places=4)

    def test_validate_rtt_target_rejects_flags_and_shell_chars(self) -> None:
        self.assertEqual(MOD.validate_rtt_target("1.1.1.1"), "1.1.1.1")
        self.assertEqual(MOD.validate_rtt_target("cloudflare-dns.com"), "cloudflare-dns.com")
        for bad in ("-f", "--flood", "1.1.1.1; rm -rf /", "a b", ""):
            with self.assertRaises(ValueError):
                MOD.validate_rtt_target(bad)

    def test_write_hardened_feed_enforces_0700_0600_and_rejects_symlinks(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            feeds_dir = root / "feeds"
            out = MOD.write_hardened_feed(
                feeds_dir,
                "dev-pulse.json",
                {"schemaVersion": 1, "generatedAt": 1700000000.0, "worktreeCount": 2},
            )
            self.assertEqual(stat.S_IMODE(os.stat(feeds_dir).st_mode), 0o700)
            self.assertEqual(stat.S_IMODE(os.stat(out).st_mode), 0o600)
            loaded = json.loads(out.read_text(encoding="utf-8"))
            self.assertEqual(loaded["worktreeCount"], 2)

            # Symlink feeds directory must be rejected.
            real_dir = root / "real"
            real_dir.mkdir(mode=0o700)
            link_dir = root / "link-feeds"
            link_dir.symlink_to(real_dir)
            with self.assertRaises(OSError):
                MOD.write_hardened_feed(link_dir, "dev-pulse.json", {"schemaVersion": 1})

    def test_read_demand_rejects_symlink_and_wrong_version(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            real = root / "real.json"
            real.write_text(json.dumps({"schemaVersion": 1, "activeFeeds": ["dev-pulse"], "isPaused": False}))
            self.assertEqual(MOD.read_demand(real)["activeFeeds"], ["dev-pulse"])

            link = root / "link.json"
            link.symlink_to(real)
            self.assertIsNone(MOD.read_demand(link))

            bad = root / "bad.json"
            bad.write_text(json.dumps({"schemaVersion": 99, "activeFeeds": ["dev-pulse"]}))
            self.assertIsNone(MOD.read_demand(bad))

    def test_detect_container_runtime_uses_docker_ps_and_labels_orbstack(self) -> None:
        from unittest import mock

        class FakeProc:
            def __init__(self, rc: int, stdout: str) -> None:
                self.returncode = rc
                self.stdout = stdout

        def fake_run(cmd, **_kwargs):
            if cmd[1:3] == ["ps", "-q"]:
                return FakeProc(0, "abc123\ndef456\n")
            if cmd[1:3] == ["info", "--format"]:
                return FakeProc(0, "OrbStack\n")
            return FakeProc(1, "")

        with mock.patch.object(MOD.shutil, "which", return_value="/usr/local/bin/docker"), \
             mock.patch.object(MOD.subprocess, "run", side_effect=fake_run):
            runtime, count = MOD.detect_container_runtime()
            self.assertEqual(runtime, "OrbStack")
            self.assertEqual(count, 2)

    def test_count_git_worktrees_passes_no_optional_locks(self) -> None:
        from unittest import mock

        captured_cmds: list[list[str]] = []

        class FakeProc:
            returncode = 0
            stdout = " M README.md\n"

        def fake_run(cmd, **_kwargs):
            captured_cmds.append(list(cmd))
            return FakeProc()

        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp) / "demo-repo"
            (repo / ".git").mkdir(parents=True)
            with mock.patch.object(MOD.shutil, "which", return_value="/usr/bin/git"), \
                 mock.patch.object(MOD.subprocess, "run", side_effect=fake_run):
                total, dirty = MOD.count_git_worktrees([Path(tmp)])
                self.assertEqual((total, dirty), (1, 1))
                self.assertEqual(len(captured_cmds), 1)
                self.assertIn("--no-optional-locks", captured_cmds[0])


if __name__ == "__main__":
    unittest.main()
