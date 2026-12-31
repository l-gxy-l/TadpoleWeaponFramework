-- Generic FMOD cue player. Projectile types only declare logical sound IDs;
-- Scripts/audio.lua maps those IDs to FMOD event assets.

local Audio = {}
Audio.__index = Audio

local function isValid(object)
    if not object then return false end
    local ok, valid = pcall(function() return object:IsValid() end)
    return ok and valid == true
end

function Audio.new(cueMap, options)
    return setmetatable({
        cues = type(cueMap) == "table" and cueMap or {},
        events = {},
        loops = {},
        statics = nil,
        parameterRamp = type(options) == "table" and options.parameterRamp or nil,
    }, Audio)
end

function Audio:_statics()
    if isValid(self.statics) then return self.statics end
    self.statics = nil
    local ok, value = pcall(function()
        return StaticFindObject("/Script/FMODStudio.Default__FMODBlueprintStatics")
    end)
    if ok and isValid(value) then self.statics = value; return value end
    return nil
end

function Audio:_event(cueId)
    if type(cueId) ~= "string" or cueId == "" then return nil end
    local cached = self.events[cueId]
    if isValid(cached) then return cached end
    self.events[cueId] = nil
    local cue = self.cues[cueId]
    local path = type(cue) == "table" and cue.path or cue
    if type(path) ~= "string" then return nil end
    if type(LoadAsset) == "function" then
        local ok, value = pcall(LoadAsset, path)
        if ok and isValid(value) then self.events[cueId] = value; return value end
    end
    if type(StaticFindObject) == "function" then
        local ok, value = pcall(StaticFindObject, path)
        if ok and isValid(value) then self.events[cueId] = value; return value end
    end
    return nil
end

function Audio:_applyParameters(instance, cueId)
    if not isValid(instance) then return false end
    local cue = self.cues[cueId]
    local parameters = type(cue) == "table" and cue.parameters or nil
    if type(parameters) ~= "table" then return true end
    local setter = instance.SetParameter or instance.SetParameterByName
    if type(setter) ~= "function" then return false end
    for name, value in pairs(parameters) do
        local ok = pcall(function() setter(instance, name, value) end)
        if not ok then return false end
    end
    return true
end

function Audio:preload()
    for cueId in pairs(self.cues) do self:_event(cueId) end
end

function Audio:playOneShot(cueId, context)
    local statics, event = self:_statics(), self:_event(cueId)
    local tadpole = context and context.tadpole
    if not statics or not event or not isValid(tadpole) then return false end
    local okWorld, world = pcall(function() return tadpole:GetWorld() end)
    if not okWorld or not isValid(world) then return false end
    local ok, instance = pcall(function() return statics:PlayEvent2D(world, event, true) end)
    if not ok then return false end
    self:_applyParameters(instance, cueId)
    return true
end

local function loopKey(ownerId, cueId)
    return tostring(ownerId or "global") .. "|" .. tostring(cueId)
end

function Audio:_parameterRampSpec(cueId)
    local cue = self.cues[cueId]
    return type(cue) == "table" and cue.parameterRamp or nil
end

function Audio:_stopParameterRamp(key, cueId)
    if self:_parameterRampSpec(cueId) ~= nil and self.parameterRamp then
        self.parameterRamp:stop(key)
    end
end

function Audio:stopLoop(ownerId, cueId)
    local key = loopKey(ownerId, cueId)
    local entry = self.loops[key]
    self.loops[key] = nil
    self:_stopParameterRamp(key, cueId)
    if entry then
        local component = entry.component
        if isValid(component) then pcall(function() component:Stop() end) end
    end
    return entry ~= nil
end

function Audio:playLoop(ownerId, cueId, context)
    self:stopLoop(ownerId, cueId)
    local statics, event = self:_statics(), self:_event(cueId)
    local tadpole = context and context.tadpole
    if not statics or not event or not isValid(tadpole) then return false end
    local okRoot, root = pcall(function() return tadpole:K2_GetRootComponent() end)
    if not okRoot or not isValid(root) then return false end
    local ok, component = pcall(function()
        return statics:PlayEventAttached(event, root, FName("None"), { X = 0, Y = 0, Z = 0 },
            0, true, true, true)
    end)
    if ok and isValid(component) then
        self:_applyParameters(component, cueId)
        local key = loopKey(ownerId, cueId)
        self.loops[key] = { component = component, cueId = cueId }
        local ramp = self:_parameterRampSpec(cueId)
        if ramp and self.parameterRamp then
            local duration = tonumber(context and context.trigger and context.trigger.requiredSeconds)
            if duration and duration > 0 then
                self.parameterRamp:start(key, component, ramp.parameter or "charge_amount", duration, ramp.stepSeconds)
            end
        end
        return true
    end
    return false
end

function Audio:stopAll(ownerId)
    if ownerId ~= nil then
        local prefix = tostring(ownerId) .. "|"
        local keys = {}
        for key in pairs(self.loops) do if key:sub(1, #prefix) == prefix then keys[#keys + 1] = key end end
        for _, key in ipairs(keys) do
            local entry = self.loops[key]
            self.loops[key] = nil
            if entry then
                self:_stopParameterRamp(key, entry.cueId)
                if isValid(entry.component) then pcall(function() entry.component:Stop() end) end
            end
        end
        return
    end
    local keys = {}
    for key in pairs(self.loops) do keys[#keys + 1] = key end
    for _, key in ipairs(keys) do
        local entry = self.loops[key]
        self.loops[key] = nil
        if entry then
            self:_stopParameterRamp(key, entry.cueId)
            if isValid(entry.component) then pcall(function() entry.component:Stop() end) end
        end
    end
end

return Audio
