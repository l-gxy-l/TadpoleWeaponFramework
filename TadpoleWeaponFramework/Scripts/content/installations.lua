-- Runtime installations bind a projectile/provider to a host's physical slot.
-- They are separate from content.weapon_slots.lua so a chassis layout can stay fixed
-- while installed weapons change with inventory/progression/modules.
local function feedbackOnRight(hardpoint)
    return {
        { mount = "right", hardpoint = hardpoint, weapon = "feedback_resonator",
          chargeEffect = "feedback_resonator.charge", enabled = true },
        -- The other right hardpoint is reserved for a different projectile/provider.
    }
end

return {
    order = { "scout_ray", "haul", "tadpole", "seafrog" },
    byHost = {
        -- Same physical layout, deliberately different installation slots for testing.
        scout_ray = feedbackOnRight("inner"), -- Scout Ray: right slot 1
        haul = feedbackOnRight("outer"),      -- Haul: right slot 2
        tadpole = {},
        seafrog = {},
    },
}
