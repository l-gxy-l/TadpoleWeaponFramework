-- Pure framework-owned per-chassis slot-cell inventory. No UObject access.
-- Occupied cells determine the active slot catalog used by panel and Loadout.
local ChassisSlotInventory = {}
ChassisSlotInventory.__index = ChassisSlotInventory

local function copyCell(cell)
    return { id = cell.id, slotKey = cell.slotKey, kind = cell.kind or "weapon_slot_placeholder",
        width = tonumber(cell.width) or 1, height = tonumber(cell.height) or 1 }
end

local function copyRow(row)
    local copy = {}
    for key, value in pairs(row) do copy[key] = value end
    return copy
end

local function emptyView(hostId)
    return { hostId = hostId, rows = {}, mounts = {}, byKey = {}, bySide = {}, signature = hostId .. ":" }
end

function ChassisSlotInventory.new(declarations)
    local self = setmetatable({ templates = {}, active = {}, shapes = {} }, ChassisSlotInventory)
    local byHost = type(declarations) == "table" and declarations.byHost or {}
    for hostId, profile in pairs(byHost) do
        local templates, seen, active = {}, {}, {}
        for _, cell in ipairs(type(profile) == "table" and profile.cells or {}) do
            if type(cell) == "table" and type(cell.id) == "string" and cell.id ~= ""
                and type(cell.slotKey) == "string" and cell.slotKey ~= "" and not seen[cell.id] and not seen[cell.slotKey] then
                local item = copyCell(cell)
                seen[cell.id], seen[cell.slotKey] = true, true
                templates[#templates + 1] = item
                active[#active + 1] = copyCell(item)
            end
        end
        local width = type(profile) == "table" and tonumber(profile.width) or #templates
        local height = type(profile) == "table" and tonumber(profile.height) or 1
        self.templates[hostId], self.active[hostId] = templates, active
        self.shapes[hostId] = { width = width, height = height }
    end
    return self
end

function ChassisSlotInventory:list(hostId)
    local result = {}
    for _, cell in ipairs(self.active[hostId] or {}) do result[#result + 1] = copyCell(cell) end
    return result
end

function ChassisSlotInventory:count(hostId) return #(self.active[hostId] or {}) end
function ChassisSlotInventory:shape(hostId)
    local shape = self.shapes[hostId] or { width = 0, height = 1 }
    return { width = shape.width, height = shape.height }
end
function ChassisSlotInventory:snapshot(hostId)
    return { hostId = hostId, shape = self:shape(hostId), items = self:list(hostId) }
end

function ChassisSlotInventory:_index(hostId, id)
    for index, cell in ipairs(self.active[hostId] or {}) do if cell.id == id then return index end end
    return nil
end

function ChassisSlotInventory:setOccupied(hostId, id, occupied)
    local template, templateIndex
    for index, cell in ipairs(self.templates[hostId] or {}) do
        if cell.id == id then template, templateIndex = cell, index; break end
    end
    if template == nil then return false, "unknown_slot_cell" end
    local active = self.active[hostId]
    local existing = self:_index(hostId, id)
    if occupied == true then
        if existing then return false, "already_occupied" end
        local insertAt = #active + 1
        for index, cell in ipairs(self.templates[hostId]) do
            if index > templateIndex then
                local later = self:_index(hostId, cell.id)
                if later then insertAt = later; break end
            end
        end
        table.insert(active, insertAt, copyCell(template))
    else
        if not existing then return false, "already_empty" end
        table.remove(active, existing)
    end
    if self.onChanged then pcall(self.onChanged, hostId, id, occupied == true) end
    return true
end

-- Build the active catalog in inventory order. The physical catalog remains
-- the geometry/template authority; inventory only decides which cells exist.
function ChassisSlotInventory:catalogFor(slotCatalog, hostId)
    local physical = slotCatalog and slotCatalog:forHost(hostId) or nil
    local cells = self:list(hostId)
    if physical == nil or #cells == 0 then return emptyView(hostId) end
    local mounts, mountById, rows, byKey, bySide, sideOrdinal = {}, {}, {}, {}, {}, {}
    for _, cell in ipairs(cells) do
        local source = physical.byKey[cell.slotKey]
        if source and source.mountEnabled then
            local mount = mountById[source.mountId]
            if mount == nil then
                mount = {}
                for key, value in pairs(source.mount) do if key ~= "hardpoints" then mount[key] = value end end
                mount.hardpoints = {}
                mountById[source.mountId] = mount
                mounts[#mounts + 1] = mount
            end
            local hardpoint = copyRow(source.hardpoint)
            hardpoint.trackIndex = source.index
            mount.hardpoints[#mount.hardpoints + 1] = hardpoint
            local sideIndex = (sideOrdinal[source.side] or 0) + 1
            sideOrdinal[source.side] = sideIndex
            local row = copyRow(source)
            row.index, row.panelIndex = source.index, sideIndex
            row.inventoryCellId, row.inventoryItemKind = cell.id, cell.kind
            row.mount, row.hardpoint = mount, hardpoint
            rows[#rows + 1], byKey[row.key] = row, row
            local side = bySide[row.side]; if side == nil then side = {}; bySide[row.side] = side end
            side[#side + 1] = row
        end
    end
    local signature = {}
    for _, cell in ipairs(cells) do signature[#signature + 1] = cell.id .. "@" .. cell.slotKey end
    return { hostId = hostId, rows = rows, mounts = mounts, byKey = byKey, bySide = bySide,
        signature = hostId .. ":" .. table.concat(signature, "|") }
end

return ChassisSlotInventory
