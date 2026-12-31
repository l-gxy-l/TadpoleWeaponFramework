-- Registry of charge-effect modules. Projectiles declare allowed effect IDs;
-- Runtime installations attach one concrete effect to each installed instance.
return {
    ["feedback_resonator.charge"] = require("content.charge_effects.feedback_resonator"),
}
