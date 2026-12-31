-- Lazy, request-driven registry for interchangeable weapon HUD providers.
--
-- A weapon acquires a HUD lease as it starts preparing to fire and releases it
-- when the hold cancels, fires, changes channel, opens a menu or leaves the
-- vehicle. No lease means no active provider. The configured provider is chosen
-- from registered providers which are marked enabled and were shipped in the
-- provider list.

local HudService = {}
HudService.__index = HudService

function HudService.new(providers)
    local list = {}
    for _, provider in ipairs(providers or {}) do
        if type(provider) == "table" and type(provider.id) == "string" and type(provider.create) == "function"
            and provider.enabled ~= false then
            list[#list + 1] = provider
        end
    end
    table.sort(list, function(a, b)
        local ao, bo = tonumber(a.order) or 1000, tonumber(b.order) or 1000
        if ao == bo then return tostring(a.id) < tostring(b.id) end
        return ao < bo
    end)
    return setmetatable({
        providers = list, instances = {}, leases = {}, activeId = nil,
    }, HudService)
end

function HudService:addProvider(provider)
    if type(provider) ~= "table" or type(provider.id) ~= "string" or type(provider.create) ~= "function" then
        return false, "HUD provider requires id and create(env)"
    end
    for _, existing in ipairs(self.providers) do
        if existing.id == provider.id then return false, "duplicate HUD provider id: " .. provider.id end
    end
    self.providers[#self.providers + 1] = provider
    table.sort(self.providers, function(a, b)
        local ao, bo = tonumber(a.order) or 1000, tonumber(b.order) or 1000
        if ao == bo then return tostring(a.id) < tostring(b.id) end
        return ao < bo
    end)
    return true
end

function HudService:request(ownerId, request)
    if ownerId == nil or ownerId == "" then return false end
    self.leases[ownerId] = request or true
    return true
end

function HudService:release(ownerId)
    if ownerId == nil then return false end
    local existed = self.leases[ownerId] ~= nil
    self.leases[ownerId] = nil
    return existed
end

function HudService:releaseAll()
    self.leases = {}
end

function HudService:hasRequests()
    return next(self.leases) ~= nil
end

function HudService:activeIsNativeContinuous()
    if not self.activeId or not self:hasRequests() then return false end
    for _, provider in ipairs(self.providers) do
        if provider.id == self.activeId then return provider.nativeContinuous == true end
    end
    return false
end

function HudService:_resolve(preferred)
    local wanted = tostring(preferred or ""):lower()
    for _, provider in ipairs(self.providers) do
        local id, value = tostring(provider.id):lower(), tostring(provider.settingValue or ""):lower()
        if id == wanted or (value ~= "" and value == wanted) then return provider end
    end
    -- Unknown/removed provider setting falls back to first shipped provider.
    return self.providers[1]
end

function HudService:_instance(provider, env)
    local instance = self.instances[provider.id]
    if instance then return instance end
    local ok, value = pcall(provider.create, env)
    if not ok or type(value) ~= "table" or type(value.update) ~= "function" then
        return nil, "HUD provider create failed: " .. tostring(provider.id) .. ": " .. tostring(value)
    end
    self.instances[provider.id] = value
    return value
end

function HudService:update(playerController, states, env)
    env = env or {}
    local settings, config = env.settings or {}, env.config or {}
    local enabled = settings.HudEnabled ~= false and env.enabled ~= false
    local selected = nil
    if enabled and self:hasRequests() then
        selected = self:_resolve(settings.HudStyle or env.preferredId)
    end
    local selectedId = selected and selected.id or nil

    if self.activeId ~= selectedId then
        local old = self.activeId and self.instances[self.activeId] or nil
        if old then pcall(old.update, old, playerController, nil) end
        self.activeId = selectedId
    end
    if not selected then return true, nil end

    local instance, createError = self:_instance(selected, env)
    if not instance then return false, createError end
    if type(instance.options) == "table" then
        instance.options.enabled = true
        instance.options.opacity = settings.HudOpacity or instance.options.opacity
        instance.options.progressStepSegments = settings.HudProgressStepSegments or instance.options.progressStepSegments
    end
    local ok, updated, err = pcall(instance.update, instance, playerController, states)
    if not ok then return false, updated end
    if updated == false then return false, err end
    return true, selected.id
end

return HudService
