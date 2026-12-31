# Tadpole Weapon Framework — Mod Developer Guide

Tadpole Weapon Framework is a runtime for weapons mounted on the Tadpole and its supported chassis. The framework owns physical weapon slots, input channels, trigger and thermal state, HUD leases, vehicle AutoAim, per-slot native inventories, and native event dispatch. A projectile mod supplies the projectile itself: its item mapping, launch or steering backend, damage, visuals, and gameplay tuning.

The complete reference files ship inside the mod under `docs/`: `EXTENSION_SDK.md`, `PROVIDER_CONTRACT_V3.md`, `PROVIDER_CONTRACT_V2.md`, `NATIVE_GATEWAY_ABI_V1.md`, `NATIVE_CARRIER.md`, `NATIVE_AIM_RESOLVER_ABI_V1.md`, and `FILE_LAYOUT.md`. The C headers are under `include/`.

## **1. Integration paths**
The public Lua SDK is `_G.TadpoleWeaponFrameworkAPI`, also called TWF in this guide. It is available only to code executing inside the framework's own Lua state, such as trusted content loaded by TWF or an adapter explicitly injected into that state. A normal external UE4SS Lua Mod has a separate Lua state and cannot directly read this global.

For an external projectile mod, the practical path is a native bridge or companion DLL that registers its native backend through the TWF Gateway C ABI and provides the startup registration glue executed inside TWF's Lua state. `ProtonBarrageModule v1.0.0` (Proton Barrage) is a working reference for this native-companion architecture. It is maintained separately and is not bundled with TWF.

Native backends should also read `docs/NATIVE_GATEWAY_ABI_V1.md`. TWF and the companion both ship `main.dll`, so resolve Gateway exports from the loaded module under `Mods\TadpoleWeaponFramework\`; do not rely on an ambiguous same-name import. Register on the GameThread after UE4SS initialization and unregister during backend shutdown.

## **2. Minimum registration flow**
All IDs must be namespaced, for example `author.mod:plasma_orb`. Register in this order: audio/effect cues, charge effects, the projectile Provider, then optional module-item mappings and optional HUD providers. Call `whenReady(callback)` if work must wait until validation finishes. Registration is transactional; duplicate or invalid records are rejected.

The following skeleton runs inside TWF's Lua state. `launch_my_native_orb` represents your native bridge helper; returning `ok` by itself does not create or launch an actor.

```lua
local TWF = _G.TadpoleWeaponFrameworkAPI
local id = "author.mod:plasma_orb"

assert(TWF.registerProjectile({
    contractVersion = 3,
    projectileKind = "custom",
    id = id,
    displayName = "Plasma Orb",
    aimMotion = { policy = "direct" },
    provider = {
        describeAimMotion = function(context)
            return {
                baseSpeedCentimetersPerSecond = 1800,
                inheritsCarrierVelocity = true,
            }
        end,
        fire = function(context)
            return launch_my_native_orb(context)
        end,
    },
}))

-- The item type is owned by your mod. Plugin-mounted content can use /AuthorMod/...
assert(TWF.registerModuleItem(id,
    "/AuthorMod/Items/DA_PlasmaOrbModule_ItemType.DA_PlasmaOrbModule_ItemType"))
```

For Scout Ray and Haul, the mapped module actually placed in a physical 1x1 slot is the installation fact. The slot binds to your Provider; no fixed mount list or placeholder quantity is required. Register mappings during startup before the player first binds a weapon inventory. If your mod is later uninstalled, its now-unmapped saved item is cleared when that slot is entered instead of permanently blocking the slot. Do not declare inventory item fields inside the projectile manifest.

## **3. Choose a projectile contract**
Contract v2 remains accepted for existing instant, hold, and auto Providers. New mods should use contract v3 so they can select direct, guided, or beam behaviour explicitly.

- Instant: omit `trigger` or use `trigger = { kind = "instant" }`; implement `fire(context)`.
- Hold charge: use `trigger = { kind = "hold_required", holdSeconds = n }` or `hold_optional` with `fullChargeSeconds`; optional `canStartCharge(context)` gates charging.
- Automatic fire: use `trigger = { kind = "auto", intervalSeconds = n }`; TWF invokes `fire(context)` once per interval while held with one-shot GameThread callbacks. No Lua polling loop is needed.
- Continuous weapon: use `trigger = { kind = "continuous" }` and implement `startContinuous(context)` plus `stopContinuous(context)`. Return a native handle from start; release, cancellation, slot changes, panel opening, and overheat call stop with that handle.

Provider callbacks execute on the GameThread. Return `{ ok = true, handle = value }` on success or `{ ok = false, reason = "..." }` on failure. Optional lifecycle callbacks include `onAttach`, `onDetach`, `onTriggerEvent`, and `describeAimMotion`.

## **4. AutoAim and projectile motion**
Vehicle AutoAim chooses visible targets only; it does not choose a projectile type or calculate that projectile's lead. Each Provider declares how it consumes the selected slot direction.

- `aimMotion.policy = "direct"` is for straight-flight projectiles. `describeAimMotion` supplies intrinsic base speed and whether the carrier velocity is inherited. TWF computes direct-fire lead and velocity compensation at launch. `launchForwardBoostMetersPerSecond` may override the global forward launch boost for that projectile.
- `aimMotion.policy = "guided"` passes `aimTargetToken` and the fire-time `guidedTarget = { token, position, velocity }` snapshot. TWF does not add direct-fire lead. Your native backend owns steering, turn or acceleration limits, target loss, tracking updates, and despawn. A token is an identity for backend resolution, not a UObject.
- `aimMotion.policy = "beam"` passes the raw slot `aimDirection` and `aimPoint` with no target token or lead. Continuous beams normally pair this with `trigger.kind = "continuous"`; the native backend owns hit scanning, cadence, visuals, and cleanup.

`TWF.planProjectile(request)` is a pure read-only helper for straight-flight geometry and velocity. It applies the carrier's complete Pitch/Yaw/Roll rotation, spawn offset, intrinsic speed, optional carrier inheritance, optional one-shot forward boost, and distance-to-travel-time calculation. It does not read the world, spawn an actor, or modify velocity. `TWF.getActiveWeaponVehicle()` returns the currently piloted weapon-capable actor for safe, temporary idle work such as native resource prewarming.

## **5. Thermal weapons**
An automatic Provider may declare one thermal model. Capacity is owned by TWF at 100%; projectile manifests must not set capacity.

```lua
trigger = { kind = "auto", intervalSeconds = 0.2 },
thermal = { model = "perShot", heatPerShot = 5.5, coolPerSecond = 50.0 }
-- or
thermal = { model = "perSecond", heatPerSecond = 12.0, coolPerSecond = 50.0 }
```

Both rates use percentage points per second; `heatPerShot` uses percentage points per shot. `perShot` adds heat only after a successful `fire`; `perSecond` integrates while firing. Stopping fire cools immediately. At 100% TWF locks further firing until heat returns to zero, then automatically resumes if the input is still held. Continuous weapons may use only `perSecond`. Thermal Providers cannot bind a charge effect. Providers receive `thermal_overheated`, `thermal_ready`, and `thermal_empty` through `onTriggerEvent`.

## **6. Native simulation, damage, and performance**
Do not spawn, steer, or animate projectiles in a Lua frame loop, and do not poll the world every frame. Lua handles registration, input-result and thermal events; the durable simulation belongs in your native carrier, Gateway backend, Niagara, FMOD, or other native system. TWF already supplies event-driven auto fire, continuous start/stop, charge display logic, thermal timers, input edges, and AutoAim visibility tracking.

The Gateway exports versioned C symbols for backend registration, synchronous Invoke on the GameThread, opaque backend handles, and a bounded copied event queue (512 entries). All ABI structures begin with `struct_size`; requests and descriptors also carry `abi_version = 1`. Queue overflow is reported to the caller. Never call another mod's Lua state from a worker thread or the UE4SS EventLoop.

Native carriers may submit damage through `TWF.publishDirectDamage(request)` when `DamageFramework` is installed. Actor, component, bone, hit point, and normal must come from a real native hit. A successful return means only that the request was submitted to the publisher queue; it does not confirm that the target was damageable, took damage, or died. Providers that do not use DamageFramework own their damage path.

## **7. Compatibility checklist**
Before publishing a projectile mod, verify that it registers before weapon inventories bind, declares every module-item mapping it owns, returns valid Provider results, runs all game/native interactions on the GameThread, works after map transitions, and leaves no polling timers while idle. Test a save with the module installed, reload it, fire from each intended slot, exercise overheat recovery when applicable, then uninstall the projectile mod and confirm the stale slot clears cleanly. Contract v3 provides beam and guided protocols; a new projectile type still needs its own native implementation for hit scanning, guidance, damage, and cleanup.

(-------------分隔线------------)

# 蝌蚪号武器框架 — 模组开发者指南

蝌蚪号武器框架是运行在蝌蚪号及受支持底盘上的模块化武器运行时。框架负责物理武器槽、输入通道、触发与热量状态、HUD 租约、载具 AutoAim、逐槽原生库存和原生事件派发。射弹模组负责射弹本身：模块物品映射、发射或制导后端、伤害、视觉表现以及玩法数值。

完整参考文档随模组位于 `docs/`：`EXTENSION_SDK.md`、`PROVIDER_CONTRACT_V3.md`、`PROVIDER_CONTRACT_V2.md`、`NATIVE_GATEWAY_ABI_V1.md`、`NATIVE_CARRIER.md`、`NATIVE_AIM_RESOLVER_ABI_V1.md` 和 `FILE_LAYOUT.md`；C 头文件位于 `include/`。

## **1. 接入路径**
公开 Lua SDK 是 `_G.TadpoleWeaponFrameworkAPI`，以下简称 TWF。它只供在框架自身 Lua 状态内执行的代码使用，例如由 TWF 加载的可信内容，或明确注入该状态的适配脚本。普通外部 UE4SS Lua Mod 使用独立 Lua 状态，不能直接读取这个全局表。

外部射弹模组应采用原生桥接 DLL 或伴生 DLL：通过 TWF Gateway C ABI 注册原生后端，并准备在 TWF Lua 状态内执行的启动注册脚本。`ProtonBarrageModule v1.0.0`（Proton Barrage／质子火力网）是这种原生伴生架构的可用参考；它独立维护，不随 TWF 一起分发。

原生后端还应阅读 `docs/NATIVE_GATEWAY_ABI_V1.md`。TWF 与伴生模组都会提供名为 `main.dll` 的文件，因此必须从 `Mods\TadpoleWeaponFramework\` 下已加载的模块解析 Gateway 导出函数，不能使用会产生歧义的同名导入。请在 UE4SS 初始化完成后的 GameThread 注册后端，并在后端关闭时注销。

## **2. 最小注册流程**
所有 ID 必须带命名空间，例如 `author.mod:plasma_orb`。推荐注册顺序为：音频／效果 cue、蓄力效果、射弹 Provider，然后是可选的模块物品映射和 HUD Provider。如果某项工作必须等验证完成，请调用 `whenReady(callback)`。注册是事务式的，重复或无效记录会被拒绝。

以下示例在 TWF 的 Lua 状态内执行。`launch_my_native_orb` 代表你自己的原生桥接函数；仅返回 `ok` 并不会生成或发射 Actor。

```lua
local TWF = _G.TadpoleWeaponFrameworkAPI
local id = "author.mod:plasma_orb"

assert(TWF.registerProjectile({
    contractVersion = 3,
    projectileKind = "custom",
    id = id,
    displayName = "Plasma Orb",
    aimMotion = { policy = "direct" },
    provider = {
        describeAimMotion = function(context)
            return {
                baseSpeedCentimetersPerSecond = 1800,
                inheritsCarrierVelocity = true,
            }
        end,
        fire = function(context)
            return launch_my_native_orb(context)
        end,
    },
}))

-- ItemType 由你的模组提供；cooked 内容插件可使用 /AuthorMod/... 路径。
assert(TWF.registerModuleItem(id,
    "/AuthorMod/Items/DA_PlasmaOrbModule_ItemType.DA_PlasmaOrbModule_ItemType"))
```

对 Scout Ray 与 Haul 而言，玩家实际放进物理 1×1 槽位的映射模块就是安装事实。该槽会直接绑定你的 Provider，不需要固定挂架列表或占位数量。请在玩家首次绑定武器库存之前完成模块映射注册。如果之后卸载了你的射弹模组，旧存档中已无映射的物品会在进入该槽时被清除，不会永久阻塞槽位。不要在射弹 manifest 内声明库存物品字段。

## **3. 选择射弹契约**
契约 v2 继续兼容既有瞬时、蓄力和自动连射 Provider。新模组建议使用契约 v3，以明确选择直射、制导或光束行为。

- 瞬时：省略 `trigger` 或写 `trigger = { kind = "instant" }`，实现 `fire(context)`。
- 按住蓄力：使用 `trigger = { kind = "hold_required", holdSeconds = n }`，或使用带 `fullChargeSeconds` 的 `hold_optional`；可选 `canStartCharge(context)` 控制能否开始蓄力。
- 自动连射：使用 `trigger = { kind = "auto", intervalSeconds = n }`。按住期间 TWF 按间隔调用 `fire(context)`，每次只排一个 GameThread 一次性回调，不需要自己写 Lua 轮询循环。
- 连续武器：使用 `trigger = { kind = "continuous" }` 并实现 `startContinuous(context)` 与 `stopContinuous(context)`。开始时返回原生句柄；松手、取消、槽位变化、打开面板或过热时，框架会用该句柄调用停止方法。

Provider 回调在 GameThread 执行。成功返回 `{ ok = true, handle = value }`，失败返回 `{ ok = false, reason = "..." }`。可选生命周期回调包括 `onAttach`、`onDetach`、`onTriggerEvent` 和 `describeAimMotion`。

## **4. AutoAim 与射弹运动策略**
载具 AutoAim 只选择可见目标，不决定射弹类型，也不替某种射弹计算提前量。每个 Provider 自行声明如何消费槽位方向。

- `aimMotion.policy = "direct"` 用于直射弹。`describeAimMotion` 提供固有弹速和是否继承载具速度；TWF 在发射时计算直射提前量与速度补偿。可用 `launchForwardBoostMetersPerSecond` 单独覆盖该射弹的全局前向发射增益。
- `aimMotion.policy = "guided"` 会传递 `aimTargetToken` 与发射时快照 `guidedTarget = { token, position, velocity }`。TWF 不添加直射提前量。转向、转弯率或加速度限制、目标丢失、持续跟踪与销毁都由原生后端负责。token 是供后端解析目标身份的数值，不是 UObject。
- `aimMotion.policy = "beam"` 只传递槽位原始 `aimDirection` 与 `aimPoint`，不提供目标 token 或提前量。连续光束通常与 `trigger.kind = "continuous"` 配对，命中扫描、伤害节奏、视觉和停止清理均由原生后端负责。

`TWF.planProjectile(request)` 是直射弹的纯计算工具，不读取世界、不生成 Actor、不修改速度。它会按载具完整 Pitch/Yaw/Roll 姿态应用挂架偏移、固有弹速、可选载具速度继承、可选一次性前向增益，并按距离计算飞行时间。`TWF.getActiveWeaponVehicle()` 返回当前驾驶中的可用武器载具 Actor，可用于安全的临时预热等空闲工作。

## **5. 热量武器**
自动连射或连续 Provider 可以声明一种热量模型。容量由 TWF 固定为 100%，射弹 manifest 不得设置容量。

```lua
trigger = { kind = "auto", intervalSeconds = 0.2 },
thermal = { model = "perShot", heatPerShot = 5.5, coolPerSecond = 50.0 }
-- 或
thermal = { model = "perSecond", heatPerSecond = 12.0, coolPerSecond = 50.0 }
```

升温与冷却速率单位均为百分点／秒，`heatPerShot` 为百分点／发。`perShot` 只在 `fire` 成功后升温；`perSecond` 在实际开火期间按时间积分。停火后立即按冷却速率下降。达到 100% 后 TWF 锁定后续发射，直到热量回到零；如果按键仍保持，则自动恢复输出。连续武器只能使用 `perSecond`；带热量的 Provider 不能绑定蓄力效果。Provider 会通过 `onTriggerEvent` 收到 `thermal_overheated`、`thermal_ready` 和 `thermal_empty`。

## **6. 原生模拟、伤害与性能**
不要在 Lua 帧循环中生成、移动或驱动射弹动画，也不要每帧扫描世界。Lua 只负责注册、处理发射结果与热量事件；持续模拟应放在原生载体、Gateway 后端、Niagara、FMOD 或其他原生系统中。TWF 已提供事件驱动连射、连续开始／停止、蓄力显示逻辑、热量定时、输入边沿和原生 AutoAim 可见性检测。

Gateway 导出带版本的 C 符号，用于后端注册、GameThread 同步 Invoke、后端私有句柄和容量 512 的有界事件复制队列。所有 ABI 结构首字段为 `struct_size`，请求和描述符还带 `abi_version = 1`。队列满时会向调用者返回错误。禁止从工作线程或 UE4SS EventLoop 调用其他模组的 Lua 状态。

若安装了 `DamageFramework`，原生载体可通过 `TWF.publishDirectDamage(request)` 提交伤害。Actor、组件、骨骼、命中点和法线必须来自真实的原生命中信息。返回成功只表示请求已写入发布者队列，不代表目标可受伤、已扣血或已死亡。不使用 DamageFramework 的 Provider 可以自行负责伤害路径。

## **7. 发布前检查**
发布射弹模组前，请确认：在武器库存首次绑定前完成注册；声明自身拥有的全部模块物品映射；Provider 返回有效结果；所有游戏对象和原生交互都在 GameThread 执行；地图切换后可继续使用；空闲时不残留轮询定时器。请测试安装模块后的保存与重载、从每个目标槽位发射、适用时的过热恢复，然后卸载射弹模组并确认失效槽位能干净清除。契约 v3 已提供光束与制导协议，但新的射弹类型仍需要自己的原生命中扫描、制导、伤害与清理实现。
