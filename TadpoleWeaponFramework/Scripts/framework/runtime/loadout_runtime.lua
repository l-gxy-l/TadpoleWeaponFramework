-- Loadout refresh coordinator. Owns only virtual test counts and derives the
-- active session's instances from native slot inventories or fallback counts.
local Loadout = require("framework.kernel.loadout")

local LoadoutRuntime = {}
LoadoutRuntime.__index = LoadoutRuntime

function LoadoutRuntime.new(options)
    return setmetatable({
        projectileModules = options.projectileModules,
        registry = options.registry,
        chargeEffects = options.chargeEffects,
        installations = options.installations,
        sessions = options.sessions,
        weaponRuntime = options.weaponRuntime,
        aimAssist = options.aimAssist,
        weaponInventoryProbe = options.weaponInventoryProbe,
        slotPanel = options.slotPanel,
        getSlotCatalog = options.getSlotCatalog,
        log = options.log or function() end,
        virtualCounts = {},
    }, LoadoutRuntime)
end

function LoadoutRuntime:usesNativeInventory(session)
    -- Host-agnostic: any host whose native inventory is exposed as independent
    -- per-slot inventories uses the exact slot-binding path.
    return session ~= nil and self.weaponInventoryProbe:hasBoundHost()
        and self.weaponInventoryProbe:isSlotBankBound()
end

function LoadoutRuntime:addVirtual(id)
    self.virtualCounts[id] = (self.virtualCounts[id] or 0) + 1
    return self.virtualCounts[id]
end

function LoadoutRuntime:removeVirtual(id)
    if not id or not self.virtualCounts[id] then return end
    self.virtualCounts[id] = math.max(0, self.virtualCounts[id] - 1)
    if self.virtualCounts[id] == 0 then self.virtualCounts[id] = nil end
end

function LoadoutRuntime:clearVirtual()
    self.virtualCounts = {}
end

function LoadoutRuntime:rebuild(session, now, force)
    if not force then return end
    local effective, boundSlots = nil, nil
    if self:usesNativeInventory(session) then
        -- Each native slot binds its Provider to the exact physical slot that
        -- contains that module. Actual slot inventories, not registration
        -- placeholders or fixed installation declarations, decide quantity.
        boundSlots = self.projectileModules:slotBindingsFromItems(self.weaponInventoryProbe:slotItemSnapshot())
    else
        effective = {}
        local installed = self.projectileModules:counts()
        for id, count in pairs(installed) do effective[id] = count end
        for id, count in pairs(self.virtualCounts) do effective[id] = (effective[id] or 0) + count end
    end
    local signatureParts = {}
    if boundSlots then
        for _, slotKey in ipairs(self.weaponInventoryProbe:slotKeys()) do
            local bound = boundSlots[slotKey]
            if bound then signatureParts[#signatureParts + 1] = slotKey .. "=" .. bound.providerId end
        end
    else
        signatureParts = self.sessions:sortedTypeIds(effective)
    end
    local catalog = self.getSlotCatalog()
    local signature = tostring(session.hostId or "") .. "|" .. tostring(catalog.signature or "") .. "|"
        .. table.concat(signatureParts, ",")
    if signature ~= session.countsSignature then
        self.weaponRuntime:cancelAllHolds(session, "loadout_changed", session.tadpole, session.playerController, now)
        self.weaponRuntime:detachAll(session, "loadout_changed")
        session.countsSignature = signature
        local hostInstallations = self.installations[session.hostId] or {}
        if boundSlots then
            session.instances = Loadout.buildSlotBindings(catalog.mounts, self.registry, boundSlots,
                self.chargeEffects, hostInstallations, session.hostId)
        else
            session.instances = Loadout.build(catalog.mounts, self.registry, effective, self.chargeEffects,
                hostInstallations, session.hostId)
        end
        local ids = {}
        for _, inst in ipairs(session.instances) do ids[#ids + 1] = inst.id end
        self.aimAssist:syncSession(session, session.playerController, now)
        self.log(1, "loadout changed: [" .. table.concat(ids, ", ") .. "]")
        return true
    end
    return false
end

-- Native inventory add/remove hooks already run on the GameThread. In the
-- PDA inventory screen, the delayed requestPump callback did not run in the
-- tested UE4SS build, so queueing here leaves the Loadout stale until the next
-- pilot session. Rebuild only the affected data directly.
function LoadoutRuntime:refreshNativeInventory()
    local session = self.sessions.current
    if not self:usesNativeInventory(session) then return false end
    local changed = false
    local ok, problem = xpcall(function()
        changed = self:rebuild(session, os.clock(), true) == true
        if changed and self.slotPanel.opened then self.slotPanel:_render(session, session.playerController) end
    end, debug.traceback)
    if not ok then
        self.log(1, "native inventory loadout refresh failed: " .. tostring(problem))
        return false
    end
    return true
end

return LoadoutRuntime
