-- Host-keyed physical weapon slot catalog. No runtime projectile bindings live
-- here; see content/installations.lua.
return {
    order = { "tadpole", "scout_ray", "haul", "seafrog" },
    hosts = {
        tadpole = require("content.weapon_slots.tadpole"),
        scout_ray = require("content.weapon_slots.scout_ray"),
        haul = require("content.weapon_slots.haul"),
        seafrog = require("content.weapon_slots.seafrog"),
    },
}
