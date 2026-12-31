-- Persistent firing assignments. Primary is four checkbox presets; the global
-- selected preset decides which primary column the primary fire key uses.
local Store = {}
Store.__index = Store
Store.PRIMARY, Store.SECONDARY, Store.PRESET_COUNT = "primary", "secondary", 4

local function validPreset(preset) return type(preset) == "number" and preset == math.floor(preset) and preset >= 1 and preset <= Store.PRESET_COUNT end
local function defaultPath() return "./ue4ss/Mods/SN2ModSettingsRemade/saved/TadpoleWeaponFramework_slots.lua" end

function Store.new(catalog, path)
    local self = setmetatable({ catalog = catalog, path = path == nil and defaultPath() or path,
        values = { primary = {}, secondary = {} }, selectedPrimaryPreset = 1 }, Store)
    self:load(); return self
end

function Store:_defaultPrimary(preset) return preset == 1 end
function Store:_defaultSecondary() return false end
function Store:_loadFlatPrimary(source)
    for key, value in pairs(source or {}) do if self.catalog.byKey[key] and type(value) == "boolean" then self.values.primary[key] = { [1] = value } end end
end
function Store:_loadSecondary(source)
    for key, value in pairs(source or {}) do if self.catalog.byKey[key] and type(value) == "boolean" then self.values.secondary[key] = value end end
end

function Store:load()
    if not self.path then return end
    local f = io.open(self.path, "r") or io.open(self.path:gsub("^%./", ""), "r"); if not f then return end
    local text = f:read("a"); f:close(); local fn = load(text, "@" .. tostring(self.path), "t", {}); if not fn then return end
    local ok, value = pcall(fn); if not ok or type(value) ~= "table" then return end
    if value.schema == 3 then
        if validPreset(value.selectedPrimaryPreset) then self.selectedPrimaryPreset = value.selectedPrimaryPreset end
        for key, presets in pairs(type(value.primary) == "table" and value.primary or {}) do
            if self.catalog.byKey[key] and type(presets) == "table" then
                local stored = {}; for preset = 1, Store.PRESET_COUNT do if type(presets[preset]) == "boolean" then stored[preset] = presets[preset] end end
                self.values.primary[key] = stored
            end
        end
        self:_loadSecondary(value.secondary)
    elseif type(value.primary) == "table" or type(value.secondary) == "table" then
        self:_loadFlatPrimary(value.primary); self:_loadSecondary(value.secondary)
    else
        self:_loadFlatPrimary(value)
    end
end

function Store:getPrimaryPreset() return self.selectedPrimaryPreset end
function Store:isPresetActive(key, preset)
    if not self.catalog.byKey[key] or not validPreset(preset) then return false end
    local assigned = self.values.primary[key]; local value = assigned and assigned[preset]
    if value ~= nil then return value == true end
    return self:_defaultPrimary(preset)
end
function Store:isRoleActive(key, role)
    if role == Store.PRIMARY then return self:isPresetActive(key, self.selectedPrimaryPreset) end
    if role == Store.SECONDARY then local value = self.values.secondary[key]; return value == nil and self:_defaultSecondary() or value == true end
    return false
end
function Store:isActive(key) return self:isRoleActive(key, Store.PRIMARY) end
function Store:isSecondaryActive(key) return self:isRoleActive(key, Store.SECONDARY) end

function Store:save()
    if not self.path then return false end
    local tmp = self.path .. ".tmp"; local f = io.open(tmp, "w"); if not f then return false end
    f:write("-- TadpoleWeaponFramework firing presets (schema 3).\nreturn {\n    schema = 3,\n    selectedPrimaryPreset = " .. tostring(self.selectedPrimaryPreset) .. ",\n    primary = {\n")
    for _, row in ipairs(self.catalog.rows) do
        f:write(string.format("        [%q] = {", row.key))
        for preset = 1, Store.PRESET_COUNT do f:write(string.format("%s %s", preset == 1 and "" or ",", self:isPresetActive(row.key, preset) and "true" or "false")) end
        f:write(" },\n")
    end
    f:write("    },\n    secondary = {\n"); for _, row in ipairs(self.catalog.rows) do f:write(string.format("        [%q] = %s,\n", row.key, self:isSecondaryActive(row.key) and "true" or "false")) end
    f:write("    },\n}\n"); f:close(); os.remove(self.path); return os.rename(tmp, self.path) == true
end

function Store:setPresetActive(key, preset, active)
    if not self.catalog.byKey[key] or not validPreset(preset) then return false end
    active = active == true; if self:isPresetActive(key, preset) == active then return false end
    local assigned = self.values.primary[key]; if assigned == nil then assigned = {}; self.values.primary[key] = assigned end
    assigned[preset] = active; self:save()
    if self.onChanged and preset == self.selectedPrimaryPreset then self.onChanged(key, Store.PRIMARY, active, preset) end
    if self.onPresetAssignmentChanged then self.onPresetAssignmentChanged(key, preset, active) end
    return true
end
function Store:setRoleActive(key, role, active)
    if role == Store.PRIMARY then return self:setPresetActive(key, self.selectedPrimaryPreset, active) end
    if role ~= Store.SECONDARY or not self.catalog.byKey[key] then return false end
    active = active == true; if self:isSecondaryActive(key) == active then return false end
    self.values.secondary[key] = active; self:save()
    if self.onChanged then self.onChanged(key, Store.SECONDARY, active) end; return true
end
function Store:setActive(key, active) return self:setRoleActive(key, Store.PRIMARY, active) end
function Store:setSecondaryActive(key, active) return self:setRoleActive(key, Store.SECONDARY, active) end
function Store:setPrimaryPreset(preset)
    if not validPreset(preset) or preset == self.selectedPrimaryPreset then return false end
    local old = self.selectedPrimaryPreset; self.selectedPrimaryPreset = preset; self:save()
    if self.onPresetChanged then self.onPresetChanged(old, preset) end; return true
end
function Store:cyclePrimaryPreset() local nextPreset = (self.selectedPrimaryPreset % Store.PRESET_COUNT) + 1; self:setPrimaryPreset(nextPreset); return nextPreset end

return Store
