-- Public extension surface. All mutations validate before touching live tables.
local Contract = require("framework.kernel.projectile_contract")

local SDK = {}
SDK.__index = SDK

local function namespaced(id)
    return type(id) == "string" and id:match("^[%w_%.%-]+:[%w_%.%-]+$") ~= nil
end

function SDK.new(options)
    return setmetatable({
        registry = options.registry, chargeEffects = options.chargeEffects,
        audioCues = options.audioCues, installations = options.installations,
        projectileModules = options.projectileModules,
        effectCues = options.effectCues or {}, slotCatalog = options.slotCatalog,
        hudService = options.hudService, log = options.log or function() end,
        onChanged = options.onChanged or function() end,
        readyCallbacks = {}, ready = false,
    }, SDK)
end

function SDK:_changed() pcall(self.onChanged) end

function SDK:validateChargeEffect(effect)
    if type(effect) ~= "table" or not namespaced(effect.id) then error("charge effect needs namespaced id") end
    if type(effect.trigger) ~= "table" then error("charge effect " .. effect.id .. " needs trigger") end
    local kind = effect.trigger.kind or "instant"
    if kind ~= "instant" and kind ~= "hold_required" and kind ~= "hold_optional" then
        error("charge effect " .. effect.id .. " has unknown trigger kind")
    end
    if kind == "hold_required" and not ((tonumber(effect.trigger.holdSeconds) or 0) > 0) then error("holdSeconds must be > 0") end
    if kind == "hold_optional" and not ((tonumber(effect.trigger.fullChargeSeconds or 2) or 0) > 0) then error("fullChargeSeconds must be > 0") end
    return true
end

function SDK:registerChargeEffect(effect)
    local ok, err = pcall(self.validateChargeEffect, self, effect)
    if not ok then return false, err end
    if self.chargeEffects[effect.id] ~= nil then return false, "duplicate charge effect id: " .. effect.id end
    self.chargeEffects[effect.id] = effect
    self:_changed()
    return true, effect
end

function SDK:registerAudioCues(cues)
    if type(cues) ~= "table" then return false, "audio cues must be a map" end
    for id, path in pairs(cues) do
        if not namespaced(id) then return false, "audio cue id must be namespaced: " .. tostring(id) end
        if type(path) ~= "string" or path == "" then return false, "audio cue path must be non-empty: " .. id end
        if self.audioCues[id] ~= nil then return false, "duplicate audio cue id: " .. id end
    end
    for id, path in pairs(cues) do self.audioCues[id] = path end
    return true, cues
end

function SDK:registerEffectCues(cues)
    if type(cues) ~= "table" then return false, "effect cues must be a map" end
    for id, target in pairs(cues) do
        if not namespaced(id) then return false, "effect cue id must be namespaced: " .. tostring(id) end
        if type(target) ~= "string" and type(target) ~= "table" then return false, "effect cue needs asset string/table: " .. id end
        if self.effectCues[id] ~= nil then return false, "duplicate effect cue id: " .. id end
    end
    for id, target in pairs(cues) do self.effectCues[id] = target end
    return true, cues
end

function SDK:registerProjectile(manifest)
    if type(manifest) ~= "table" or not namespaced(manifest.id) then
        return false, "external projectile id must be namespaced like author.mod:name"
    end
    local ok, checked = pcall(Contract.normalize, manifest)
    if not ok then return false, checked end
    for _, effectId in ipairs(checked.chargeEffects or {}) do
        if self.chargeEffects[effectId] == nil then return false, "unknown chargeEffect: " .. tostring(effectId) end
    end
    for _, cue in pairs(checked.sounds or {}) do
        if self.audioCues[cue] == nil then return false, "unknown audio cue: " .. tostring(cue) end
    end
    local registered, result = pcall(function() return self.registry:register(checked) end)
    if not registered then return false, result end
    -- Placeholder module availability is framework-owned for now. Authors do
    -- not claim a vanilla inventory item or a Tadpole upgrade slot.
    self.projectileModules:registerPlaceholder(result.id, 1)
    self:_changed()
    return true, result
end

function SDK:registerModuleItem(providerId, itemTypePath)
    if type(providerId) ~= "string" or self.registry:get(providerId) == nil then
        return false, "module item mapping references unknown projectile provider: " .. tostring(providerId)
    end
    local ok, result = pcall(function() return self.projectileModules:registerItemMapping(providerId, itemTypePath) end)
    if not ok then return false, result end
    self:_changed()
    return true, result
end

function SDK:registerInstallation(hostId, binding)
    local host = self.slotCatalog.hosts[hostId]
    if host == nil then return false, "unknown weapon host: " .. tostring(hostId) end
    if type(binding) ~= "table" then return false, "installation binding must be a table" end
    local slotKey = tostring(hostId) .. ":" .. tostring(binding.mount) .. ":" .. tostring(binding.hardpoint)
    if self.slotCatalog.byKey[slotKey] == nil then return false, "unknown physical slot: " .. slotKey end
    local definition = self.registry:get(binding.weapon)
    if definition == nil then return false, "unknown projectile provider: " .. tostring(binding.weapon) end
    if definition.thermal ~= nil and binding.chargeEffect ~= nil then
        return false, "thermal auto projectile cannot bind a chargeEffect: " .. tostring(binding.weapon)
    end
    if binding.chargeEffect ~= nil then
        if self.chargeEffects[binding.chargeEffect] == nil then return false, "unknown chargeEffect: " .. tostring(binding.chargeEffect) end
        local allowed = false
        for _, id in ipairs(definition.chargeEffects or {}) do if id == binding.chargeEffect then allowed = true end end
        if not allowed then return false, "projectile does not allow chargeEffect " .. tostring(binding.chargeEffect) end
    end
    local list = self.installations[hostId] or {}
    for _, existing in ipairs(list) do
        if existing.mount == binding.mount and existing.hardpoint == binding.hardpoint then
            return false, "physical slot already installed: " .. slotKey
        end
    end
    local copy = {}
    for key, value in pairs(binding) do copy[key] = value end
    copy.enabled = copy.enabled ~= false
    list[#list + 1] = copy
    self.installations[hostId] = list
    self:_changed()
    return true, copy
end

function SDK:registerHudProvider(provider)
    local ok, result = self.hudService:addProvider(provider)
    if ok then self:_changed() end
    return ok, result
end

function SDK:whenReady(callback)
    if type(callback) ~= "function" then return false, "callback must be a function" end
    if self.ready then
        local ok, err = pcall(callback)
        if not ok then self.log(1, "extension ready callback failed: " .. tostring(err)); return false, err end
        return true
    end
    self.readyCallbacks[#self.readyCallbacks + 1] = callback
    return true
end

function SDK:validateRuntime()
    local errors = {}
    for hostId, list in pairs(self.installations) do
        for _, binding in ipairs(list) do
            local key = tostring(hostId) .. ":" .. tostring(binding.mount) .. ":" .. tostring(binding.hardpoint)
            if self.slotCatalog.byKey[key] == nil then errors[#errors + 1] = "installation references missing slot " .. key end
            local definition = self.registry:get(binding.weapon)
            if definition == nil then errors[#errors + 1] = "installation references missing projectile " .. tostring(binding.weapon) end
            if binding.chargeEffect ~= nil and self.chargeEffects[binding.chargeEffect] == nil then
                errors[#errors + 1] = "installation references missing chargeEffect " .. tostring(binding.chargeEffect)
            end
        end
    end
    for _, definition in ipairs(self.registry:list()) do
        for _, effectId in ipairs(definition.chargeEffects or {}) do
            if self.chargeEffects[effectId] == nil then errors[#errors + 1] = "projectile " .. definition.id .. " references missing chargeEffect " .. effectId end
        end
        for _, cue in pairs(definition.sounds or {}) do
            if self.audioCues[cue] == nil then errors[#errors + 1] = "projectile " .. definition.id .. " references missing audio cue " .. tostring(cue) end
        end
    end
    if #errors > 0 then return false, errors end
    return true
end

function SDK:markReady()
    if self.ready then return true end
    local ok, errors = self:validateRuntime()
    if not ok then for _, err in ipairs(errors) do self.log(1, "SDK validation: " .. err) end; return false, errors end
    self.ready = true
    local callbacks = self.readyCallbacks; self.readyCallbacks = {}
    for _, callback in ipairs(callbacks) do
        local called, err = pcall(callback)
        if not called then self.log(1, "extension ready callback failed: " .. tostring(err)) end
    end
    return true
end

function SDK:describe()
    local installations = {}
    for hostId, list in pairs(self.installations) do installations[hostId] = #list end
    local effects, cues = {}, {}
    for id in pairs(self.effectCues) do effects[#effects + 1] = id end
    for id in pairs(self.audioCues) do cues[#cues + 1] = id end
    table.sort(effects); table.sort(cues)
        return { apiVersion = 2, contractVersion = Contract.VERSION, supportedProviderContracts = { 2, 3 }, ready = self.ready,
        projectileCount = #self.registry:list(), moduleCount = #self.projectileModules:list(),
        moduleItemMappingCount = #self.projectileModules:listMappings(),
        audioCues = cues, effectCues = effects,
        installations = installations }
end

return SDK
