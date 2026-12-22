"""Filled evergreen and plum buttons must set their label colour (#537).

`.buttonStyle(.borderedProminent)` with `.tint(AppColors.evergreen)` draws the system's white label.
In dark mode evergreen is a light green, and white on it is about 1.8:1, which the owner (red-green
colour-blind) can't read on Add to Library. `AppSemanticColorRGB.onEvergreen` is the label colour the
contrast audit checks against evergreen and plum, so every such button goes through
`.filledActionButton(...)`, which sets it, or sets `.foregroundStyle(AppColors.onEvergreen)` itself.
The app's own contrast test can't see which label a SwiftUI style draws, so this scan guards it.

A spinner in such a label is the same fault by another path (#6732): `foregroundStyle` colours text and symbols, but
a circular `ProgressView` draws in the tint, which on a filled button is the fill itself. The spinner beside
"Making link…" was nearly invisible in dark mode. A filled button's label uses `FilledButtonSpinner()`, or tints its
`ProgressView()` itself.
"""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SOURCES = ROOT / "App"
# The App folder held about 370 Swift files when this floor was set (2026-10-17).
MIN_SOURCE_FILES = 200
TINTED = re.compile(r"\.tint\(AppColors\.(evergreen|plum)\)")


def unlabelled_filled_buttons(text: str) -> list[int]:
    """Line numbers of borderedProminent buttons tinted evergreen or plum with no label colour."""
    lines = text.splitlines()
    found = []
    for index, line in enumerate(lines):
        if ".buttonStyle(.borderedProminent)" not in line:
            continue
        chain = lines[index + 1:index + 4]
        if any(TINTED.search(link) for link in chain) and not any(
            ".foregroundStyle(AppColors.onEvergreen)" in link for link in chain
        ):
            found.append(index + 1)
    return found


# How far below a spinner the button's modifiers may start. The longest label seen (Import, 2026-12-22) puts
# `.filledActionButton()` nine lines below its spinner.
SPINNER_REACH = 25
FILLED = re.compile(r"\.filledActionButton\(|\.buttonStyle\(\.borderedProminent\)")


def untinted_spinners_in_filled_buttons(text: str) -> list[int]:
    """Line numbers of plain `ProgressView()`s inside a label whose button is filled.

    From the spinner, walk down while counting braces. Once the walk has left the brace the spinner sits in (depth
    below zero), the label's closure has ended, and a filled-button modifier before the next `Button` belongs to the
    button around the spinner.
    """
    lines = text.splitlines()
    found = []
    for index, line in enumerate(lines):
        if "ProgressView()" not in line:
            continue
        if ".tint(" in " ".join(lines[index:index + 3]):
            continue
        # Count only what follows the spinner on its own line, so `label: { ProgressView() }` closes its label.
        rest = line[line.index("ProgressView()"):]
        depth = rest.count("{") - rest.count("}")
        for offset, later in enumerate(lines[index + 1:index + SPINNER_REACH], start=1):
            if re.search(r"\bButton\s*[({]", later):
                break
            if depth < 0 and FILLED.search(later):
                found.append(index + 1)
                break
            depth += later.count("{") - later.count("}")
    return found


class FilledButtonLabelTests(unittest.TestCase):
    def test_scan_flags_the_add_to_library_shape(self):
        bad = """
                    .buttonStyle(.borderedProminent)
                    .tint(AppColors.evergreen)
                    .disabled(false)
        """
        self.assertEqual(unlabelled_filled_buttons(bad), [2])
        good = """
                .buttonStyle(.borderedProminent)
                .tint(AppColors.plum)
                .foregroundStyle(AppColors.onEvergreen)
        """
        self.assertEqual(unlabelled_filled_buttons(good), [])

    def test_scan_flags_a_plain_spinner_in_a_filled_label(self):
        making_link = """
        Button {
            share(.link)
        } label: {
            if isWorking {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Making link…")
                }
            } else {
                Label("Share link", systemImage: "link")
            }
        }
        .filledActionButton()
        """
        self.assertEqual(untinted_spinners_in_filled_buttons(making_link), [7])
        one_line = """
            Button { follow() } label: {
                Group {
                    if isFollowing { ProgressView() } else { Text("Follow") }
                }
            }
            .filledActionButton()
        """
        self.assertEqual(untinted_spinners_in_filled_buttons(one_line), [4])
        inline = """
            Button { retry() } label: { ProgressView() }
                .filledActionButton()
        """
        self.assertEqual(untinted_spinners_in_filled_buttons(inline), [2])
        fixed = making_link.replace("ProgressView()", "FilledButtonSpinner()")
        self.assertEqual(untinted_spinners_in_filled_buttons(fixed), [])
        tinted = making_link.replace("ProgressView()", "ProgressView().tint(AppColors.onEvergreen)")
        self.assertEqual(untinted_spinners_in_filled_buttons(tinted), [])
        # A spinner outside any button, above a filled button, is not in its label.
        beside = """
        if isLoading {
            ProgressView()
        }
        Button("Add") { add() }
            .filledActionButton()
        """
        self.assertEqual(untinted_spinners_in_filled_buttons(beside), [])
        # A spinner in a plain (bordered) button keeps the system's colour.
        plain = making_link.replace(".filledActionButton()", ".buttonStyle(.bordered)")
        self.assertEqual(untinted_spinners_in_filled_buttons(plain), [])

    def test_no_filled_button_label_holds_a_plain_spinner(self):
        offenders = []
        spinners = 0
        for path in sorted(SOURCES.rglob("*.swift")):
            text = path.read_text(encoding="utf-8")
            spinners += text.count("FilledButtonSpinner()")
            for line in untinted_spinners_in_filled_buttons(text):
                offenders.append(f"{path.relative_to(ROOT)}:{line}")
        self.assertGreater(spinners, 0, "no FilledButtonSpinner() was seen; has the scan lost the app's views?")
        self.assertEqual(offenders, [], "use FilledButtonSpinner() inside a filled button's label (#6732)")

    def test_every_filled_evergreen_or_plum_button_sets_its_label(self):
        offenders = []
        scanned = 0
        filled_buttons = 0
        for path in sorted(SOURCES.rglob("*.swift")):
            text = path.read_text(encoding="utf-8")
            scanned += 1
            filled_buttons += text.count(".buttonStyle(.borderedProminent)")
            for line in unlabelled_filled_buttons(text):
                offenders.append(f"{path.relative_to(ROOT)}:{line}")
        # A scan that visited nothing finds nothing (#1905): prove it read the app and saw a filled button.
        self.assertGreaterEqual(scanned, MIN_SOURCE_FILES, f"scanned only {scanned} Swift files under {SOURCES}")
        self.assertGreater(filled_buttons, 0, "no borderedProminent button was seen; has the scan lost the app's views?")
        self.assertEqual(offenders, [], "use .filledActionButton() so the label is onEvergreen")


if __name__ == "__main__":
    unittest.main()
