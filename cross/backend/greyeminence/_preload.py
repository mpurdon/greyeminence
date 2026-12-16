"""Make NVIDIA wheel libraries findable before ctranslate2/faster-whisper import.

ctranslate2's auto-discovery of nvidia-cublas-cu12 / nvidia-cudnn-cu12 wheels
is flaky across version combos. Force-load the .so/.dll files via ctypes so the
dynamic linker resolves them when ctranslate2 imports.

Imported from greyeminence/__init__.py before any other module.
"""

from __future__ import annotations

import ctypes
import importlib
import os
import sys
from pathlib import Path


def _wheel_lib_dir(pkg: str) -> Path | None:
    """Return the lib/ dir inside an nvidia-* wheel, or None if missing.

    `nvidia` is a PEP 420 namespace package, so importlib.resources.files()
    returns a MultiplexedPath. Use the imported submodule's __path__ instead.
    """
    try:
        mod = importlib.import_module(pkg)
    except ImportError:
        return None
    paths = getattr(mod, "__path__", None)
    if not paths:
        return None
    for p in paths:
        lib = Path(p) / "lib"
        if lib.is_dir():
            return lib
    return None


def _preload_unix(libs: dict[str, list[str]]) -> None:
    for pkg, names in libs.items():
        d = _wheel_lib_dir(pkg)
        if not d:
            continue
        for name in names:
            so = d / name
            if so.exists():
                try:
                    ctypes.CDLL(str(so), mode=ctypes.RTLD_GLOBAL)
                except OSError:
                    pass


def _preload_windows(libs: dict[str, list[str]]) -> None:
    for pkg in libs:
        d = _wheel_lib_dir(pkg)
        if not d:
            continue
        if hasattr(os, "add_dll_directory"):
            try:
                os.add_dll_directory(str(d))
            except OSError:
                pass


def preload() -> None:
    if sys.platform.startswith("linux"):
        _preload_unix(
            {
                "nvidia.cublas": ["libcublas.so.12", "libcublasLt.so.12"],
                "nvidia.cudnn": ["libcudnn.so.9"],
                "nvidia.cuda_nvrtc": ["libnvrtc.so.12"],
            }
        )
    elif sys.platform == "win32":
        _preload_windows(
            {
                "nvidia.cublas": ["cublas64_12.dll"],
                "nvidia.cudnn": ["cudnn64_9.dll"],
                "nvidia.cuda_nvrtc": ["nvrtc64_120_0.dll"],
            }
        )


preload()
