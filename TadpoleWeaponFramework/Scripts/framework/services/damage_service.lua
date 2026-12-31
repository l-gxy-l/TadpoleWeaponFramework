-- DamageFramework public protocol v1 adapter. Only publisher-boundary work:
-- validate/encode/commit. Creature lookup, range, health and death are DF-owned.
local DamageService = {}
DamageService.__index = DamageService

local DF_PREFIX = "DamageFramework/Public/"
local DF_PROTOCOL_VERSION = 1
local DEFAULT_PUBLISHER_ID = "tadpole-weapon-framework"

local function finite(value) return type(value) == "number" and value == value and math.abs(value) ~= math.huge end
local function nonempty(value) return type(value) == "string" and value ~= "" end
local function cleanField(value) return type(value) == "string" and not value:find("[|\r\n]") end

local function defaultGet(key)
    local ok, value = pcall(function() return ModRef:GetSharedVariable(key) end)
    if not ok then return nil end
    return value
end
local function defaultSet(key, value)
    local ok, result = pcall(function() return ModRef:SetSharedVariable(key, value) end)
    return ok and result ~= false, (not ok or result == false) and tostring(result) or nil
end

function DamageService.new(options)
    options = options or {}
    local publisherId = options.publisherId or DEFAULT_PUBLISHER_ID
    return setmetatable({
        getShared = options.getShared or defaultGet, setShared = options.setShared or defaultSet,
        now = options.now or os.clock, log = options.log or function() end,
        publisherId = publisherId, publisherPrefix = "Publishers/" .. tostring(publisherId) .. "/",
        stats = { backendAvailable = false, protocolVersion = nil, queueSlots = nil, publisherId = publisherId,
            publishes = 0, published = 0, failed = 0, invalid = 0, lastRequestId = nil, lastReceipt = nil,
            lastError = nil, lastPublishedAt = nil, publishedDamage = 0.0 },
        announcedAvailable = false, announcedUnavailable = false,
    }, DamageService)
end

function DamageService:_capabilities()
    if self.getShared(DF_PREFIX .. "Available") ~= true then return false, "backend_not_available" end
    if tonumber(self.getShared(DF_PREFIX .. "ProtocolVersion")) ~= DF_PROTOCOL_VERSION then return false, "protocol_version_not_1" end
    local globalSlots = tonumber(self.getShared(DF_PREFIX .. "QueueSlots"))
    if not finite(globalSlots) or globalSlots <= 0 or globalSlots ~= math.floor(globalSlots) then return false, "invalid_queue_slots" end
    local lane = DF_PREFIX .. self.publisherPrefix
    if self.getShared(lane .. "Available") ~= true then return false, "publisher_lane_not_available" end
    local laneSlots = tonumber(self.getShared(lane .. "QueueSlots"))
    if not finite(laneSlots) or laneSlots <= 0 or laneSlots ~= math.floor(laneSlots) then return false, "invalid_publisher_queue_slots" end
    return true, { protocolVersion = DF_PROTOCOL_VERSION, queueSlots = math.floor(laneSlots) }
end

function DamageService:_receiptFailure(submitted, reason, detail)
    local receipt = { submitted = submitted, reason = reason, backend = "damage_framework", detail = detail }
    self.stats.lastReceipt, self.stats.lastError = receipt, reason
    return receipt
end
function DamageService:_invalid(detail)
    self.stats.invalid, self.stats.failed = self.stats.invalid + 1, self.stats.failed + 1
    return self:_receiptFailure(false, "invalid_request", detail)
end
function DamageService:_failure(reason, detail)
    self.stats.failed = self.stats.failed + 1
    return self:_receiptFailure(false, reason, detail)
end

function DamageService:describe()
    local s = self.stats
    return { backend = "damage_framework", backendAvailable = s.backendAvailable == true,
        protocolVersion = s.protocolVersion, queueSlots = s.queueSlots, publisherId = s.publisherId,
        publishes = s.publishes, published = s.published, failed = s.failed, invalid = s.invalid,
        lastRequestId = s.lastRequestId, lastError = s.lastError, lastPublishedAt = s.lastPublishedAt,
        publishedDamage = s.publishedDamage, lastReceipt = s.lastReceipt }
end

function DamageService:_encode(request, tag, capabilities)
    local location = request.hitLocation
    if type(location) ~= "table" then return nil, "hit_location" end
    local x, y, z = tonumber(location.X or location.x), tonumber(location.Y or location.y), tonumber(location.Z or location.z)
    if not (finite(x) and finite(y) and finite(z)) then return nil, "hit_location" end
    local damage = tonumber(request.damage)
    if not finite(damage) or damage <= 0 or damage > 1000000000 then return nil, "damage" end
    if request.targetFullName ~= nil then
        local target, component, bone = request.targetFullName, request.hitComponentFullName or "-", request.hitBoneName or "-"
        if not nonempty(target) or not cleanField(target) or not cleanField(component) or not cleanField(bone) then return nil, "direct_hit_fields" end
        if component == "" then component = "-" end; if bone == "" then bone = "-" end
        return string.format("DIRECT|%s|%s|%.3f|%.3f|%.3f|%s|%.3f|%s", target, component, x, y, z, bone, damage, tag), nil, "direct"
    end
    local radius = tonumber(request.radiusCentimeters)
    if not finite(radius) or radius <= 0 or radius > 10000 then return nil, "radius_centimeters" end
    if tonumber(string.format("%.3f", radius)) <= 0 or tonumber(string.format("%.3f", damage)) <= 0 then return nil, "precision" end
    return string.format("AREA|%.3f|%.3f|%.3f|%.3f|%.3f|%s", x, y, z, radius, damage, tag), nil, "area"
end

function DamageService:publishDirectDamage(request)
    if type(request) ~= "table" then return self:_invalid("request_not_table") end
    if not nonempty(request.sourceId) or not cleanField(request.sourceId) then return self:_invalid("source_id") end
    local projectile = request.projectileId; if projectile == nil then projectile = request.sourceId end
    if type(projectile) == "number" and not finite(projectile) then return self:_invalid("projectile_id") end
    if type(projectile) ~= "string" and type(projectile) ~= "number" then return self:_invalid("projectile_id") end
    local projectileText = tostring(projectile)
    if projectileText == "" or not cleanField(projectileText) then return self:_invalid("projectile_id") end
    self.stats.publishes = self.stats.publishes + 1
    local available, capabilities = self:_capabilities()
    self.stats.backendAvailable = available
    if not available then
        if not self.announcedUnavailable then self.announcedUnavailable = true; self.log(1, "damage backend unavailable: DamageFramework protocol v1 publisher lane not detected (" .. tostring(capabilities) .. ")") end
        return self:_failure("damage_backend_unavailable")
    end
    if not self.announcedAvailable then
        self.announcedAvailable = true
        self.log(1, string.format("damage backend available: damage_framework protocol=%d publisher=%s slots=%d", capabilities.protocolVersion, self.publisherId, capabilities.queueSlots))
    end
    self.stats.protocolVersion, self.stats.queueSlots = capabilities.protocolVersion, capabilities.queueSlots
    local prefix = DF_PREFIX .. self.publisherPrefix
    local payload, encodeError, mode = self:_encode(request, projectileText, capabilities)
    if not payload then return self:_invalid(encodeError) end
    local currentValue = self.getShared(prefix .. "RequestId")
    local current = tonumber(currentValue)
    if not finite(current) or current < 0 then current = 0 end
    local requestId = math.floor(current) + 1
    local slot = requestId % capabilities.queueSlots
    local slotOk, slotError = self.setShared(prefix .. "Queue/" .. tostring(slot), payload)
    if not slotOk then return self:_failure("publish_failed", slotError or "queue_slot_write_failed") end
    local commitOk, commitError = self.setShared(prefix .. "RequestId", requestId)
    if not commitOk then return self:_failure("publish_failed", commitError or "request_id_commit_failed") end
    local now = self.now()
    self.stats.published, self.stats.lastRequestId, self.stats.lastPublishedAt = self.stats.published + 1, requestId, now
    self.stats.publishedDamage, self.stats.lastError = self.stats.publishedDamage + tonumber(request.damage), nil
    local receipt = { submitted = true, requestId = requestId, backend = "damage_framework",
        protocolVersion = capabilities.protocolVersion, publisherId = self.publisherId, queueSlots = capabilities.queueSlots,
        sourceId = request.sourceId, mode = mode, tag = projectileText, payloadBytes = #payload, consumed = false, healthApplied = false }
    self.stats.lastReceipt = receipt
    return receipt
end

return DamageService
