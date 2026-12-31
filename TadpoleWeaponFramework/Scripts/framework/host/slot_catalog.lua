-- Physical slot catalog grouped by vehicle/chassis host.
-- Slot declarations contain geometry and capabilities only; runtime projectile
-- installations live in Scripts/content/installations.lua.
local SlotCatalog = {}
SlotCatalog.__index = SlotCatalog

local function makeView(hostId, rows, mounts)
    local view = { hostId = hostId, rows = rows, mounts = mounts, byKey = {}, bySide = {} }
    for _, row in ipairs(rows) do
        view.byKey[row.key] = row
        local side = view.bySide[row.side]
        if side == nil then side = {}; view.bySide[row.side] = side end
        side[#side + 1] = row
    end
    return view
end

function SlotCatalog.new(declaration)
    declaration = declaration or {}
    local hosts = declaration.hosts or declaration
    local order = declaration.order or {}
    local ordered, seen = {}, {}
    for _, hostId in ipairs(order) do
        if type(hostId) == "string" and not seen[hostId] then seen[hostId] = true; ordered[#ordered + 1] = hostId end
    end
    local remaining = {}
    for hostId in pairs(hosts) do if not seen[hostId] then remaining[#remaining + 1] = hostId end end
    table.sort(remaining)
    for _, hostId in ipairs(remaining) do ordered[#ordered + 1] = hostId end

    local self = setmetatable({ order = ordered, hosts = {}, rows = {}, byKey = {}, byHost = {} }, SlotCatalog)
    for _, hostId in ipairs(ordered) do
        local mounts = type(hosts[hostId]) == "table" and hosts[hostId] or {}
        local rows = {}
        for _, mount in ipairs(mounts) do
            if type(mount) == "table" and type(mount.id) == "string" then
                for index, hardpoint in ipairs(mount.hardpoints or {}) do
                    local row = {
                        key = tostring(hostId) .. ":" .. tostring(mount.id) .. ":" .. tostring(hardpoint.id),
                        hostId = hostId,
                        side = mount.id,
                        mountId = mount.id,
                        index = index,
                        hardpointId = hardpoint.id,
                        displayName = hardpoint.displayName,
                        mount = mount,
                        hardpoint = hardpoint,
                        mountEnabled = mount.enabled == true,
                    }
                    rows[#rows + 1] = row
                    self.byKey[row.key] = row
                end
            end
        end
        local view = makeView(hostId, rows, mounts)
        self.hosts[hostId], self.byHost[hostId] = view, view
        for _, row in ipairs(rows) do self.rows[#self.rows + 1] = row end
    end
    return self
end

function SlotCatalog:forHost(hostId)
    return self.byHost[hostId] or makeView(hostId or "", {}, {})
end

return SlotCatalog
