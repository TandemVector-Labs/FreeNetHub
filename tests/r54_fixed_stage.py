"""Fixed CI worktree identity for private R54 and V465 acceptance.

This is a source-selection boundary, not a publisher authorization. The
request supplies only an identity assertion; all writable paths are derived
from OS temporary storage and enumerated literal stage names.
"""
from __future__ import annotations

import pathlib
import tempfile

R54_NAMES = (
    "fnh-r54-fresh-worktree",
    "fnh-r54-upgrade-worktree",
    "fnh-r54-v465-fresh-worktree",
    "fnh-r54-v465-upgrade-worktree",
)
V465_NAMES = (
    "fnh-r54-v465-fresh-worktree",
    "fnh-r54-v465-upgrade-worktree",
)


def trusted_stage(requested: pathlib.Path, *, gateway_review: bool = False) -> pathlib.Path:
    requested = pathlib.Path(requested)
    temp_root = pathlib.Path(tempfile.gettempdir()).resolve(strict=True)
    names = V465_NAMES if gateway_review else R54_NAMES
    for literal in names:
        # Do not use any component of the caller-provided requested path in the
        # filesystem target. Exactly one literal owned worktree may be selected.
        known = temp_root / literal
        if requested != known:
            continue
        if not known.is_dir() or known.is_symlink():
            raise ValueError("R54_OWNED_WORKTREE_NOT_REGULAR")
        if getattr(known, "is_junction", lambda: False)():
            raise ValueError("R54_OWNED_WORKTREE_IS_JUNCTION")
        if known.resolve(strict=True).parent != temp_root:
            raise ValueError("R54_OWNED_WORKTREE_ESCAPES_RUNNER_TEMP")
        return known
    raise ValueError("R54_UNTRUSTED_WORKTREE_IDENTITY")
