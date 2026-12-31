"""Run a Lua 5.4 script through an existing lua54.dll on Windows.

This project has no standalone Lua executable. The runner is only for local syntax
checks and pure-Lua tests; it is not part of the installable UE4SS mod.
"""

from __future__ import annotations

import argparse
import ctypes
import os
from pathlib import Path


DEFAULT_DLL = Path(r"E:\E-software\Wireshark\lua54.dll")


class Lua:
    def __init__(self, dll_path: Path) -> None:
        self.lib = ctypes.CDLL(str(dll_path))
        self.lib.luaL_newstate.restype = ctypes.c_void_p
        self.lib.luaL_openlibs.argtypes = [ctypes.c_void_p]
        self.lib.luaL_loadfilex.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_char_p]
        self.lib.luaL_loadfilex.restype = ctypes.c_int
        self.lib.lua_pcallk.argtypes = [
            ctypes.c_void_p,
            ctypes.c_int,
            ctypes.c_int,
            ctypes.c_int,
            ctypes.c_void_p,
            ctypes.c_void_p,
        ]
        self.lib.lua_pcallk.restype = ctypes.c_int
        self.lib.lua_tolstring.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.POINTER(ctypes.c_size_t)]
        self.lib.lua_tolstring.restype = ctypes.c_char_p
        self.lib.lua_close.argtypes = [ctypes.c_void_p]
        self.state = self.lib.luaL_newstate()
        if not self.state:
            raise RuntimeError("luaL_newstate failed")
        self.lib.luaL_openlibs(self.state)

    def close(self) -> None:
        if self.state:
            self.lib.lua_close(self.state)
            self.state = None

    def error_text(self) -> str:
        size = ctypes.c_size_t()
        value = self.lib.lua_tolstring(self.state, -1, ctypes.byref(size))
        return value.decode("utf-8", errors="replace") if value else "unknown Lua error"

    def load(self, path: Path) -> tuple[bool, str | None]:
        status = self.lib.luaL_loadfilex(self.state, os.fsencode(path), None)
        if status == 0:
            return True, None
        return False, self.error_text()

    def run_loaded(self) -> tuple[bool, str | None]:
        status = self.lib.lua_pcallk(self.state, 0, 0, 0, None, None)
        if status == 0:
            return True, None
        return False, self.error_text()


def check_file(lua: Lua, path: Path) -> bool:
    # A fresh state avoids globals left by a previous chunk.
    ok, error = lua.load(path)
    if not ok:
        print(f"SYNTAX FAIL {path}\n{error}")
        return False
    print(f"syntax ok  {path}")
    return True


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--dll", type=Path, default=Path(os.environ.get("SN2_LUA54_DLL", DEFAULT_DLL)))
    parser.add_argument("--check", type=Path, nargs="*", help="only load files/directories as Lua chunks")
    parser.add_argument("script", type=Path, nargs="?")
    args = parser.parse_args()

    if args.check is not None:
        files: list[Path] = []
        for target in args.check:
            if target.is_dir():
                files.extend(sorted(target.rglob("*.lua")))
            else:
                files.append(target)
        all_ok = True
        for path in files:
            lua = Lua(args.dll)
            try:
                all_ok = check_file(lua, path.resolve()) and all_ok
            finally:
                lua.close()
        return 0 if all_ok else 1

    if args.script is None:
        parser.error("script is required unless --check is used")
    lua = Lua(args.dll)
    try:
        ok, error = lua.load(args.script.resolve())
        if ok:
            ok, error = lua.run_loaded()
        if not ok:
            print(f"LUA FAIL {args.script}\n{error}")
            return 1
        return 0
    finally:
        lua.close()


if __name__ == "__main__":
    raise SystemExit(main())
