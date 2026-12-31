-- Pilot session discovery and per-address state. Projectile module
-- availability comes from the framework module ledger, not upgrade inventory.
local Support = require("framework.support")
local UEHelpers = require("UEHelpers")

local Sessions = {}
Sessions.__index = Sessions

function Sessions.new(options)
    return setmetatable({
        registry = options.registry, router = options.router,
        sessions = {}, current = nil,
    }, Sessions)
end

function Sessions:isTadpole(object)
    if not Support.isValid(object) then return false end
    local ok, value = pcall(function() return object:IsA("SN2Tadpole") end)
    if ok and value then return true end
    local full = Support.normalized(Support.getFullName(object))
    return full:find("bptadpolec", 1, true) ~= nil or full:find("sn2tadpole", 1, true) ~= nil
end

function Sessions:isLocallyPilotedBy(tadpole, pc)
    if not self:isTadpole(tadpole) or not Support.isValid(pc) then return false end
    local ok, piloted = pcall(function() return tadpole:IsPiloted() end)
    if not ok or not piloted then return false end
    local controller = Support.safeProp(tadpole, "Controller")
    if not Support.isValid(controller) then
        local got, value = pcall(function() return tadpole:GetController() end)
        if got then controller = value end
    end
    return Support.isValid(controller) and controller:GetAddress() == pc:GetAddress()
end

function Sessions:findLocalTadpole()
    local pc = UEHelpers.GetPlayerController()
    if not Support.isValid(pc) then return nil, nil end
    local pawn = Support.safeProp(pc, "Pawn")
    if self:isTadpole(pawn) and self:isLocallyPilotedBy(pawn, pc) then return pawn, pc end
    if self.current and Support.isValid(self.current.tadpole) and self:isLocallyPilotedBy(self.current.tadpole, pc) then
        return self.current.tadpole, pc
    end
    return nil, pc
end

function Sessions:getOrCreate(address, tadpole, pc)
    local session = self.sessions[address]
    if session == nil then
        session = {
            address = address, tadpole = tadpole, playerController = pc,
            instances = {}, router = self.router, countsSignature = "",
        }
        self.sessions[address] = session
    end
    session.tadpole, session.playerController = tadpole, pc
    self.current = session
    return session
end

function Sessions:clearCurrent() self.current = nil end

function Sessions:sortedTypeIds(counts)
    local ids = {}
    for _, def in ipairs(self.registry:list()) do
        local count = tonumber(counts[def.id]) or 0
        if count > 0 then ids[#ids + 1] = def.id .. ":" .. tostring(count) end
    end
    return ids
end

return Sessions
