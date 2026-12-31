-- Availability ledger for projectile modules, separate from Provider definitions.
-- Placeholder counts remain the fallback for hosts without native inventory;
-- native-backed hosts instead map real UUWEItemType paths to Provider ids.
local Support = require("framework.support")
local Modules = {}
Modules.__index = Modules

function Modules.new(registry)
    return setmetatable({ registry = registry, byProvider = {}, order = {}, byItemType = {}, mappings = {} }, Modules)
end

function Modules:registerPlaceholder(providerId, count)
    if self.registry and self.registry:get(providerId) == nil then
        error("placeholder module references unknown projectile provider: " .. tostring(providerId))
    end
    if self.byProvider[providerId] ~= nil then
        error("placeholder module already registered for provider: " .. tostring(providerId))
    end
    count = tonumber(count) or 1
    count = math.floor(count)
    if count < 1 then error("placeholder module count must be >= 1") end
    local record = { id = providerId, kind = "placeholder", count = count }
    self.byProvider[providerId], self.order[#self.order + 1] = record, providerId
    return record
end

function Modules:registerItemMapping(providerId, itemTypePath)
    if self.registry and self.registry:get(providerId) == nil then
        error("module item mapping references unknown projectile provider: " .. tostring(providerId))
    end
    if not Support.isContentObjectPath(itemTypePath) then
        error("module item mapping needs a concrete content object path (/Game/... or /<Plugin>/...): " .. tostring(itemTypePath))
    end
    if self.byProvider[providerId] == nil then
        error("module item mapping registered before placeholder/provider availability: " .. tostring(providerId))
    end
    if self.byItemType[itemTypePath] ~= nil then
        error("item type already mapped to a projectile provider: " .. itemTypePath)
    end
    local record = { provider = providerId, itemType = itemTypePath }
    self.byItemType[itemTypePath] = providerId
    self.mappings[#self.mappings + 1] = record
    return { provider = providerId, itemType = itemTypePath }
end

function Modules:countsFromItems(items)
    local out = {}
    for _, item in ipairs(items or {}) do
        local itemType = type(item) == "table" and item.type or nil
        local count = type(item) == "table" and (tonumber(item.count) or 0) or 0
        local providerId = type(itemType) == "string" and self.byItemType[itemType] or nil
        if providerId and count > 0 then
            out[providerId] = (out[providerId] or 0) + count
        end
    end
    return out
end

function Modules:slotBindingsFromItems(slotItems)
    -- Ray's four independent 1x1 native inventories bind a Provider to the
    -- exact physical slot that contains its module. Counts across different
    -- slots must never be collapsed into a greedy first-slot allocation.
    local out = {}
    for slotKey, item in pairs(slotItems or {}) do
        local itemType = type(item) == "table" and item.type or nil
        local count = type(item) == "table" and (tonumber(item.count) or 0) or 0
        local providerId = type(itemType) == "string" and self.byItemType[itemType] or nil
        if providerId and count > 0 then
            out[slotKey] = { providerId = providerId, count = count }
        end
    end
    return out
end

function Modules:isMappedItemType(itemTypePath)
    return type(itemTypePath) == "string" and self.byItemType[itemTypePath] ~= nil
end

function Modules:listMappings()
    local out = {}
    for _, mapping in ipairs(self.mappings) do
        out[#out + 1] = { provider = mapping.provider, itemType = mapping.itemType }
    end
    return out
end

function Modules:counts()
    local out = {}
    for _, providerId in ipairs(self.order) do out[providerId] = self.byProvider[providerId].count end
    return out
end

function Modules:list()
    local out = {}
    for _, providerId in ipairs(self.order) do
        local record = self.byProvider[providerId]
        local itemTypes = {}
        for _, mapping in ipairs(self.mappings) do
            if mapping.provider == record.id then itemTypes[#itemTypes + 1] = mapping.itemType end
        end
        out[#out + 1] = { id = record.id, kind = record.kind, count = record.count, itemTypes = itemTypes }
    end
    return out
end

return Modules
