# File layout

- `Scripts/main.lua`: UE4SS entry and composition root; assembles services, wires lifecycle callbacks and owns the event pump.
- `Scripts/framework/`: framework implementation. It must not contain knowledge of a particular feedback projectile.
  - `bootstrap/`: `settings_loader.lua` resolves version/localized registration/settings and keeps the live `SET` table; `public_api.lua` installs the documented `_G.TadpoleWeaponFrameworkAPI` facade.
  - `kernel/`: Provider registry, placeholder projectile-module ledger, v2 contract, thermal profile validation, loadout, instance, trigger, input routing and carrier-neutral launch math (`launch.lua`).
  - `runtime/`: sessions, weapon/provider events, event-driven automatic fire and lazy thermal/cooling state, physical input edges, HUD state conversion, loadout refresh and debug commands.
    - `loadout_runtime.lua`: native slot-bank/fallback loadout rebuild and virtual test counts.
    - `console_commands.lua`: `TWF_*` diagnostic commands and queued console fire requests.
    - `weapon_inventory_probe.lua`: native host binding/lifecycle and inventory facade; methods from the two adapters below are attached to its prototype.
    - `weapon_inventory_topology.lua`: pure host profiles, slot keys and asset candidates.
    - `weapon_inventory_ledger.lua`: schema-2/schema-3 persistence, migration, snapshots and per-slot working banks.
    - `weapon_inventory_ui.lua`: native PDA dual-inventory open/close, add/remove hooks, cursor-close detection and SaveCommunication lookup.
  - `host/`: host resolution, physical slot catalog and persisted activation.
  - `services/`: FMOD adapter and leased HUD service.
  - `sdk/`: public extension SDK.
  - `integration/`: adapters for existing game implementations such as vanilla projectiles.
- `Scripts/content/`: declarations shipped by this mod: hosts, physical slots, installations, charge effects, audio/effect cues and built-in projectile adapters.
- `Scripts/ui/`: concrete HUD and slot-panel views. Theme paths and imported textures point only under `Textures/`.
- `Textures/HUD/Arc`: baked arc base/mask textures.
- `Textures/UI/SlotPanel/Icons`: exported Tick/Untick fallback textures.
- `docs/`: author and architecture documentation.

Native DLL sources under project `src/` are separated by responsibility: `dllmain.cpp` owns mod entry plus the physical input-edge bridge; `twf_progress_bar_driver.cpp`, `twf_arc_mask_driver.cpp` and `twf_weapon_inventory_binding.cpp` are independent compilation units installed through `twf_native_drivers.hpp`. `twf_aim_resolver*` and `twf_native_gateway*` remain their own bounded runtime units.

Dependencies point inward: content and UI may use framework public helpers; framework runtime never imports content or UI. Trusted code loaded into the framework Lua state uses `_G.TadpoleWeaponFrameworkAPI` or `framework/sdk/`, not internal modules. Ordinary external Lua Mods have separate states; native backends use the wired `twf_native_gateway_v1` C ABI, while external Lua clients use the documented internal receipt/event transport.
