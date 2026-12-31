# 蝌蚪号武器框架 0.51.0-probe.46

模组 ID：`TadpoleWeaponFramework`

蝌蚪号武器框架是面向《Subnautica 2》蝌蚪号及其受支持底盘的模块化武器系统。框架负责物理槽位、逐槽原生库存、输入通道、武器实例、触发模式、热量与冷却、连续 HUD、载具 AutoAim 以及射弹 Provider 接入；射弹速度、伤害、寿命和飞行方式由具体 Provider 或独立射弹模组负责。

## 功能

- Scout Ray Chassis 开放 4 个独立武器槽，Haul Chassis 开放 2 个武器槽；裸 Tadpole 与 Seafrog Chassis 当前不开放武器系统。
- 每个物理槽使用独立的原生 1×1 库存。可点击武器管理面板中的槽位打开对应库存并拖放模块；物品留在实际放入的槽位，并通过游戏原生保存事件写入外部账本。若存档中的模块来自已卸载的射弹模组，或槽内出现未注册映射的物品，框架会在进入该槽时清除失效占用，避免武器槽永久阻塞。
- 武器管理面板为每个槽提供主武器预设 1–4 与副武器独立复选框。主键只驱动当前选中预设列中启用的槽，副键驱动全部启用的副武器槽。
- 提供弧形槽与侧栏原生进度条两种 HUD 样式，可在设置中切换。武器蓄力、热量增长与冷却由原生连续遮罩或进度条驱动，不运行 Lua 逐帧轮询。
- AutoAim 默认关闭，默认 `Ctrl+F` 开关。开启后从准星 45° 倒圆锥、120 米范围内的可见生物中选择目标，优先考虑体积，再按原生规则排序；每个槽仍检查自己的水平与俯仰范围。
- 支持瞬时、按住蓄力、可选蓄力、离散连射与连续武器触发方式；热量可按每发或每秒累积。内置反馈共振器适配使用原版射弹、原生蓄力显示与原版音效。
- 对模组作者提供版本化 Provider 契约 v2/v3、扩展 SDK、投影规划 API 与 Native Gateway C ABI。v3 已为连续光束和制导武器提供运行时协议，具体光束或导弹弹种由后续射弹模组实现。

## 安装

先安装带有 C++ Mod 支持的 Subnautica 2 版 UE4SS，再将压缩包中的 `TadpoleWeaponFramework` 文件夹解压到：

```text
Subnautica2\Binaries\Win64\ue4ss\Mods\TadpoleWeaponFramework\
```

安装后目录应直接包含 `enabled.txt`、`version.txt`、`dlls\main.dll`、`Scripts\`、`Textures\` 与 `docs\`。重启游戏后，在 `UE4SS.log` 中应看到 `[TadpoleWeaponFramework] loaded v0.51.0-probe.46`。

## 许可证

蝌蚪号武器框架以 MIT 许可证发布，版权声明为 Copyright (c) 2026 l-gxy-l。发布 ZIP 的根目录随附完整的 `LICENSE` 文本，与 `TadpoleWeaponFramework/` 目录并列；UE4SS 等第三方依赖适用各自许可证。仓库中的 `CLAUDE.md`、`.claude/` 与 `.claudeignore` 是维护者设置的技术性提示，不改变 MIT 许可证授予的权利。

## 配置

推荐安装 `SN2ModSettingsRemade`。模组提供完整的中文与英文设置页，可修改主武器键、副武器键、主预设直选键、管理面板与 AutoAim 组合键、HUD 样式与透明度、载具速度继承倍率、前向发射增益和最大直射距离等。设置更改在后续输入或事件中读取，不增加逐帧设置轮询。

未安装设置模组或需要核对默认值时，可查看 `config.lua`。主要默认值包括：

- 主武器键 `LeftMouseButton`，副武器键 `CapsLock`。
- 主预设循环键 `X`，主预设直选键 `One`、`Two`、`Three`、`Four`。
- 武器管理面板 `Ctrl+U`，AutoAim `Ctrl+F`。
- `CarrierVelocityScale = 1.0`，`LaunchForwardBoostMetersPerSecond = 12.5`，`ProjectileMaxTravelMeters = 150.0`。
- `HudEnabled = true`，`HudStyle = "Arc"`，`HudOpacity = 0.86`。

## 当前武器与底盘

| 底盘 | 槽位 | 说明 |
| --- | ---: | --- |
| Scout Ray Chassis | 4 | 右内默认提供内置反馈弹；其余槽位由实际安装的模块物品决定，可接入独立 Proton Barrage Provider |
| Haul Chassis | 2 | 左右槽由实际安装的模块物品决定，可使用反馈弹或独立 Proton Barrage Provider |
| 裸 Tadpole | 0 | 不开放武器、HUD 或管理面板 |
| Seafrog Chassis | 0 | 当前不指定任何武器系统 |

## 默认按键

| 功能 | 默认键 | 说明 |
| --- | --- | --- |
| 主武器开火 | 鼠标左键 | 驱动当前主键预设列中启用的全部槽位 |
| 副武器开火 | `CapsLock` | 驱动全部启用的副武器槽位 |
| 主预设循环 | `X` | 按 1→2→3→4→1 切换主键接通的预设列 |
| 主预设直选 | `1` `2` `3` `4` | 直接切换到面板从左往右的四列主预设 |
| 武器管理面板 | `Ctrl+U` | 打开或关闭；也可使用设置项修改 |
| 打开槽位库存 | 在管理面板点击武器槽 | 打开该物理槽对应的原生 1×1 库存 |
| AutoAim | `Ctrl+F` | 开启或关闭载具自动瞄准 |

## 控制台命令

```text
TWF_Status                  查看当前驾驶会话、宿主、武器实例与输入通道
TWF_DumpModules             列出已注册的射弹 Provider 及其蓄力效果
TWF_Damage                  查看 DamageFramework 发布统计
TWF_Install <provider-id>   增加测试用虚拟模块数量
TWF_Uninstall <provider-id> 移除一个测试用虚拟模块
TWF_ClearVirtual            清空全部虚拟模块
TWF_Fire [channel-id]       通过控制台请求发射当前解析到的武器
TWF_NativeInventoryOpen [slot]  打开当前载具槽位库存
TWF_NativeInventoryClose    关闭当前原生槽位库存
```

## 兼容性

- 需要 Windows x64 版 Subnautica 2 与支持 C++ Mod 的 UE4SS Subnautica 2 fork。
- `SN2ModSettingsRemade` 为可选推荐依赖，用于图形化设置页与本地化选项；框架本身不要求其他模组。
- `DamageFramework` 为可选依赖。安装后，Provider 可通过公开接口提交直接命中或范围伤害；未安装时框架与武器仍可运行，但不会由该公共通道结算伤害。
- `ProtonBarrageModule v1.0.0`（Proton Barrage／质子火力网）是独立维护的可选伴生模组，本框架压缩包不包含它的脚本、DLL 或 cooked 资产。
- `PowerfulFeedbackResonator`、`TadpoleOmniManeuver` 等其他模组均为独立可选模组；框架不修改它们。
- 当前支持键盘与鼠标输入，手柄按钮尚未接入。

## 多人游戏限制

本版本仅在单人游戏中完成实机验证。多人游戏尚未专项验证；由于框架使用本地输入桥、客户端原生 HUD、原生库存宿主逐槽绑定与载具 AutoAim，不保证在客户端或专用服务器环境中具有相同的发射、同步、保存或瞄准行为。多人环境使用前应先在测试存档确认。

## 已验证状态

`0.51.0-probe.46` 是已完成实机验证的 Stable6，功能代码与验证时二进制保持一致。实机会话验证了原生输入与预设 1–4 切换、Scout Ray 四槽加载、Proton Barrage 原生池连续发射 200 发、热条过热锁定与冷却恢复、AutoAim、原生保存事件提交槽位账本、世界卸载、三次地图切换与正常退出，未出现输入回调错误、TWF Lua 错误或崩溃。

自动化回归覆盖 Lua 语法、38 项单元检查、运行时冒烟、Provider v3、Native Gateway、AutoAim 原生桥与运动策略、设置本地化、Ray/Haul 库存账本迁移与生命周期，以及两个原生测试程序。原生 PDA 双库存的打开、拖放与关闭由自动化 Hook/生命周期回归覆盖；该实机会话本身未触发库存 UI 开关分支。

## 相对上一发布版的变更

这是首个公开发布版本，没有上一公开版本。`feat(tadpole-weapon-framework): initial public release`：包含底盘武器宿主、Ray/Haul 逐槽原生库存与持久化、主/副武器预设、连续弧形与原生进度条 HUD、原生事件输入桥、AutoAim、热管理、反馈弹适配、Provider 契约 v2/v3、扩展 SDK 与 Native Gateway。

（----------------分隔线-------------------）

# Tadpole Weapon Framework 0.51.0-probe.46

Mod ID: `TadpoleWeaponFramework`

Tadpole Weapon Framework is a modular weapon system for the Tadpole and its supported chassis in Subnautica 2. TWF owns physical hardpoints, per-slot native inventories, input channels, weapon instances, trigger modes, thermal state and cooling, continuous HUD rendering, vehicle AutoAim, and projectile Provider integration. Projectile speed, damage, lifespan, and flight behaviour remain owned by the selected Provider or companion projectile mod.

## Features

- Scout Ray Chassis exposes four independent weapon slots and Haul Chassis exposes two. The bare Tadpole and Seafrog Chassis currently expose no weapon system.
- Every physical slot is backed by its own native 1×1 inventory. Click a slot in the weapon management panel to open that inventory and drag modules into it; items stay in the slot where they were placed and are committed through the game's native save-start event to an external ledger. If a saved module came from an uninstalled projectile mod, or an unmapped item is inserted into a dedicated slot, the framework clears that stale occupancy when the slot is entered so the weapon slot cannot remain permanently blocked.
- The management panel gives every slot four primary-fire presets and an independent secondary-fire checkbox. The primary key drives enabled slots in the currently selected preset column; the secondary key drives all enabled secondary slots.
- Two HUD styles are available in settings: segmented arcs and native side progress bars. Charge progress, heat gain, and cooling are driven by continuous native masks or progress bars without Lua frame polling.
- AutoAim is off by default and toggled with `Ctrl+F`. When enabled, visible creatures inside a 45° forward reticle cone and 120 m range are considered, preferring larger creatures and then native ranking rules; every slot still checks its own horizontal and pitch limits.
- Trigger modes include instant, required hold, optional hold, discrete automatic fire, and continuous fire. Thermal load can accumulate per shot or per second. The built-in feedback-resonator adapter uses the vanilla projectile, vanilla charge presentation, and native sounds.
- Mod authors receive versioned Provider contracts v2/v3, the extension SDK, the projectile planning API, and the Native Gateway C ABI. The v3 runtime includes protocols for continuous beams and guided weapons; actual beam and missile projectile types remain separate future projectile mods.

## Installation

Install UE4SS for Subnautica 2 with C++ mod support, then extract the `TadpoleWeaponFramework` folder from the archive into:

```text
Subnautica2\Binaries\Win64\ue4ss\Mods\TadpoleWeaponFramework\
```

The installed folder should directly contain `enabled.txt`, `version.txt`, `dlls\main.dll`, `Scripts\`, `Textures\`, and `docs\`. After restarting the game, `UE4SS.log` should contain `[TadpoleWeaponFramework] loaded v0.51.0-probe.46`.

## License

Tadpole Weapon Framework is released under the MIT License. Copyright (c) 2026 l-gxy-l. The release ZIP includes the full `LICENSE` text at its root alongside the `TadpoleWeaponFramework/` folder; third-party dependencies such as UE4SS remain under their own licenses. The technical notices in `CLAUDE.md`, `.claude/`, and `.claudeignore` express the maintainer's preferences and do not modify the rights granted by the MIT License.

## Configuration

Installing `SN2ModSettingsRemade` is recommended. The mod provides complete Chinese and English settings pages for primary and secondary fire keys, direct primary-preset keys, the management and AutoAim chords, HUD style and opacity, carrier velocity inheritance, forward launch boost, and maximum straight-line travel distance. Changes are read on later input or events without per-frame settings polling.

Without the settings mod, or when checking defaults, see `config.lua`. Main defaults include:

- Primary fire: `LeftMouseButton`; secondary fire: `CapsLock`.
- Primary preset cycle: `X`; direct presets: `One`, `Two`, `Three`, `Four`.
- Weapon management panel: `Ctrl+U`; AutoAim: `Ctrl+F`.
- `CarrierVelocityScale = 1.0`, `LaunchForwardBoostMetersPerSecond = 12.5`, and `ProjectileMaxTravelMeters = 150.0`.
- `HudEnabled = true`, `HudStyle = "Arc"`, and `HudOpacity = 0.86`.

## Current weapons and chassis

| Chassis | Slots | Details |
| --- | ---: | --- |
| Scout Ray Chassis | 4 | The right-inner slot provides the built-in feedback projectile; other slots follow the installed module items and can use the separately maintained Proton Barrage Provider |
| Haul Chassis | 2 | Left and right slots follow installed module items and can use the feedback projectile or separate Proton Barrage Provider |
| Bare Tadpole | 0 | No weapons, HUD, or management panel |
| Seafrog Chassis | 0 | Currently assigned no weapon system |

## Default controls

| Action | Default | Details |
| --- | --- | --- |
| Primary fire | Left mouse button | Drives every enabled slot in the active primary preset column |
| Secondary fire | `CapsLock` | Drives every enabled secondary slot |
| Cycle primary preset | `X` | Cycles the primary-connected column through 1→2→3→4→1 |
| Select primary preset | `1` `2` `3` `4` | Directly selects one of the four columns from left to right |
| Weapon management panel | `Ctrl+U` | Opens or closes the panel; rebindable in settings |
| Open slot inventory | Click a weapon slot in the panel | Opens that physical slot's native 1×1 inventory |
| AutoAim | `Ctrl+F` | Enables or disables vehicle aim assistance |

## Console commands

```text
TWF_Status                      Show the current pilot session, host, instances, and input channels
TWF_DumpModules                 List registered projectile Providers and their charge effects
TWF_Damage                      Show DamageFramework publication statistics
TWF_Install <provider-id>       Add one virtual test module
TWF_Uninstall <provider-id>     Remove one virtual test module
TWF_ClearVirtual                Clear all virtual modules
TWF_Fire [channel-id]           Request a console shot from currently resolved weapons
TWF_NativeInventoryOpen [slot]  Open the current vehicle slot inventory
TWF_NativeInventoryClose        Close the current native slot inventory
```

## Compatibility

- Requires Windows x64 Subnautica 2 and the C++-capable UE4SS fork for Subnautica 2.
- `SN2ModSettingsRemade` is an optional recommended dependency for the graphical settings page and localized choices; the framework itself requires no other mod.
- `DamageFramework` is optional. When installed, Providers may submit direct hits and area damage through its public interface. Without it, the framework and weapons still run, but that shared damage path is unavailable.
- `ProtonBarrageModule v1.0.0` (Proton Barrage) is an independently maintained optional companion. This framework archive does not contain its scripts, DLL, or cooked assets.
- `PowerfulFeedbackResonator`, `TadpoleOmniManeuver`, and other mods are independent optional projects and are not modified by this framework.
- Keyboard and mouse input are supported; gamepad buttons are not currently connected.

## Multiplayer limitations

This version has been physically tested in single-player only. Multiplayer has not been specifically verified. Because the framework uses a local input bridge, client-side native HUD drivers, per-slot native inventory host bindings, and vehicle AutoAim, firing, replication, persistence, or aiming may differ for clients or dedicated servers. Test in a disposable multiplayer session before relying on it there.

## Verified status

`0.51.0-probe.46` is the physically verified Stable6 build and keeps the same functional code as the tested binary. The live session verified native input and presets 1–4, Scout Ray four-slot loading, 200 pooled Proton Barrage shots, thermal overheat lockout and recovery, AutoAim, native save-start ledger commit, world unload, three map transitions, and a clean exit without input callback errors, TWF Lua errors, or crashes.

Automated regression covers Lua syntax, 38 unit checks, the runtime smoke test, Provider v3, Native Gateway, the native AutoAim bridge and motion policy, settings localization, Ray/Haul inventory ledger migration and lifecycle, and both native test executables. Opening, dragging inside, and closing the native dual-inventory UI are covered by automated Hook and lifecycle regressions; that live session did not exercise the inventory UI open/close branch.

## Changes since the previous release

This is the first public release; there is no previous public version. `feat(tadpole-weapon-framework): initial public release` includes chassis weapon hosts, per-slot native Ray/Haul inventories and persistence, primary/secondary presets, continuous arc and native-bar HUDs, the native event input bridge, AutoAim, thermal management, the feedback-resonator adapter, Provider contracts v2/v3, the extension SDK, and the Native Gateway.
