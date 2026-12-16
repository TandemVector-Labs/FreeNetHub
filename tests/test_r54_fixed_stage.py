"""Negative contract for literal, runner-owned private release worktrees."""
from __future__ import annotations

import pathlib
import tempfile
import unittest
from unittest.mock import patch

from r54_fixed_stage import R54_NAMES, V465_NAMES, trusted_stage


class FixedStageTest(unittest.TestCase):
    def test_exact_native_temp_worktree_sources(self):
        with tempfile.TemporaryDirectory(prefix="fnh-r54-root-test-") as base:
            root = pathlib.Path(base)
            with patch("r54_fixed_stage.tempfile.gettempdir", return_value=base):
                for name in R54_NAMES:
                    target = root / name
                    target.mkdir()
                    self.assertEqual(trusted_stage(target), target)
                    if name in V465_NAMES:
                        self.assertEqual(trusted_stage(target, gateway_review=True), target)
                    else:
                        with self.assertRaisesRegex(ValueError, "R54_UNTRUSTED"):
                            trusted_stage(target, gateway_review=True)

    def test_foreign_root_and_noncanonical_names_refused(self):
        with tempfile.TemporaryDirectory(prefix="fnh-r54-root-test-") as base:
            root = pathlib.Path(base)
            known = root / R54_NAMES[0]
            known.mkdir()
            foreign = root / "foreign"
            foreign.mkdir()
            with patch("r54_fixed_stage.tempfile.gettempdir", return_value=base):
                for inp in (
                    foreign / R54_NAMES[0],
                    root / "fnh-r54-unexpected-worktree",
                    root / "fnh-r54-v465-custom-worktree",
                    root / ".." / root.name / R54_NAMES[0],
                    known / ".." / R54_NAMES[0],
                ):
                    with self.subTest(path=str(inp)):
                        with self.assertRaisesRegex(ValueError, "R54_UNTRUSTED"):
                            trusted_stage(inp)
                with self.assertRaisesRegex(ValueError, "R54_OWNED_WORKTREE_NOT_REGULAR"):
                    trusted_stage(root / R54_NAMES[1])

    def test_symlink_stage_refused_not_followed(self):
        with tempfile.TemporaryDirectory(prefix="fnh-r54-root-test-") as base:
            root = pathlib.Path(base)
            target = root / "foreign"
            target.mkdir()
            link = root / R54_NAMES[0]
            try:
                link.symlink_to(target, target_is_directory=True)
            except (OSError, NotImplementedError):
                self.skipTest("host cannot create test symlinks")
            with patch("r54_fixed_stage.tempfile.gettempdir", return_value=base):
                with self.assertRaisesRegex(ValueError, "NOT_REGULAR"):
                    trusted_stage(link)


if __name__ == "__main__":
    unittest.main()
