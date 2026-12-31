-- Builds unique weapon instances from physical mounts and installed counts.

local WeaponInstance = require("framework.kernel.weapon_instance")

local Loadout = {}

function Loadout.build(mounts, registry, installedCounts, chargeEffects, installations, hostId)
    local instances, remaining = {}, {}
    for typeId, count in pairs(installedCounts or {}) do remaining[typeId] = tonumber(count) or 0 end

    local byMount = {}
    for _, binding in ipairs(installations or {}) do
        if type(binding) == "table" and binding.enabled ~= false then
            local list = byMount[binding.mount]
            if list == nil then list = {}; byMount[binding.mount] = list end
            list[#list + 1] = binding
        end
    end

    for _, mount in ipairs(mounts or {}) do
        if mount.enabled then
            local hardpoints = {}
            for index, hardpoint in ipairs(mount.hardpoints or {}) do
                hardpoints[hardpoint.id] = { hardpoint = hardpoint, index = index }
            end
            for _, binding in ipairs(byMount[mount.id] or {}) do
                local typeId = binding.weapon
                local definition = typeId and registry:get(typeId) or nil
                local slot = hardpoints[binding.hardpoint]
                local hardpoint = slot and slot.hardpoint or nil
                local available = typeId and (remaining[typeId] or 0) or 0
                local effectId = binding.chargeEffect
                local declared = definition and definition.chargeEffects or nil
                local allowed = effectId == nil
                if effectId ~= nil and type(declared) == "table" then
                    for _, candidate in ipairs(declared) do if candidate == effectId then allowed = true end end
                end
                local effect = effectId and chargeEffects and chargeEffects[effectId] or nil
                if effectId ~= nil and effect == nil then allowed = false end
                if definition and hardpoint and allowed and available > 0 then
                    instances[#instances + 1] = WeaponInstance.new(definition, mount, hardpoint, hardpoint.trackIndex or slot.index, effect, hostId)
                    remaining[typeId] = available - 1
                end
            end
        end
    end
    return instances
end

-- Build directly bound modules for hosts whose native storage has one
-- independent inventory per physical slot. Installation entries still supply
-- the framework charge-effect choice for a Provider, but no longer decide
-- which physical slot receives the module.
function Loadout.buildSlotBindings(mounts, registry, boundSlots, chargeEffects, installations, hostId)
    local instances = {}
    local effectByProvider = {}
    for _, binding in ipairs(installations or {}) do
        if type(binding) == "table" and binding.enabled ~= false and binding.weapon
            and effectByProvider[binding.weapon] == nil then
            effectByProvider[binding.weapon] = binding.chargeEffect or false
        end
    end
    for _, mount in ipairs(mounts or {}) do
        if mount.enabled then
            for _, hardpoint in ipairs(mount.hardpoints or {}) do
                local slotKey = tostring(hostId) .. ":" .. tostring(mount.id) .. ":" .. tostring(hardpoint.id)
                local binding = boundSlots and boundSlots[slotKey] or nil
                local typeId = binding and binding.providerId or nil
                local definition = typeId and registry:get(typeId) or nil
                if definition and (tonumber(binding.count) or 0) > 0 then
                    local selected = effectByProvider[typeId]
                    local effectId = selected ~= false and selected or nil
                    local allowed = effectId == nil
                    local declared = definition.chargeEffects
                    if effectId ~= nil and type(declared) == "table" then
                        for _, candidate in ipairs(declared) do if candidate == effectId then allowed = true end end
                    end
                    local effect = effectId and chargeEffects and chargeEffects[effectId] or nil
                    if effectId ~= nil and effect == nil then allowed = false end
                    if allowed then
                        instances[#instances + 1] = WeaponInstance.new(definition, mount, hardpoint,
                            hardpoint.trackIndex or #instances + 1, effect, hostId)
                    end
                end
            end
        end
    end
    return instances
end

return Loadout
