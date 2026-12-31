Modular weapon framework for the Tadpole and supported chassis. Adds native per-slot inventories, fire presets, continuous HUDs, AutoAim, thermal control, and Provider SDK support. 为蝌蚪号及受支持底盘的提供模块化武器框架，提供逐槽原生库存、主副预设、连续 HUD、AutoAim、热量管理与射弹 Provider 扩展支持。

## **Description**

Tadpole Weapon Framework is a modular weapon system for the Tadpole and its supported chassis in Subnautica 2. It manages physical weapon slots, per-slot native inventories, fire controls, continuous HUD displays, thermal limits, vehicle AutoAim, and projectile Provider integration while leaving projectile stats and behaviour to Providers or separate projectile mods.
## **Installation instructions**
Install UE4SS for Subnautica 2 with C++ mod support, extract the TadpoleWeaponFramework folder from the archive into the game's Binaries\Win64\ue4ss\Mods directory, and restart the game. SN2ModSettingsRemade is recommended for the in-game settings page. Installed companion and damage mods are separate downloads.
## **Main features**
Adds four independent weapon slots to Scout Ray Chassis and two to Haul Chassis, each backed by its own native 1×1 inventory with drag-and-drop placement and save persistence. Unmapped items left by an uninstalled projectile mod are cleared from their slot instead of blocking it. The weapon management panel provides four primary-fire presets and independent secondary-fire activation per slot. Two switchable continuous HUD styles show charge and thermal state without Lua frame polling. AutoAim selects visible creatures inside a 120 m reticle cone and respects each slot's own aim limits. Trigger modes include instant, hold charge, automatic fire, and continuous fire, with configurable per-shot or per-second thermal load. The built-in feedback-resonator adapter uses the vanilla projectile, native charge presentation, and native sounds. A versioned Provider SDK and native gateway are included for projectile mod authors.
## **Requirements**
UE4SS for Subnautica 2 with C++ mod support is required. SN2ModSettingsRemade is optional and recommended for graphical settings. DamageFramework is optional for shared damage settlement. ProtonBarrageModule v1.0.0 (Proton Barrage) is a separately maintained optional companion and is not bundled. Keyboard and mouse are supported; gamepad input is not currently supported. Single-player is physically verified; multiplayer is unverified and may differ for clients or dedicated servers.
## **License**
Tadpole Weapon Framework is released under the MIT License. Copyright (c) 2026 l-gxy-l. The release ZIP places the full `LICENSE`, `NEXUS_DEVELOPERS.md`, and `NEXUS_RELEASE.md` at its root alongside the `TadpoleWeaponFramework/` folder. Third-party dependencies remain under their own licenses. Technical notices in `CLAUDE.md` and `.claude/` express maintainer preferences and do not modify the MIT License.
(-------------分隔线------------)
## **Description**
蝌蚪号武器框架是面向《Subnautica 2》蝌蚪号及其受支持底盘的模块化武器系统。框架管理物理武器槽、逐槽原生库存、开火控制、连续 HUD、热量限制、载具 AutoAim 与射弹 Provider 接入；射弹数值与行为仍由 Provider 或独立射弹模组负责。
## **Installation instructions**
先安装带有 C++ Mod 支持的 Subnautica 2 版 UE4SS，再将压缩包中的 TadpoleWeaponFramework 文件夹解压到游戏的 Binaries\Win64\ue4ss\Mods 目录，然后重启游戏。推荐安装 SN2ModSettingsRemade 以使用图形化设置页；伴生射弹模组与伤害模组需要单独安装。
## **Main features**
为 Scout Ray Chassis 增加 4 个独立武器槽、为 Haul Chassis 增加 2 个武器槽，每槽均使用独立的原生 1×1 库存，支持拖放放置、逐槽图标与跨存档保存。已卸载射弹模组遗留的未映射物品会自动从槽内清除，不再永久阻塞对应武器槽。武器管理面板为每个槽提供四列主武器预设与独立副武器启用状态。两套可切换的连续 HUD 用于显示蓄力与热量，不运行 Lua 逐帧轮询。AutoAim 会在 120 米准星圆锥内选择可见生物，并分别遵守各槽自己的转动范围。触发模式支持瞬时、按住蓄力、连射与连续武器，热量可按每发或每秒累积。内置反馈共振器适配使用原版射弹、原生蓄力显示与原版音效。框架还提供版本化 Provider SDK 与原生网关，方便射弹模组作者扩展新弹种。
## **Requirements**
需要带有 C++ Mod 支持的 Subnautica 2 版 UE4SS。SN2ModSettingsRemade 为可选推荐依赖，用于图形化设置页；DamageFramework 为可选的公共伤害结算依赖。ProtonBarrageModule v1.0.0（Proton Barrage／质子火力网）是独立维护的可选伴生模组，未包含在本压缩包内。当前支持键盘与鼠标，尚未接入手柄输入。单人游戏已完成实机验证；多人游戏尚未验证，客户端或专用服务器上的行为可能不同。
## **License**
蝌蚪号武器框架以 MIT 许可证发布，版权声明为 Copyright (c) 2026 l-gxy-l。发布 ZIP 的根目录随附完整的 `LICENSE`、`NEXUS_DEVELOPERS.md` 与 `NEXUS_RELEASE.md`，与 `TadpoleWeaponFramework/` 目录并列；第三方依赖仍适用各自许可证。`CLAUDE.md` 与 `.claude/` 中的技术性提示表达维护者的偏好，不改变 MIT 许可证。
