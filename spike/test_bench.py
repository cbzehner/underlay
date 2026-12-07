"""Unit tests for spike/bench.py parsing helpers."""

import sys
import unittest
from pathlib import Path

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))

import bench  # noqa: E402


class BenchHelpersTest(unittest.TestCase):
    def test_parse_size_mb_units(self):
        self.assertEqual(bench.parse_size_mb("1024K"), 1.0)
        self.assertEqual(bench.parse_size_mb("14.5M+"), 14.5)
        self.assertEqual(bench.parse_size_mb("992M-"), 992.0)
        self.assertEqual(bench.parse_size_mb("2G"), 2048.0)
        self.assertEqual(bench.parse_size_mb("bad"), 0.0)

    def test_parse_footprint_output_mb(self):
        self.assertEqual(bench.parse_footprint_output_mb("    phys_footprint: 2048 KB\n"), 2.0)
        self.assertEqual(bench.parse_footprint_output_mb("    phys_footprint: 14.25 MB\n"), 14.25)
        self.assertEqual(bench.parse_footprint_output_mb("    phys_footprint: 1.5 GB\n"), 1536.0)
        self.assertIsNone(bench.parse_footprint_output_mb("unrecognized output"))

    def test_compute_slope_mb_handles_missing_probes(self):
        self.assertIsNone(bench.compute_slope_mb([]))
        self.assertIsNone(bench.compute_slope_mb([{"physFootprintMB": None}, {"physFootprintMB": None}]))
        self.assertIsNone(bench.compute_slope_mb([{"physFootprintMB": 14.0}, {"physFootprintMB": None}]))
        self.assertEqual(
            bench.compute_slope_mb([
                {"physFootprintMB": None},
                {"physFootprintMB": 14.2},
                {"physFootprintMB": 14.5},
            ]),
            0.3,
        )


if __name__ == "__main__":
    unittest.main()
