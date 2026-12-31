-- 蝌蚪号武器框架 0.51.0-probe.46 - thin bootstrap + event orchestration

package.path = package.path
    .. ";ue4ss/Mods/TadpoleWeaponFramework/Scripts/?.lua"
    .. ";ue4ss/Mods/TadpoleWeaponFramework/?.lua"

local config = require("config")
local Registry = require("framework.kernel.registry")
local ProjectileModules = require("framework.kernel.projectile_modules")
local ChassisSlotInventory = require("framework.kernel.chassis_slot_inventory")
local LoadoutRuntime = require("framework.runtime.loadout_runtime")
local InputRouter = require("framework.kernel.input_router")
local HudService = require("framework.services.hud_service")
local SlotCatalog = require("framework.host.slot_catalog")
local SlotActivation = require("framework.host.slot_activation")
local SlotPanel = require("ui.slot_panel.controller")
local WeaponHost = require("framework.host.weapon_host")
local AudioPlayer = require("framework.services.audio")
local ParameterRamp = require("framework.services.parameter_ramp")
local DamageService = require("framework.services.damage_service")
local Support = require("framework.support")
local Sessions = require("framework.runtime.sessions")
local WeaponRuntime = require("framework.runtime.weapon_runtime")
local AutoFireRuntime = require("framework.runtime.auto_fire_runtime")
local ContinuousRuntime = require("framework.runtime.continuous_runtime")
local ThermalRuntime = require("framework.runtime.thermal_runtime")
local ConsoleCommands = require("framework.runtime.console_commands")
local InputRuntime = require("framework.runtime.input_runtime")
local WeaponInventoryProbe = require("framework.runtime.weapon_inventory_probe")
local HudRuntime = require("framework.runtime.hud_runtime")
local AimAssist = require("framework.services.aim_assist")
local ExtensionSDK = require("framework.sdk.extension_sdk")
local PublicApi = require("framework.bootstrap.public_api")
local NativeGateway = require("framework.integration.native_gateway")

local MOD, NAME = "[TadpoleWeaponFramework]", "TadpoleWeaponFramework"
local PREFIX = "SN2ModSettingsRemade/" .. NAME .. "/"

local SettingsLoader = require("framework.bootstrap.settings_loader")
local settingsState = SettingsLoader.load({ config = config, modName = NAME, prefix = PREFIX })
local VERSION = settingsState.version
local GAME_LANGUAGE = settingsState.gameLanguage
local SET = settingsState.settings
local refreshSettings = settingsState.refresh

local function log(level, message)
    if (SET.LogLevel or 0) >= level then print(string.format("%s %s\n", MOD, message)) end
end

local function loadList(moduleName, label)
    local ok, value = pcall(require, moduleName)
    if not ok or type(value) ~= "table" then
        log(1, label .. " failed to load: " .. tostring(value))
        return {}
    end
    return value
end

-- Services are assembled here; framework logic, content and UI live separately.
local registry = Registry.new()
local projectileModules = ProjectileModules.new(registry)
local audioCues = loadList("content.audio_cues", "audio cue map")
local audioParameterRamp = ParameterRamp.new({
    now = function() return os.clock() end, log = log,
    schedule = function(delayMs, callback)
        local scheduled, err = pcall(function()
            ExecuteInGameThreadWithDelay(delayMs, function()
                local ok, problem = xpcall(callback, debug.traceback)
                if not ok then log(1, "audio parameter ramp callback failed: " .. tostring(problem)) end
            end)
        end)
        if not scheduled then log(1, "unable to schedule audio parameter ramp: " .. tostring(err)); return false end
        return true
    end,
})
local audioPlayer = AudioPlayer.new(audioCues, { parameterRamp = audioParameterRamp })
local damageService = DamageService.new({ log = log })
if type(ExecuteInGameThreadWithDelay) == "function" then
    ExecuteInGameThreadWithDelay(3500, function() pcall(function() audioPlayer:preload() end) end)
end
local hudProviderOk, hudProviders = pcall(require, "ui.hud.registry")
if not hudProviderOk or type(hudProviders) ~= "table" then hudProviders = {} end
local hudService = HudService.new(hudProviders)
local hudEnvironment = { config = config, settings = SET, modName = NAME }

local slotDeclarations = loadList("content.weapon_slots", "physical weapon slots")
local chassisInventory = ChassisSlotInventory.new(loadList("content.chassis_slot_inventories", "chassis slot inventories"))
local CHASSIS_INVENTORY_PATH = "./ue4ss/Mods/SN2ModSettingsRemade/saved/TadpoleWeaponFramework_slot_inventory.lua"
local function loadChassisInventoryState()
    local f = io.open(CHASSIS_INVENTORY_PATH, "r") or io.open(CHASSIS_INVENTORY_PATH:gsub("^%./", ""), "r")
    if not f then return false end
    local text = f:read("a"); f:close()
    local fn = load(text, "@" .. CHASSIS_INVENTORY_PATH, "t", {}); if not fn then return false end
    local ok, value = pcall(fn); if not ok or type(value) ~= "table" or value.schema ~= 1 or type(value.occupied) ~= "table" then return false end
    local repaired = false
    for hostId, states in pairs(value.occupied) do
        if type(states) == "table" then
            -- The v0.49 experimental editor could save every Ray cell as empty.
            -- Those cells describe physical chassis bays and must not remove the
            -- whole panel/catalog on the next launch. Ignore an all-empty record
            -- and restore that host's template occupancy.
            local hasOccupied = false
            for id, occupied in pairs(states) do
                if occupied == true and type(id) == "string" and chassisInventory:_index(hostId, id) ~= nil then
                    hasOccupied = true; break
                end
            end
            if hasOccupied then
            for id, occupied in pairs(states) do
                if type(id) == "string" and type(occupied) == "boolean" then pcall(chassisInventory.setOccupied, chassisInventory, hostId, id, occupied) end
            end
            else
                repaired = true
            end
        end
    end
    return repaired
end
local function saveChassisInventoryState()
    local tmp = CHASSIS_INVENTORY_PATH .. ".tmp"
    local f = io.open(tmp, "w"); if not f then return false end
    f:write("-- TadpoleWeaponFramework chassis slot inventory (schema 1).\nreturn {\n    schema = 1,\n    occupied = {\n")
    local hosts = {}
    for hostId in pairs(chassisInventory.templates) do hosts[#hosts + 1] = hostId end
    table.sort(hosts)
    for _, hostId in ipairs(hosts) do
        f:write(string.format("        [%q] = {", hostId))
        for _, cell in ipairs(chassisInventory.templates[hostId]) do
            f:write(string.format(" [%q] = %s,", cell.id, chassisInventory:_index(hostId, cell.id) ~= nil and "true" or "false"))
        end
        f:write(" },\n")
    end
    f:write("    },\n}\n"); f:close(); os.remove(CHASSIS_INVENTORY_PATH)
    return os.rename(tmp, CHASSIS_INVENTORY_PATH) == true
end
local loadedInventory, inventoryRepaired = pcall(loadChassisInventoryState)
if loadedInventory and inventoryRepaired == true then
    pcall(saveChassisInventoryState)
    log(1, "repaired legacy empty chassis slot inventory record")
end
local installationDeclarations = loadList("content.installations", "runtime weapon installations")
local channels = loadList("content.input_channels", "input channels")
local chargeEffects = loadList("content.charge_effects", "charge effects")
local weaponHost = WeaponHost.new(loadList("content.weapon_hosts", "weapon host assignments"))
local weaponInventoryProbe = WeaponInventoryProbe.new(log, {
    moduleItemRecognizer = function(itemTypePath)
        return projectileModules:isMappedItemType(itemTypePath)
    end,
})
if type(RegisterLoadMapPreHook) == "function" then
    pcall(function()
        RegisterLoadMapPreHook(function()
            local ok, problem = pcall(weaponInventoryProbe.onWorldUnloading, weaponInventoryProbe)
            if not ok then log(1, "world unload inventory cleanup failed: " .. tostring(problem)) end
        end)
    end)
end
local activeHost = nil
local router = InputRouter.new(channels)
local slotCatalog = SlotCatalog.new(slotDeclarations)
local installations = type(installationDeclarations.byHost) == "table" and installationDeclarations.byHost or {}
local activeSlotCatalog = chassisInventory:catalogFor(slotCatalog, "tadpole")
local defaultSlotActivation = SlotActivation.new(slotCatalog)
local activeSlotActivation = defaultSlotActivation
local activationStores = {}
local LEGACY_SLOT_PATH = "./ue4ss/Mods/SN2ModSettingsRemade/saved/TadpoleWeaponFramework_slots.lua"
local function activationForVehicle(vehicleKey)
    local key = tostring(vehicleKey or "runtime_unavailable")
    local store = activationStores[key]
    if store then return store end
    local path = "./ue4ss/Mods/SN2ModSettingsRemade/saved/TadpoleWeaponFramework_slots_" .. key .. ".lua"
    local target = io.open(path, "r") or io.open(path:gsub("^%./", ""), "r")
    if target then target:close() else
        local legacy = io.open(LEGACY_SLOT_PATH, "r") or io.open(LEGACY_SLOT_PATH:gsub("^%./", ""), "r")
        if legacy then
            local text = legacy:read("*a"); legacy:close()
            local out = io.open(path, "w")
            if out then out:write(text); out:close() end
        end
    end
    store = SlotActivation.new(slotCatalog, path)
    activationStores[key] = store
    if store.onChanged == nil then store.onChanged = defaultSlotActivation.onChanged end
    if store.onPresetChanged == nil then store.onPresetChanged = defaultSlotActivation.onPresetChanged end
    return store
end
local function currentModuleSlots()
    if not activeHost or not weaponInventoryProbe:isSlotBankBound() then return {} end
    local out = {}
    for slotKey, item in pairs(weaponInventoryProbe:slotItemSnapshot()) do
        local presentation = weaponInventoryProbe:itemPresentation(item.type)
        out[slotKey] = {
            type = item.type, count = item.count, occupied = true,
            itemType = presentation and presentation.object or nil,
            label = presentation and presentation.label or item.type,
        }
    end
    return out
end
local slotPanel = SlotPanel.new({
    catalog = activeSlotCatalog, store = activeSlotActivation,
    modifier = SET.SlotPanelModifier, keyLabel = SET.SlotPanelKey or "U", keyVk = nil,
    getModuleSlots = currentModuleSlots, language = GAME_LANGUAGE,
})
router:setInstanceFilter(function(instance) return activeSlotActivation:isRoleActive(instance.slotKey, SlotActivation.PRIMARY) end,
    SlotActivation.PRIMARY)
router:setInstanceFilter(function(instance) return activeSlotActivation:isRoleActive(instance.slotKey, SlotActivation.SECONDARY) end,
    SlotActivation.SECONDARY)

local providerSignals, providerReadySerial = {}, 0
local requestPump = function() end
local function notifyChargeReady(request)
    local projectileId, instanceId
    if type(request) == "table" then
        projectileId = request.projectileId ~= nil and tostring(request.projectileId) or nil
        instanceId = request.instanceId ~= nil and tostring(request.instanceId) or nil
    else
        projectileId = tostring(request or "")
        if projectileId == "" then projectileId = nil end
    end
    if not projectileId and not instanceId then return false end
    providerReadySerial = providerReadySerial + 1
    if projectileId then providerSignals["type:" .. projectileId] = providerReadySerial end
    if instanceId then providerSignals["instance:" .. instanceId] = providerReadySerial end
    requestPump(0, false)
    return true
end
local effectCues = {}
local sdk = ExtensionSDK.new({
    registry = registry, chargeEffects = chargeEffects, audioCues = audioCues,
    effectCues = effectCues, installations = installations, slotCatalog = slotCatalog,
    projectileModules = projectileModules,
    hudService = hudService, log = log,
    -- External providers enter this Lua state through UE4SS's event-loop
    -- thread. Let their registration script return before the GameThread pump
    -- touches the shared Lua state; otherwise FindAllOf/AActor wrapping can
    -- race with the still-running host entry and corrupt the VM stack.
    onChanged = function() requestPump(100, true) end,
})
local sessions = Sessions.new({ registry = registry, router = router })
local nativeGateway = NativeGateway.new({
    log = log,
    getPlayerController = function()
        local session = sessions.current
        if session and Support.isValid(session.playerController) then return session.playerController end
        local ok, pc = pcall(function() return UEHelpers.GetPlayerController() end)
        return ok and pc or nil
    end,
})
local aimAssist = AimAssist.new({ settings = SET, log = log })
local weaponRuntime = WeaponRuntime.new({
    settings = SET, hudService = hudService, audioPlayer = audioPlayer,
    providerSignals = providerSignals, log = log, getHost = function() return activeHost end,
    notifyReady = notifyChargeReady, aimAssist = aimAssist,
})
local autoFireRuntime = AutoFireRuntime.new({
    weaponRuntime = weaponRuntime, now = function() return os.clock() end, log = log,
    schedule = function(delayMs, callback)
        local scheduled, err = pcall(function()
            ExecuteInGameThreadWithDelay(delayMs, function()
                local ok, problem = xpcall(callback, debug.traceback)
                if not ok then log(1, "auto fire callback failed: " .. tostring(problem)) end
            end)
        end)
        if not scheduled then log(1, "unable to schedule auto fire shot: " .. tostring(err)); return false end
        return true
    end,
})
weaponRuntime.autoFireRuntime = autoFireRuntime
local continuousRuntime = ContinuousRuntime.new({ weaponRuntime = weaponRuntime, log = log })
weaponRuntime.continuousRuntime = continuousRuntime
local thermalRuntime = ThermalRuntime.new({
    schedule = function(delayMs, callback)
        local scheduled, err = pcall(function()
            ExecuteInGameThreadWithDelay(delayMs, function()
                local ok, problem = xpcall(callback, debug.traceback)
                if not ok then log(1, "thermal callback failed: " .. tostring(problem)) end
            end)
        end)
        if not scheduled then log(1, "unable to schedule thermal cooling wake: " .. tostring(err)); return false end
        return true
    end,
})
weaponRuntime.thermalRuntime = thermalRuntime
thermalRuntime.onEvent = function(inst, event, now, heat, capacity, rate, locked)
    if event == "thermal_overheated" and continuousRuntime:isActive(inst) then
        continuousRuntime:overheat(inst, now)
    end
    local session = sessions.current
    weaponRuntime:emitInstanceEvent(inst, event, session and session.tadpole or nil, session and session.playerController or nil,
        now, { kind = "thermal", heat = heat, capacity = capacity, normalized = capacity > 0 and heat / capacity or 0,
               ratePerSecond = rate, locked = locked == true })
end
thermalRuntime.notifyChanged = function(inst, state, now)
    weaponRuntime:syncThermalHud(inst, now)
    requestPump(0, false)
end
thermalRuntime.onReady = function(inst, now)
    autoFireRuntime:resume(inst, now)
    continuousRuntime:resume(inst, now)
end
local inputRuntime = InputRuntime.new({
    channels = channels, settings = SET, router = router, weaponRuntime = weaponRuntime,
    log = log, slotPanel = slotPanel, refreshSettings = refreshSettings,
    onPrimaryPresetCycle = function() activeSlotActivation:cyclePrimaryPreset() end,
    onPrimaryPresetSelect = function(preset) activeSlotActivation:setPrimaryPreset(preset) end,
    onAimAssistToggle = function() aimAssist:toggle(os.clock()); requestPump(0, false) end,
})
weaponRuntime.inputRuntime = inputRuntime
local hudRuntime = HudRuntime.new({
    hudService = hudService, settings = SET, hudEnvironment = hudEnvironment, config = config, log = log,
    thermalRuntime = thermalRuntime, aimAssist = aimAssist,
})

PublicApi.install({
    version = VERSION, registry = registry, sdk = sdk, damageService = damageService,
    effectCues = effectCues, projectileModules = projectileModules, nativeGateway = nativeGateway,
    sessions = sessions, chassisInventory = chassisInventory, slotCatalog = slotCatalog,
    installations = installations, channels = channels, weaponHost = weaponHost,
    aimAssist = aimAssist, SlotActivation = SlotActivation, notifyChargeReady = notifyChargeReady,
    getActiveHost = function() return activeHost end,
    getActiveSlotCatalog = function() return activeSlotCatalog end,
    getActiveSlotActivation = function() return activeSlotActivation end,
})

local function loadProjectileBindings()
    local bindings = loadList("content.projectiles.index", "projectile manifest index")
    local count = 0
    for _, binding in ipairs(bindings) do
        local ok, result = pcall(function() return registry:register(binding) end)
        if ok then
            local moduleOk, moduleResult = pcall(function() return projectileModules:registerPlaceholder(result.id, 1) end)
            if moduleOk then
                count = count + 1
                log(1, "registered built-in projectile provider: " .. result.id .. " (placeholder module x1)")
            else log(1, "invalid placeholder module binding: " .. tostring(moduleResult)) end
        else log(1, "ignored invalid projectile binding") end
    end
    return count
end
local bridgeCount = loadProjectileBindings()
local function loadModuleItemMappings()
    local mappings = loadList("content.module_items", "built-in module item mappings")
    local count = 0
    for _, mapping in ipairs(mappings) do
        if type(mapping) == "table" then
            local ok, result = pcall(function() return sdk:registerModuleItem(mapping.provider, mapping.itemType) end)
            if ok and result then
                count = count + 1
                log(1, "registered built-in module item mapping: " .. tostring(mapping.itemType) .. " -> " .. tostring(mapping.provider))
            else log(1, "ignored invalid built-in module item mapping: " .. tostring(mapping.provider))
            end
        end
    end
    return count
end
local moduleMappingCount = loadModuleItemMappings()
local sdkReady, sdkErrors = sdk:markReady()
if not sdkReady then log(1, "extension SDK validation failed: " .. tostring(sdkErrors and #sdkErrors)) end

defaultSlotActivation.onChanged = function(key, role, active)
    local session = sessions.current
    if active or session == nil then return end
    for _, inst in ipairs(session.instances or {}) do
        if inst.slotKey == key then
            local channel = inst.channelId and router:getChannel(inst.channelId) or nil
            local ownerRole = channel and channel.activationRole or SlotActivation.PRIMARY
            if ownerRole == role then
                weaponRuntime:cancelInstanceHold(inst, "slot_disabled", session.tadpole, session.playerController, os.clock())
                hudService:release(inst.id)
            end
        end
    end
end

defaultSlotActivation.onPresetChanged = function(oldPreset, newPreset)
    local session = sessions.current
    if session then
        local now = os.clock()
        for _, inst in ipairs(session.instances or {}) do
            local channel = inst.channelId and router:getChannel(inst.channelId) or nil
            if channel and channel.activationRole == "primary" then
                weaponRuntime:cancelInstanceHold(inst, "primary_preset_changed", session.tadpole, session.playerController, now)
                hudService:release(inst.id)
            end
        end
    end
    local inputRuntime = weaponRuntime and weaponRuntime.inputRuntime or nil
    local rt = inputRuntime and inputRuntime:runtime("right_primary") or nil
    if rt then rt.down = false end
    log(1, string.format("primary preset %d -> %d", oldPreset, newPreset))
    requestPump(0, false)
end

local pumpForceLoadout = false
local loadoutRuntime = LoadoutRuntime.new({
    projectileModules = projectileModules, registry = registry, chargeEffects = chargeEffects,
    installations = installations, sessions = sessions, weaponRuntime = weaponRuntime,
    aimAssist = aimAssist, weaponInventoryProbe = weaponInventoryProbe, slotPanel = slotPanel,
    getSlotCatalog = function() return activeSlotCatalog end, log = log,
})
local consoleCommands = ConsoleCommands.new({
    registry = registry, router = router, sessions = sessions, weaponRuntime = weaponRuntime,
    thermalRuntime = thermalRuntime, damageService = damageService, loadoutRuntime = loadoutRuntime,
    getHost = function() return activeHost end, getVersion = function() return VERSION end,
    requestPump = function(delayMs, forceLoadout) return requestPump(delayMs, forceLoadout) end, log = log,
})
consoleCommands:register()

log(1, string.format("loaded v%s (event input, framework only, %d bridge(s))", VERSION, bridgeCount))

local hudWakeGeneration, hudWakeDue = 0, nil
local pumpOnce
local function scheduleHudWake(delayMs)
    local due = os.clock() + delayMs / 1000
    if hudWakeDue and hudWakeDue <= due + 0.0005 then return end
    hudWakeGeneration = hudWakeGeneration + 1
    local generation = hudWakeGeneration
    hudWakeDue = due
    local scheduled, err = pcall(function()
        ExecuteInGameThreadWithDelay(delayMs, function()
            if generation ~= hudWakeGeneration then return end
            hudWakeDue = nil
            local ok, problem = xpcall(pumpOnce, debug.traceback)
            if not ok then log(1, "game-thread HUD event failed: " .. tostring(problem)) end
        end)
    end)
    if not scheduled then hudWakeDue = nil; log(1, "unable to schedule HUD event: " .. tostring(err)) end
end
local function invalidateHudWake() hudWakeGeneration, hudWakeDue = hudWakeGeneration + 1, nil end

pumpOnce = function()
    pcall(refreshSettings)
    local tadpole, pc = sessions:findLocalTadpole()
    if not tadpole then
        weaponInventoryProbe:cancelPendingNativeInventoryOpen("no active pilot")
        activeHost = nil
        weaponInventoryProbe:onPilotEnded()
        aimAssist:clearSession(pc)
        if slotPanel.opened then slotPanel:close(slotPanel.playerController or pc) end
        if sessions.current then
            weaponRuntime:cancelAllHolds(sessions.current, "piloting_ended", sessions.current.tadpole, pc, os.clock())
            weaponRuntime:detachAll(sessions.current, "piloting_ended")
        end
        hudService:releaseAll(); sessions:clearCurrent(); inputRuntime:discardNativeEvents()
        pcall(hudRuntime.update, hudRuntime, pc, nil, os.clock())
        consoleCommands:markHandled(); pumpForceLoadout = false
        invalidateHudWake(); return
    end

    local address, now = tostring(tadpole:GetAddress()), os.clock()
    local vehicleKey = weaponInventoryProbe:vehicleStorageKey(tadpole)
    local vehicleActivation = activationForVehicle(vehicleKey)
    if activeSlotActivation ~= vehicleActivation then
        if slotPanel.opened then slotPanel:close(slotPanel.playerController) end
        activeSlotActivation = vehicleActivation
        slotPanel.store = activeSlotActivation
        log(1, "vehicle UI binding: " .. vehicleKey)
    end
    local host = weaponHost:resolve(tadpole)
    activeSlotCatalog = chassisInventory:catalogFor(slotCatalog, host.id); slotPanel.catalog = activeSlotCatalog
    if host.active and #activeSlotCatalog.mounts == 0 then host.active, host.reason = false, "no_weapon_slots_for_host" end
    activeHost = host
    if not host.active then
        weaponInventoryProbe:cancelPendingNativeInventoryOpen(host.reason or "weapon host inactive")
        aimAssist:clearSession(pc)
        if slotPanel.opened then slotPanel:close(slotPanel.playerController or pc) end
        local session = sessions.current
        if session then
            weaponRuntime:cancelAllHolds(session, host.reason or "weapon_host_inactive", session.tadpole or tadpole, session.playerController or pc, now)
            weaponRuntime:detachAll(session, host.reason or "weapon_host_inactive")
            if session.address == address then session.hostId = host.id end
        end
        hudService:releaseAll(); inputRuntime:discardNativeEvents(); pcall(hudRuntime.update, hudRuntime, pc, nil, now)
        consoleCommands:markHandled(); pumpForceLoadout = true
        invalidateHudWake(); return
    end

    if sessions.current == nil or sessions.current.address ~= address or not Support.isValid(sessions.current.tadpole) then
        if slotPanel.opened then slotPanel:close(slotPanel.playerController) end
        sessions:getOrCreate(address, tadpole, pc)
        pumpForceLoadout = true; log(1, "pilot session started: " .. Support.getFullName(tadpole))
    end
    local session = sessions.current
    if session.hostId ~= nil and session.hostId ~= host.id then
        weaponRuntime:cancelAllHolds(session, "weapon_host_changed", tadpole, pc, now)
        hudService:releaseAll(); hudRuntime:update(pc, nil, now); pumpForceLoadout = true
    end
    session.hostId = host.id
    weaponInventoryProbe:ensureNativeHost(session, host, pc)
    loadoutRuntime:rebuild(session, now, pumpForceLoadout); pumpForceLoadout = false
    local consumeOk, nativeOpenResult = pcall(function() return weaponInventoryProbe:consumePendingNativeInventoryOpen() end)
    if not consumeOk then
        log(1, "native inventory open error: " .. tostring(nativeOpenResult))
        nativeOpenResult = false
    end
    if nativeOpenResult == false and slotPanel.opened and slotPanel.suspended then
        -- The click hid the management view before the native PDA accepted the
        -- request. Restore it immediately if the native window did not open;
        -- otherwise no native-close event can ever resume the panel or input.
        local restored = false
        local restoreOk = pcall(function() restored = slotPanel:endNativeInventorySession(pc, session, tadpole) == true end)
        if not restoreOk or not restored then pcall(function() slotPanel:close(pc) end) end
        log(1, "native inventory open failed; management panel restored")
    end
    inputRuntime:reconcileBindings(session, tadpole, pc, now)

    local incoming = inputRuntime.nativePending; inputRuntime.nativePending = {}
    local nativeWasOpen = weaponInventoryProbe:isNativeInventoryOpen()
    local cursorVisible = false; pcall(function() cursorVisible = pc.bShowMouseCursor == true end)
    weaponInventoryProbe:refreshNativeInventoryUiState(cursorVisible,
        slotPanel.opened and slotPanel.suspended == true)
    if nativeWasOpen then
        -- The native PDA consumed this input (including the Esc that closed it).
        -- A suspended Ctrl+U panel has just been resumed by the close callback;
        -- never feed the same Esc edge into it.
        if slotPanel.opened then
            weaponRuntime:cancelAllHolds(session, "slot_panel_open", tadpole, pc, now)
            consoleCommands:markHandled(); inputRuntime:discardNativeEvents()
            hudRuntime:update(pc, nil, now); invalidateHudWake(); return
        end
    end
    local remaining = slotPanel:handleEvents(incoming, pc, session, tadpole)
    if slotPanel.opened then
        weaponRuntime:cancelAllHolds(session, "slot_panel_open", tadpole, pc, now)
        consoleCommands:markHandled(); inputRuntime:discardNativeEvents()
        hudRuntime:update(pc, nil, now); invalidateHudWake(); return
    end

    local acceptingInput = SET.Enabled and not cursorVisible
    if not acceptingInput then
        local reason = SET.Enabled and "cursor_visible" or "disabled"
        weaponRuntime:cancelAllHolds(session, reason, tadpole, pc, now)
        inputRuntime:discardNativeEvents(); consoleCommands:markHandled()
    else
        inputRuntime:processNativeEvents(session, tadpole, pc, now, remaining)
        local request = consoleCommands:takePending()
        if request then
            weaponRuntime:cancelInstances(session, router:scope(request.channelId, session.instances), "console_fire", tadpole, pc, now)
            for _, inst in ipairs(router:resolve(request.channelId, session.instances)) do
                weaponRuntime:fireInstance(inst, tadpole, pc, now, "console", { kind = "console", heldSeconds = 0, normalized = 0 })
            end
        end
        weaponRuntime:retryProviderWaits(session, tadpole, pc, now)
        for _, inst in ipairs(session.instances) do
            if inst.trigger:isHolding() and not inst.holdReadyLogged then
                local info = inst.trigger:status(now)
                if info and info.ready then inst.holdReadyLogged = true; log(2, "hold ready: " .. inst.id) end
            end
        end
    end

    hudRuntime:update(pc, session, now)
    if acceptingInput then
        local delay = hudRuntime:nextWakeDelay(session, now)
        if delay then scheduleHudWake(delay) else invalidateHudWake() end
    else invalidateHudWake() end
end

requestPump = function(delayMs, forceLoadout)
    if forceLoadout then pumpForceLoadout = true end
    local scheduled, err = pcall(function()
        ExecuteInGameThreadWithDelay(math.max(0, tonumber(delayMs) or 0), function()
            local ok, problem = xpcall(pumpOnce, debug.traceback)
            if not ok then log(1, "game-thread event failed: " .. tostring(problem)) end
        end)
    end)
    if not scheduled then log(1, "unable to schedule game-thread event: " .. tostring(err)) end
    return scheduled == true
end
weaponInventoryProbe.onNativeInventoryOpenRequest = function() requestPump(0, false) end
slotPanel.onModuleSlotRequested = function(slotKey, _pc, _session)
    if not activeHost or activeHost.id ~= weaponInventoryProbe.slotBankHostId or not weaponInventoryProbe:isSlotBankBound() then
        log(1, "native module inventory unavailable for host " .. tostring(activeHost and activeHost.id))
        return false
    end
    if not weaponInventoryProbe:selectNativeSlot(slotKey) then
        log(1, "unknown module slot requested: " .. tostring(slotKey))
        return false
    end
    weaponInventoryProbe.pendingNativeInventoryOpen = true
    if not requestPump(0, false) then
        weaponInventoryProbe.pendingNativeInventoryOpen = false
        return false
    end
    return true
end
weaponInventoryProbe.onInventoryChanged = function()
    -- Do not turn this into a delayed pump: while the native dual inventory is
    -- open the delayed callback does not run, although the snapshot is current.
    if not loadoutRuntime:refreshNativeInventory() then requestPump(0, true) end
end
weaponInventoryProbe.onNativeInventoryClosed = function()
    slotPanel:noteNativeInventoryClosed(os.clock())
    local session = sessions.current
    local pc = session and session.playerController or nil
    if pc == nil then pcall(function() pc = UEHelpers.GetPlayerController() end) end
    if slotPanel.opened and slotPanel.suspended then
        local ok, problem = pcall(function() slotPanel:endNativeInventorySession(pc, session, session and session.tadpole or nil) end)
        if not ok then log(1, "slot panel native-session end failed: " .. tostring(problem)) else log(1, "native inventory closed; management panel restored immediately") end
    end
    requestPump(0, false)
end
slotPanel.isNativeInventoryOpen = function() return weaponInventoryProbe:isNativeInventoryOpen() end
local modalEscapeBlockApplied = nil
local function setModalEscapeBlock(active, pc)
    active = active == true
    if modalEscapeBlockApplied == active then return true end
    pc = pc or (sessions.current and sessions.current.playerController) or nil
    if not Support.isValid(pc) then return false end
    local kismet = weaponInventoryProbe:kismetObject()
    if not kismet then return false end
    local command = "__TWF_Internal_SetModalEscapeBlock " .. (active and "1" or "0")
    local ok = pcall(function() kismet:ExecuteConsoleCommand(pc, command, pc) end)
    if ok then modalEscapeBlockApplied = active end
    return ok
end
slotPanel.onEscapeCaptureChanged = setModalEscapeBlock
inputRuntime.requestPump = requestPump
chassisInventory.onChanged = function() saveChassisInventoryState(); requestPump(0, true) end
inputRuntime:refreshBindings()
inputRuntime:installNativeCallback()
