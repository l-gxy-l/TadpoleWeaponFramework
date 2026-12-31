-- Configurable inner/outer slot layout for Tadpole chassis. Each chassis owns
-- a fresh table and supplies its calibrated muzzle points. No projectile
-- installations live here.
return function(options)
    options = options or {}
    local forwardOffset = tonumber(options and options.forwardOffset) or 0
    local rightForward = tonumber(options.rightForward) or 200 + forwardOffset
    local leftForward = tonumber(options.leftForward) or 150 + forwardOffset
    local rightInner = tonumber(options.rightInner) or 50
    local rightOuter = tonumber(options.rightOuter) or rightInner + 24
    local leftInner = tonumber(options.leftInner) or -50
    local leftOuter = tonumber(options.leftOuter) or leftInner - 24
    return {
        {
            id = "right", enabled = true, capacity = 2,
            anchor = { forward = rightForward, right = rightInner, up = 0 },
            hardpoints = {
                { id = "inner", offset = { forward = 0, right = 0, up = 0 } },
                { id = "outer", offset = { forward = 0, right = rightOuter - rightInner, up = 0 } },
            },
            hud = { maxTracks = 2, mode = "all" },
        },
        {
            id = "left", enabled = true, capacity = 2,
            anchor = { forward = leftForward, right = leftInner, up = 0 },
            hardpoints = {
                { id = "inner", offset = { forward = 0, right = 0, up = 0 } },
                { id = "outer", offset = { forward = 0, right = leftOuter - leftInner, up = 0 } },
            },
            hud = { maxTracks = 2, mode = "all" },
        },
    }
end
