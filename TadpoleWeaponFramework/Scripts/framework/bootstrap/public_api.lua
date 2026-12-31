-- Public _G facade consumed by sidecars injected into the framework Lua state.
-- Keeping the contract table in its own module makes the registered surface
-- reviewable without reading the game-thread event pump in main.lua.
local ProjectilePlanner = require("framework.sdk.projectile_planner")
local NativeGateway = require("framework.integration.native_gateway")

local PublicApi = {}

function PublicApi.install(options)
    local registry = options.registry
    local sdk = options.sdk
    local damageService = options.damageService
    local effectCues = options.effectCues
    local projectileModules = options.projectileModules
    local nativeGateway = options.nativeGateway
    local sessions = options.sessions
    local chassisInventory = options.chassisInventory
    local slotCatalog = options.slotCatalog
    local installations = options.installations
    local channels = options.channels
    local weaponHost = options.weaponHost
    local aimAssist = options.aimAssist
    local SlotActivation = options.SlotActivation
    local getActiveHost = options.getActiveHost
    local getActiveSlotCatalog = options.getActiveSlotCatalog
    local getActiveSlotActivation = options.getActiveSlotActivation

    local api = {
        version = options.version, apiVersion = 2, providerContractVersion = 2,
        projectilePlanVersion = ProjectilePlanner.VERSION,
        planProjectile = function(request) return ProjectilePlanner.plan(request) end,
        nativeGatewayAbiVersion = NativeGateway.ABI_VERSION,
        getNativeGatewayState = function()
            local sinks = {}
            for token, backendId in pairs(nativeGateway.tokenToBackend) do
                sinks[#sinks + 1] = { backendToken = token, backendId = backendId }
            end
            return { abiVersion = NativeGateway.ABI_VERSION, nextRequestId = nativeGateway.requestId, sinks = sinks }
        end,
        nativeGatewayInvoke = function(backendId, op, payloadHex) return nativeGateway:invoke(backendId, op, payloadHex) end,
        nativeGatewayBindSink = function(backendId, modName) return nativeGateway:bindSink(backendId, modName or "TadpoleWeaponFramework") end,
        nativeGatewayAddEventListener = function(token, callback) return nativeGateway:addEventListener(token, callback) end,
        registerProjectile = function(manifest) return sdk:registerProjectile(manifest) end,
        registerChargeEffect = function(effect) return sdk:registerChargeEffect(effect) end,
        registerAudioCues = function(cues) return sdk:registerAudioCues(cues) end,
        registerEffectCues = function(cues) return sdk:registerEffectCues(cues) end,
        registerModuleItem = function(providerId, itemTypePath) return sdk:registerModuleItem(providerId, itemTypePath) end,
        registerInstallation = function(hostId, binding) return sdk:registerInstallation(hostId, binding) end,
        registerHudProvider = function(provider) return sdk:registerHudProvider(provider) end,
        whenReady = function(callback) return sdk:whenReady(callback) end,
        getExtensionState = function()
            local state = sdk:describe()
            state.damage = damageService:describe()
            return state
        end,
        publishDirectDamage = function(request) return damageService:publishDirectDamage(request) end,
        getDamageServiceState = function() return damageService:describe() end,
        getEffectCues = function() return effectCues end,
        getProjectileModules = function() return projectileModules:list() end,
        getModuleItemMappings = function() return projectileModules:listMappings() end,
        -- Compatibility name: v2 manifests only.
        registerProjectileType = function(manifest) return sdk:registerProjectile(manifest) end,
        getProjectileType = function(id) return registry:get(id) end,
        listProjectileTypes = function() return registry:list() end,
        getMounts = function()
            local activeHost = getActiveHost()
            return activeHost and getActiveSlotCatalog().mounts or {}
        end,
        getInputChannels = function() return channels end,
        getWeaponHosts = function() return weaponHost:list() end,
        getActiveWeaponHost = function() return getActiveHost() end,
        getActiveWeaponVehicle = function()
            local session = sessions.current
            return session and session.tadpole or nil
        end,
        getWeaponSlotCatalog = function(hostId)
            local activeHost = getActiveHost()
            return chassisInventory:catalogFor(slotCatalog, hostId or (activeHost and activeHost.id) or "")
        end,
        getWeaponSlots = function(hostId)
            local activeHost = getActiveHost()
            return chassisInventory:catalogFor(slotCatalog, hostId or (activeHost and activeHost.id) or "").rows
        end,
        getChassisSlotInventory = function(hostId)
            local activeHost = getActiveHost()
            return chassisInventory:snapshot(hostId or (activeHost and activeHost.id) or "")
        end,
        setChassisSlotOccupied = function(hostId, cellId, occupied)
            return chassisInventory:setOccupied(hostId, cellId, occupied == true)
        end,
        getWeaponInstallations = function(hostId)
            local activeHost = getActiveHost()
            return installations[hostId or (activeHost and activeHost.id) or ""] or {}
        end,
        isSlotActive = function(key, role)
            return getActiveSlotActivation():isRoleActive(key, role or SlotActivation.PRIMARY)
        end,
        setSlotActive = function(key, active, role)
            return getActiveSlotActivation():setRoleActive(key, role or SlotActivation.PRIMARY, active)
        end,
        getPrimaryPreset = function() return getActiveSlotActivation():getPrimaryPreset() end,
        setPrimaryPreset = function(preset) return getActiveSlotActivation():setPrimaryPreset(preset) end,
        isSlotPresetActive = function(key, preset) return getActiveSlotActivation():isPresetActive(key, preset) end,
        setSlotPresetActive = function(key, preset, active) return getActiveSlotActivation():setPresetActive(key, preset, active) end,
        isSlotSecondaryActive = function(key) return getActiveSlotActivation():isSecondaryActive(key) end,
        setSlotSecondaryActive = function(key, active) return getActiveSlotActivation():setSecondaryActive(key, active) end,
        notifyChargeReady = options.notifyChargeReady,
        isAimAssistEnabled = function() return aimAssist:isEnabled() end,
        setAimAssistEnabled = function(value) return aimAssist:setEnabled(value == true, os.clock()) end,
        toggleAimAssist = function() return aimAssist:toggle(os.clock()) end,
    }
    _G.TadpoleWeaponFrameworkAPI = api
    return api
end

return PublicApi
