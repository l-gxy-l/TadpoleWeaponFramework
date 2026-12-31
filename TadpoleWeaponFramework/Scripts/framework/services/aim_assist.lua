-- Vehicle-weapon AutoAim consumer. Target discovery, camera/candidate polling,
-- visibility traces, ranking and per-slot reach all run in TWF's native
-- AimResolver. Lua only publishes the slot configuration and consumes the
-- resolver's changed target/direction states at fire time. There is no Lua
-- world-scan or visibility fallback.
local Support = require("framework.support")
local Geometry = require("framework.kernel.aim_geometry")

local AimAssist = {}
AimAssist.__index = AimAssist
AimAssist.MAX_DISTANCE_CM = Geometry.MAX_DISTANCE_CM
AimAssist.SLOT_HALF_ANGLE_RADIANS = Geometry.SLOT_HALF_ANGLE_RADIANS
AimAssist.SLOT_LIMITS = Geometry.SLOT_LIMITS

local function finite(v) return type(v) == "number" and v == v and math.abs(v) ~= math.huge end
local function clamp(v, lo, hi) return math.max(lo, math.min(hi, v)) end

function AimAssist:isEnabled() return self.enabled == true end

function AimAssist:_kismet()
    if Support.isValid(self.kismet) then return self.kismet end
    self.kismet = nil
    if type(StaticFindObject) ~= "function" then return nil end
    local ok, object = pcall(StaticFindObject, "/Script/Engine.Default__KismetSystemLibrary")
    if ok and Support.isValid(object) then self.kismet = object end
    return self.kismet
end

function AimAssist:_command(text)
    local pc = self.playerController
    local kismet = self:_kismet()
    if not Support.isValid(pc) or not kismet then
        if not self.nativeUnavailableLogged then
            self.nativeUnavailableLogged = true
            self.log(1, "native AimResolver command unavailable: pc=" .. tostring(Support.isValid(pc)) .. " kismet=" .. tostring(kismet ~= nil))
        end
        return false
    end
    local ok, problem = pcall(function() kismet:ExecuteConsoleCommand(pc, text, pc) end)
    if not ok then
        self.log(1, "native AimResolver command failed: " .. tostring(problem))
        return false
    end
    return true
end

function AimAssist:_pushEnabled()
    if not self.synced then return false end
    return self:_command("__TWF_Internal_AimSetEnabled " .. (self.enabled and "1" or "0"))
end

function AimAssist:setEnabled(value, _now)
    value = value == true
    if self.enabled == value then return true end
    self.enabled = value
    self:_pushEnabled()
    self.log(1, "aim assist " .. (value and "enabled" or "disabled"))
    return true
end

function AimAssist:toggle(now)
    self:setEnabled(not self.enabled, now)
    return self.enabled
end

function AimAssist:_installNativeCallback()
    _G.TWFNativeAimBatch = function(entries) return self:acceptNativeBatch(entries) end
end

-- Called when a pilot session starts or its bound loadout changes. This is a
-- configuration edge, not polling. The native resolver owns the poll loop.
function AimAssist:syncSession(session, pc, _now)
    self.nativeStates, self.previousTargets = {}, {}
    self.slotIndices, self.slotKeys = {}, {}
    if session == nil or not Support.isValid(pc) or not Support.isValid(session.tadpole) then
        return self:clearSession(pc)
    end

    self.playerController = pc
    self.synced = true
    self:_command("__TWF_Internal_AimReset")
    local halfAngle = clamp(tonumber(self.settings.AimAssistHalfAngleDegrees) or 1.0, 0.05, 15.0)
    self:_command(string.format("__TWF_Internal_AimSetContext %x %x %.9g %.9g",
        pc:GetAddress(), session.tadpole:GetAddress(), halfAngle, AimAssist.MAX_DISTANCE_CM))

    local seen, index = {}, 0
    for _, inst in ipairs(session.instances or {}) do
        local slotKey = inst.slotKey
        if type(slotKey) == "string" and not seen[slotKey] then
            seen[slotKey] = true
            index = index + 1
            local offset = inst.spawnOffset or {}
            local limit = AimAssist.SLOT_LIMITS[slotKey]
            local yaw = limit and tonumber(limit.maxYawDegrees) or 0.0
            local pitch = limit and tonumber(limit.maxPitchDegrees) or 0.0
            local cone = limit and 0.0 or math.deg(AimAssist.SLOT_HALF_ANGLE_RADIANS)
            self.slotIndices[slotKey], self.slotKeys[index] = index, slotKey
            self:_command(string.format("__TWF_Internal_AimAddSlot %d %s %.9g %.9g %.9g %.9g %.9g %.9g",
                index, slotKey, tonumber(offset.forward) or 0.0, tonumber(offset.right) or 0.0,
                tonumber(offset.up) or 0.0, yaw, pitch, cone))
        end
    end
    self:_pushEnabled()
    return index > 0
end

function AimAssist:clearSession(pc)
    local target = self.playerController or pc
    if self.synced and target and type(StaticFindObject) == "function" then
        local previous = self.playerController
        self.playerController = target
        self:_command("__TWF_Internal_AimReset")
        self.playerController = previous
    end
    self.synced = false
    self.playerController = nil
    self.nativeStates, self.previousTargets = {}, {}
    self.slotIndices, self.slotKeys = {}, {}
    return true
end

function AimAssist:acceptNativeBatch(entries)
    if type(entries) ~= "table" then return false end
    for _, entry in ipairs(entries) do
        local index = tonumber(entry.idx)
        if index and index >= 1 then
            local status, token = tonumber(entry.status), tonumber(entry.target)
            local dx, dy, dz = tonumber(entry.dx) or 0, tonumber(entry.dy) or 0, tonumber(entry.dz) or 0
            local state = nil
            local validDirection = finite(dx) and finite(dy) and finite(dz)
                and math.abs(dx) + math.abs(dy) + math.abs(dz) > 0.000001
            if status == 0 and token and token > 0 and validDirection then
                state = {
                    hasTarget=true, status=status,
                    targetToken=token, rank=tonumber(entry.rank) or 0,
                    dx=dx, dy=dy, dz=dz,
                    cx=tonumber(entry.cx) or 0, cy=tonumber(entry.cy) or 0, cz=tonumber(entry.cz) or 0,
                    vx=tonumber(entry.vx) or 0, vy=tonumber(entry.vy) or 0, vz=tonumber(entry.vz) or 0,
                    radius=tonumber(entry.radius) or 0, maxHealth=tonumber(entry.maxHealth),
                }
            elseif status == 4 then
                -- AutoAim enabled, no target. Published once on entry; direction
                -- is static neutral vehicle-forward and resolved at fire time.
                state = {
                    hasTarget=false, neutral=true, status=status,
                    dx=0, dy=0, dz=0, cx=0, cy=0, cz=0, vx=0, vy=0, vz=0,
                    radius=0, maxHealth=nil,
                    maxDistanceCm=AimAssist.MAX_DISTANCE_CM,
                }
            end
            self.nativeStates[index] = state
            local previous = self.previousTargets[index]
            local current = state and (state.hasTarget and state.targetToken or "neutral") or false
            if previous ~= current then
                self.previousTargets[index] = current
                local slotKey = self.slotKeys[index] or tostring(index)
                if state and state.hasTarget then
                    self.log(1, string.format("aim selected slot=%s target=0x%x rank=%d radius=%.1f maxHealth=%s [native]",
                        tostring(slotKey), state.targetToken, state.rank, state.radius or 0, tostring(state.maxHealth)))
                elseif state then
                    self.log(1, "aim default slot=" .. tostring(slotKey) .. " (neutral forward 120m static point) [native]")
                else
                    self.log(1, "aim cleared slot=" .. tostring(slotKey) .. " (forward)")
                end
            end
        end
    end
    return true
end

-- Called only by WeaponRuntime when this slot is actually about to fire.
-- This service publishes no projectile calculations: it returns only the
-- native target token, raw slot direction and target kinematics/fallback point.
-- Direct lead, compensation, guidance and beam direction consumption belong to
-- framework.integration.aim_motion and the projectile Provider.
function AimAssist:resolve(context)
    if not self.enabled or type(context) ~= "table" then return nil end
    local slotKey = context.weaponSlot and context.weaponSlot.key
        or (context.weaponInstance and context.weaponInstance.slotKey) or "unknown"
    local index = self.slotIndices[slotKey]
    local state = index and self.nativeStates[index] or nil
    if not state then return nil end
    return {
        hasTarget=state.hasTarget == true, status=state.status,
        neutral=state.neutral == true, maxDistanceCm=state.maxDistanceCm,
        direction={ X=state.dx, Y=state.dy, Z=state.dz },
        targetToken=state.targetToken,
        rank=state.rank, radius=state.radius, sizeKnown=(state.radius or 0) > 0,
        maxHealth=state.maxHealth,
        targetPosition={ X=state.cx, Y=state.cy, Z=state.cz },
        targetVelocity={ X=state.vx, Y=state.vy, Z=state.vz },
        aimPoint={ X=state.cx, Y=state.cy, Z=state.cz }, resolvedNatively=true,
    }
end

function AimAssist.new(options)
    options = options or {}
    local self = setmetatable({
        settings=options.settings or {}, log=options.log or function() end,
        enabled=false, synced=false, playerController=nil, kismet=nil,
        nativeStates={}, previousTargets={}, slotIndices={}, slotKeys={},
    }, AimAssist)
    self:_installNativeCallback()
    return self
end

return AimAssist
