-- Resolve which chassis currently supplies the Tadpole and which weapon
-- systems it accepts. Data lives in Scripts/weapon_hosts.lua.
local WeaponHost = {}
WeaponHost.__index = WeaponHost

local function valid(object)
    if not object then return false end
    local ok, value = pcall(function() return object:IsValid() end)
    return ok and value == true
end

local function normalize(value)
    return tostring(value or ""):lower():gsub("[^%w]", "")
end

function WeaponHost.new(declaration)
    declaration = declaration or {}
    local self = setmetatable({ declaration = declaration, systemId = declaration.systemId, profiles = {} }, WeaponHost)
    local source = declaration.profiles or {}
    local order = declaration.order or {}
    local seen = {}
    local function add(profile)
        if type(profile) ~= "table" or type(profile.id) ~= "string" or seen[profile.id] then return end
        seen[profile.id] = true
        self.profiles[#self.profiles + 1] = profile
    end
    for _, id in ipairs(order) do
        for _, profile in ipairs(source) do if profile.id == id then add(profile); break end end
    end
    for _, profile in ipairs(source) do add(profile) end
    self.base = nil
    for _, profile in ipairs(self.profiles) do if profile.base then self.base = profile; break end end
    return self
end

function WeaponHost:_assigned(profile)
    return profile ~= nil and type(profile.weaponSystems) == "table" and profile.weaponSystems[self.systemId] == true
end

function WeaponHost:_view(profile, chassis, active, reason)
    local systems = {}
    for id, enabled in pairs(profile and profile.weaponSystems or {}) do
        if enabled == true then systems[#systems + 1] = id end
    end
    table.sort(systems)
    return {
        id = profile and profile.id or "unassigned",
        displayName = profile and profile.displayName or "Unassigned Chassis",
        assigned = self:_assigned(profile),
        active = active == true,
        reason = reason,
        weaponSystems = systems,
        chassis = chassis,
    }
end

function WeaponHost:_classMatches(actor, profile)
    local names = {}
    local ok, class = pcall(function() return actor:GetClass() end)
    if ok and class then
        local okName, name = pcall(function() return class:GetFName():ToString() end)
        if okName and name then names[#names + 1] = tostring(name) end
        local okFull, full = pcall(function() return class:GetFullName() end)
        if okFull and full then names[#names + 1] = tostring(full) end
    end
    if type(getFullName) == "function" then
        local okFull, full = pcall(getFullName, actor)
        if okFull and full then names[#names + 1] = tostring(full) end
    end
    for _, raw in ipairs(names) do
        local normalized = normalize(raw)
        for _, alias in ipairs(profile.classAliases or {}) do
            if normalized == normalize(alias) or normalized:find(normalize(alias), 1, true) then return true end
        end
    end
    return false
end

function WeaponHost:_currentChassis(tadpole)
    -- Chassis-swap mods update the deployed actor before/without rewriting the
    -- legacy current-chassis getter. Always prefer the actually deployed one.
    for _, method in ipairs({ "GetCurrentDeployedChassis", "GetCurrentChassis" }) do
        local ok, value = pcall(function() return tadpole[method](tadpole) end)
        if ok and valid(value) then return value end
    end
    return nil
end

function WeaponHost:resolve(tadpole)
    local chassis = self:_currentChassis(tadpole)
    if chassis == nil then
        local assigned = self:_assigned(self.base)
        local reason = assigned and "base_tadpole" or ((self.base and self.base.inactiveReason) or "no_weapon_system")
        return self:_view(self.base, nil, assigned, reason)
    end

    local profile = nil
    for _, candidate in ipairs(self.profiles) do
        if not candidate.base and self:_classMatches(chassis, candidate) then profile = candidate; break end
    end
    if profile == nil then return self:_view(nil, chassis, false, "unassigned_chassis") end
    local assigned = self:_assigned(profile)
    if not assigned then return self:_view(profile, chassis, false, "no_weapon_system") end
    if profile.requiresDeployment then
        local ok, deployed = pcall(function() return chassis:IsDeployed() end)
        if ok and deployed == false then return self:_view(profile, chassis, false, "chassis_not_deployed") end
    end
    return self:_view(profile, chassis, true, "assigned")
end

function WeaponHost:list()
    local out = {}
    for _, profile in ipairs(self.profiles) do
        local systems = {}
        for id, enabled in pairs(profile.weaponSystems or {}) do if enabled == true then systems[#systems + 1] = id end end
        table.sort(systems)
        out[#out + 1] = {
            id = profile.id, displayName = profile.displayName, base = profile.base == true,
            weaponSystems = systems,
        }
    end
    return out
end

return WeaponHost
