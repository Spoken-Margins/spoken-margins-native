"""The one architecture a simulator build needs on this Mac (#6176, after #1326).

A build for `generic/platform=iOS Simulator` compiles every architecture the SDK offers. project.yml drops x86_64 for
the app's own iOS targets (`EXCLUDED_ARCHS[sdk=iphonesimulator*]`), but that setting never reaches the Swift packages
(SessionKit and its modules, ZIPFoundation, PhononTTS, KokoroPipeline) or the watchOS targets: on the hosted Macs, 18 of
the 41 Swift compiles of every main-t3, release-launch build and release-launch screens build were x86_64 slices that
no simulator here runs (main-t3 run 49189234722, 2026-12-14). `scripts/xcodebuild-lane` already adds `ARCHS=arm64` to a
generic simulator build on Apple silicon; verify-tests.py and release_launch.py call xcodebuild directly, so they ask
here. Stdlib only.
"""
from __future__ import annotations

import platform


def simulator_arch_settings(machine: str | None = None) -> list[str]:
    """['ARCHS=arm64'] on Apple silicon, else [] (an Intel Mac keeps Xcode's own choice)."""
    return ['ARCHS=arm64'] if (machine or platform.machine()) == 'arm64' else []
