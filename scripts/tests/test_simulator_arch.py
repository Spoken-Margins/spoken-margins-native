import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from simulator_arch import simulator_arch_settings  # noqa: E402


class SimulatorArchTests(unittest.TestCase):
    def test_apple_silicon_builds_only_arm64(self):
        # #6176: a generic simulator build compiled every package and the watch targets for x86_64 too.
        self.assertEqual(simulator_arch_settings('arm64'), ['ARCHS=arm64'])

    def test_an_intel_mac_keeps_xcodes_choice(self):
        self.assertEqual(simulator_arch_settings('x86_64'), [])


if __name__ == '__main__':
    unittest.main()
