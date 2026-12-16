#!/usr/bin/env python3
"""Windows-only, no-write native LocalAppData identity regression.

Forcing environment path values to foreign locations may not redirect installed
parity test sources. Does not read the user's installed FreeNetHub files.
"""
import os
import pathlib
from unittest.mock import patch

from windows_known_folders import local_app_data


def main():
    native = local_app_data()
    assert native.is_absolute() and native.drive
    spoofed = str(native.parent / "FOREIGN_NEVER_READ" / "AppData" / "Local")
    assert str(native).casefold() != spoofed.casefold()
    with patch.dict(os.environ, {
        "LOCALAPPDATA": spoofed,
        "APPDATA": spoofed,
        "USERPROFILE": spoofed,
    }):
        assert os.environ["LOCALAPPDATA"] == spoofed
        assert local_app_data() == native
        assert local_app_data() / "Programs" / "FreeNetHub" == native / "Programs" / "FreeNetHub"
    assert local_app_data() == native
    print("FNH_NATIVE_LOCALAPPDATA_ENV_POISON_PASS_NO_IO")


if __name__ == "__main__":
    main()
