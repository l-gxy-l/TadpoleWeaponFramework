-- Direct-fire lead math and vehicle slot layout constants. Native AimResolver
-- owns all target acquisition, cone/visibility filtering and per-slot reach;
-- this module only iterates a fixed-speed intercept for a projectile.
local Launch = require("framework.kernel.launch")
local Geometry = {
    MAX_DISTANCE_CM = 12000.0,
    SLOT_HALF_ANGLE_RADIANS = math.rad(45.0),
    SLOT_LIMITS = {
        ["scout_ray:right:outer"] = { maxYawDegrees=75.0, maxPitchDegrees=45.0 },
        ["scout_ray:left:outer"] = { maxYawDegrees=75.0, maxPitchDegrees=45.0 },
    },
}

local function finite(v) return type(v) == "number" and v == v and math.abs(v) ~= math.huge end
local function dot(a, b) return a.X*b.X + a.Y*b.Y + a.Z*b.Z end
local function length(a) return math.sqrt(dot(a,a)) end
local function normalize(a)
    local l = length(a)
    if not finite(l) or l <= 0.000001 then return nil end
    return { X=a.X/l, Y=a.Y/l, Z=a.Z/l }
end
local function vec(value)
    if value == nil then return nil end
    local ok, x, y, z = pcall(function()
        return tonumber(value.X or value.x), tonumber(value.Y or value.y), tonumber(value.Z or value.z)
    end)
    if not ok or not (finite(x) and finite(y) and finite(z)) then return nil end
    return { X=x, Y=y, Z=z }
end

function Geometry.interceptDirection(muzzle, targetPosition, targetVelocity, baseSpeed, externalVelocity, maxTime)
    local m, p = vec(muzzle), vec(targetPosition)
    local v = vec(targetVelocity) or { X=0, Y=0, Z=0 }
    if not m or not p or not finite(baseSpeed) or baseSpeed <= 0 then return nil end
    local direction = normalize({X=p.X-m.X,Y=p.Y-m.Y,Z=p.Z-m.Z})
    if not direction then return nil end
    local time = 0.0
    local solved, aimPoint = nil, p
    for _=1,6 do
        solved = Launch.solveAimVelocity(baseSpeed, direction, externalVelocity)
        if not solved then return nil end
        aimPoint = { X=p.X+v.X*time, Y=p.Y+v.Y*time, Z=p.Z+v.Z*time }
        local toTarget = {X=aimPoint.X-m.X,Y=aimPoint.Y-m.Y,Z=aimPoint.Z-m.Z}
        local distance = length(toTarget)
        local nextTime = distance / solved.finalSpeed
        if not finite(nextTime) or nextTime < 0 or (maxTime and nextTime > maxTime) then return nil end
        local nextDirection = normalize(toTarget)
        if not nextDirection then return nil end
        if math.abs(nextTime-time) <= 0.00005 then return nextDirection, nextTime, aimPoint, solved end
        time, direction = nextTime, nextDirection
    end
    return direction, time, aimPoint, solved
end

return Geometry
