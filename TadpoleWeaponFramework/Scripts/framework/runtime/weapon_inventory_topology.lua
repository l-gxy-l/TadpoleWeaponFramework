-- Cooked native inventory host catalog and stable physical slot identities.
-- This module is pure data/string logic; host actors and ledgers stay in the probe.
local Topology = {}

Topology.HOST_PROFILES = {
    scout_ray = { id="scout_ray", blueprint="BP_TWFWeaponInventoryHost_Ray",
        actorClass="BP_TWFWeaponInventoryHost_Ray_C", maxItems=4, columns=4 },
    haul = { id="haul", blueprint="BP_TWFWeaponInventoryHost_Haul",
        actorClass="BP_TWFWeaponInventoryHost_Haul_C", maxItems=2, columns=2 },
}

Topology.SLOT_KEYS = {
    scout_ray = { "scout_ray:right:inner", "scout_ray:right:outer", "scout_ray:left:inner", "scout_ray:left:outer" },
    haul = { "haul:left:outer", "haul:right:outer" },
}

Topology.SLOT_ALIASES = {
    scout_ray = {
        ["1"]="scout_ray:right:inner", ["right.inner"]="scout_ray:right:inner", ["right:inner"]="scout_ray:right:inner", ["right_inner"]="scout_ray:right:inner",
        ["2"]="scout_ray:right:outer", ["right.outer"]="scout_ray:right:outer", ["right:outer"]="scout_ray:right:outer", ["right_outer"]="scout_ray:right:outer",
        ["3"]="scout_ray:left:inner", ["left.inner"]="scout_ray:left:inner", ["left:inner"]="scout_ray:left:inner", ["left_inner"]="scout_ray:left:inner",
        ["4"]="scout_ray:left:outer", ["left.outer"]="scout_ray:left:outer", ["left:outer"]="scout_ray:left:outer", ["left_outer"]="scout_ray:left:outer",
    },
    haul = {
        ["1"]="haul:left:outer", ["left"]="haul:left:outer", ["left.outer"]="haul:left:outer", ["left:outer"]="haul:left:outer", ["left_outer"]="haul:left:outer",
        ["2"]="haul:right:outer", ["right"]="haul:right:outer", ["right.outer"]="haul:right:outer", ["right:outer"]="haul:right:outer", ["right_outer"]="haul:right:outer",
    },
}

function Topology.slotKeysForHost(hostId)
    return type(hostId) == "string" and Topology.SLOT_KEYS[hostId] or nil
end

function Topology.normalizeSlotKey(hostId, value)
    local keys = Topology.slotKeysForHost(hostId)
    if not keys or type(value) ~= "string" then return nil end
    local key = value:lower():match("^%s*(.-)%s*$")
    local aliases = Topology.SLOT_ALIASES[hostId]
    if aliases and aliases[key] then return aliases[key] end
    for _, candidate in ipairs(keys) do if candidate == key then return candidate end end
    return nil
end

function Topology.hostCandidates(profile)
    local name = profile.blueprint
    return {
        "/TWFWeaponInventory/" .. name .. "." .. profile.actorClass,
        "/TWFWeaponInventory/" .. name,
        "/TWFWeaponInventory/Content/" .. name .. "." .. profile.actorClass,
        "/TWFWeaponInventory/Content/" .. name,
    }
end

return Topology
