# Tadpole Weapon Framework — Source Repository

Source distribution for the Subnautica 2 mod **Tadpole Weapon Framework**. The installable mod runtime is produced from the `TadpoleWeaponFramework/` directory; the native DLL is built from `src/`.

## Repository layout

```text
TadpoleWeaponFramework/       Lua runtime, registrations, textures and public docs
src/                          C++ native drivers, AimResolver and Native Gateway
tests/                        Lua and native regression tests
tools/                        Atlas, UE asset and release/source packaging helpers
CMakeLists.txt                Native DLL and native test targets
deps/CMakeLists.txt           Portable dependency configuration
NEXUS_RELEASE.md              Public Nexus page copy
NEXUS_DEVELOPERS.md           Mod developer integration guide
```

Local build output, internal analysis, historical backups, release archives, generated artwork, the compiled `main.dll`, and the local `deps/CMakeLists.txt` are intentionally not part of this source archive.

## Native build requirements

- Windows x64.
- Visual Studio 2026 with the Desktop C++ workload and a Windows 10/11 SDK.
- CMake 3.22 or newer.
- A UE4SS Subnautica 2 dependency tree that provides `RE-UE4SS/`, `UE4SS_lib/UE4SS.lib`, and `third_fetch/`. The dependency files are not bundled here.

Configure the dependency root explicitly; the source archive does not contain any machine-specific path:

```powershell
cmake -S . -B build -DTWF_DEPS_ROOT="C:\path\to\your\UE4SS-deps"
cmake --build build --config Release -- /m:1
```

The build produces `build/Release/main.dll`. Copy it into `TadpoleWeaponFramework/dlls/main.dll` when assembling an installable mod folder.

## Runtime and tests

Run checks from the repository root:

```powershell
python tools/run_lua.py --check TadpoleWeaponFramework
python tools/run_lua.py tests/run.lua
python tools/run_lua.py tests/runtime_smoke.lua
.\build\Release\TwfAimResolverTests.exe
.\build\Release\TwfNativeGatewayTests.exe
```

See `TadpoleWeaponFramework/docs/` for the extension SDK, Provider contracts v2/v3, Native Gateway ABI, AimResolver and file layout. `NEXUS_DEVELOPERS.md` is the public guide for authors creating compatible projectile mods.

## Source packaging policy

The public source archive is created from an explicit allowlist. It excludes version-control metadata, build caches, local dependency configuration, compiled binaries, release ZIPs, backups, analysis notes, generated artwork, crash data and temporary files. Run `tools/package_source.ps1` to create and validate the archive.

Current version: `0.51.0-probe.46`.
