-- The feedback projectile is a vanilla projectile adapter. It supplies only
-- its native class/property names; launching, carrier-velocity addition and
-- travel-limit conversion are reused from framework.integration.vanilla_projectile.
local VanillaProjectile = require("framework.integration.vanilla_projectile")

local INHERITS_CARRIER_VELOCITY = true
local FEEDBACK_NATIVE_SPEC = {
    classPath = "/Game/Blueprints/Items/Tools/Resonator/BP_SonicBubbleProjectile.BP_SonicBubbleProjectile_C",
    speedProperty = "BubbleSpeed",
    rangeProperty = "BubbleRange",
    startMethod = "StartProjectile",
    inheritsCarrierVelocity = INHERITS_CARRIER_VELOCITY,
    applyMaxTravelMeters = true,
}

return {
    describeAimMotion = function(_context)
        return { inheritsCarrierVelocity = INHERITS_CARRIER_VELOCITY }
    end,
    fire = function(context)
        return VanillaProjectile.launch(FEEDBACK_NATIVE_SPEC, context)
    end,
}
