-- Framework-owned capacity (default 100%) and projectile-owned accumulation
-- model/rates. Projectiles never set capacity.
local Profile = { DEFAULT_CAPACITY = 100.0, MODELS = { perShot = true, perSecond = true } }

local function positiveFinite(value)
    return type(value) == "number" and value == value and value > 0 and value ~= math.huge
end

function Profile.normalize(raw, ownerId)
    if type(raw) ~= "table" then error(string.format("module %s thermal must be a table", tostring(ownerId))) end
    if raw.capacity ~= nil then
        error(string.format("module %s thermal.capacity is framework-owned and cannot be set by a projectile", tostring(ownerId)))
    end
    local model = raw.model
    if not Profile.MODELS[model] then error(string.format("module %s thermal.model must be perShot or perSecond", tostring(ownerId))) end
    local out = { model = model, coolPerSecond = raw.coolPerSecond }
    if not positiveFinite(out.coolPerSecond) then error(string.format("module %s thermal.coolPerSecond must be > 0", tostring(ownerId))) end
    if model == "perShot" then
        if raw.heatPerSecond ~= nil then error(string.format("module %s perShot cannot also declare heatPerSecond", tostring(ownerId))) end
        if not positiveFinite(raw.heatPerShot) then error(string.format("module %s perShot needs heatPerShot > 0", tostring(ownerId))) end
        out.heatPerShot = raw.heatPerShot
    else
        if raw.heatPerShot ~= nil then error(string.format("module %s perSecond cannot also declare heatPerShot", tostring(ownerId))) end
        if not positiveFinite(raw.heatPerSecond) then error(string.format("module %s perSecond needs heatPerSecond > 0", tostring(ownerId))) end
        out.heatPerSecond = raw.heatPerSecond
    end
    return out
end

return Profile
