"""Return the signed-in user's Windows-owned LocalAppData known-folder identity.

Shell32 SHGetKnownFolderPath is the source; LOCALAPPDATA, USERPROFILE and
APPDATA are never trusted to select files inspected by installed parity tests.
No privileges or filesystem writes are needed.
"""
from __future__ import annotations

import ctypes
import os
import pathlib
import uuid


class _Guid(ctypes.Structure):
    _fields_ = [
        ("Data1", ctypes.c_uint32),
        ("Data2", ctypes.c_uint16),
        ("Data3", ctypes.c_uint16),
        ("Data4", ctypes.c_ubyte * 8),
    ]


def local_app_data() -> pathlib.Path:
    if os.name != "nt":
        raise RuntimeError("WINDOWS_KNOWNFOLDER_REQUIRED")
    guid = _Guid.from_buffer_copy(
        uuid.UUID("f1b32785-6fba-4fcf-9d55-7b8e7f157091").bytes_le
    )
    shell32 = ctypes.WinDLL("shell32", use_last_error=True)
    get_folder = shell32.SHGetKnownFolderPath
    get_folder.argtypes = (
        ctypes.POINTER(_Guid),
        ctypes.c_uint32,
        ctypes.c_void_p,
        ctypes.POINTER(ctypes.c_void_p),
    )
    get_folder.restype = ctypes.c_long
    native_path = ctypes.c_void_p()
    hr = get_folder(ctypes.byref(guid), 0, None, ctypes.byref(native_path))
    try:
        if hr != 0 or not native_path.value:
            raise OSError("WINDOWS_LOCALAPPDATA_NATIVE_LOOKUP_FAILED:" + str(hr))
        value = ctypes.wstring_at(native_path.value)
        root = pathlib.Path(value)
        if not root.is_absolute() or not root.drive:
            raise RuntimeError("WINDOWS_LOCALAPPDATA_NOT_ABSOLUTE")
        return root
    finally:
        if native_path.value:
            ole32 = ctypes.WinDLL("ole32")
            ole32.CoTaskMemFree.argtypes = (ctypes.c_void_p,)
            ole32.CoTaskMemFree.restype = None
            ole32.CoTaskMemFree(native_path)
