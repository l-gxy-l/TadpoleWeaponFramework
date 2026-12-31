-- Built-in adapter to an existing vanilla projectile. All game-specific launch
-- wiring lives in provider.lua / framework.integration.vanilla_projectile.
return {
    contractVersion = 2,
    projectileKind = "vanilla",
    id = "feedback_resonator",
    displayName = "反馈共振弹（原版弹丸）",
    chargeEffects = { "feedback_resonator.charge" },
    sounds = {
        chargeLoop = "feedback_resonator.charge_loop",
        fire = "feedback_resonator.fire",
    },
    provider = require("content.projectiles.feedback_resonator.provider"),
}
