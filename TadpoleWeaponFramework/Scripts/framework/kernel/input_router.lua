-- Resolves input channels to zero or more WeaponInstances.
-- Modes: all (default), index. Weapon switching/cycling is intentionally absent.

local InputRouter = {}
InputRouter.__index = InputRouter

function InputRouter.new(channels)
    local list = {}
    for _, channel in ipairs(channels or {}) do
        if type(channel) == "table" and type(channel.id) == "string" and channel.enabled ~= false then
            list[#list + 1] = channel
        end
    end
    return setmetatable({ channels = list }, InputRouter)
end

function InputRouter:setChannels(channels)
    self.channels = {}
    for _, channel in ipairs(channels or {}) do
        if channel.enabled ~= false then self.channels[#self.channels + 1] = channel end
    end
end

-- A filter without a role is the global fallback used by callers that do not
-- distinguish firing roles. Role filters let one physical slot expose separate
-- primary and secondary firing eligibility without duplicating instances.
function InputRouter:setInstanceFilter(predicate, role)
    if role == nil then self.instanceFilter = predicate
    else
        self.roleFilters = self.roleFilters or {}
        self.roleFilters[role] = predicate
    end
end

function InputRouter:getChannel(id)
    for _, channel in ipairs(self.channels) do if channel.id == id then return channel end end
    return nil
end

function InputRouter:_channelScope(channel, instances)
    local out = {}
    for _, instance in ipairs(instances or {}) do
        if channel.mount == nil or instance.mountId == channel.mount then out[#out + 1] = instance end
    end
    return out
end

function InputRouter:_eligible(instance, channel)
    local role = channel and channel.activationRole
    local roleFilter = role and self.roleFilters and self.roleFilters[role] or nil
    local filter = roleFilter or self.instanceFilter
    return filter == nil or filter(instance) == true
end

function InputRouter:_scope(channel, instances)
    local out = {}
    for _, instance in ipairs(self:_channelScope(channel, instances)) do
        if self:_eligible(instance, channel) then out[#out + 1] = instance end
    end
    return out
end

function InputRouter:scope(channelId, instances)
    local channel = self:getChannel(channelId)
    return channel and self:_scope(channel, instances) or {}
end

function InputRouter:resolve(channelId, instances)
    local channel = self:getChannel(channelId)
    if channel == nil then return {} end
    if channel.mode == nil or channel.mode == "all" then return self:_scope(channel, instances) end
    if channel.mode == "index" then
        -- index names a physical position in the mount. Disabling that position
        -- makes the channel empty; it must not retarget a different hardpoint.
        local instance = self:_channelScope(channel, instances)[tonumber(channel.index) or 1]
        return instance and self:_eligible(instance, channel) and { instance } or {}
    end
    -- Unknown modes fail closed rather than reviving cycle/selected behavior.
    return {}
end

return InputRouter
