-- Framework-owned virtual inventories (schema 1). One item = one occupied
-- weapon-slot cell. Logical cells map to stable physical slot keys; the panel
-- and Loadout only see cells whose placeholder item is currently present.
return {
    schema = 1,
    byHost = {
        scout_ray = {
            width = 4, height = 1,
            cells = {
                { id = "right_inner", slotKey = "scout_ray:right:inner", kind = "weapon_slot_placeholder", width = 1, height = 1 },
                { id = "right_outer", slotKey = "scout_ray:right:outer", kind = "weapon_slot_placeholder", width = 1, height = 1 },
                { id = "left_inner", slotKey = "scout_ray:left:inner", kind = "weapon_slot_placeholder", width = 1, height = 1 },
                { id = "left_outer", slotKey = "scout_ray:left:outer", kind = "weapon_slot_placeholder", width = 1, height = 1 },
            },
        },
        haul = {
            width = 2, height = 1,
            cells = {
                { id = "left", slotKey = "haul:left:outer", kind = "weapon_slot_placeholder", width = 1, height = 1 },
                { id = "right", slotKey = "haul:right:outer", kind = "weapon_slot_placeholder", width = 1, height = 1 },
            },
        },
    },
}
