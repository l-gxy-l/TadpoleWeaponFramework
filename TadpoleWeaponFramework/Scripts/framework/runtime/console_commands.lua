-- Debug and diagnostic console commands. Fire requests are queued here and
-- consumed by the main GameThread pump; no command touches world objects.
local ConsoleCommands = {}
ConsoleCommands.__index = ConsoleCommands

function ConsoleCommands.new(options)
    return setmetatable({
        registry = options.registry,
        router = options.router,
        sessions = options.sessions,
        weaponRuntime = options.weaponRuntime,
        thermalRuntime = options.thermalRuntime,
        damageService = options.damageService,
        loadoutRuntime = options.loadoutRuntime,
        getHost = options.getHost,
        getVersion = options.getVersion,
        requestPump = options.requestPump,
        log = options.log or function() end,
        serial = 0,
        handledSerial = 0,
        lastRequest = nil,
    }, ConsoleCommands)
end

function ConsoleCommands:statusText(session, now)
    local parts = {}
    for _, inst in ipairs(session.instances) do
        local held = inst.trigger:status(now)
        local state = ""
        if held then
            if held.kind == "auto" then state = string.format("[auto %.2fs]", held.heldSeconds)
            else state = string.format("[%.2f/%.2fs]", held.heldSeconds, held.requiredSeconds) end
        end
        local thermal = self.thermalRuntime:getState(inst, now)
        if thermal and (thermal.heat > 0.0 or thermal.firing) then
            state = state .. string.format("[heat %.2f/%.2f%% %s]", thermal.heat, thermal.capacity,
                thermal.locked and "locked" or (thermal.firing and "firing" or "cooling"))
        end
        parts[#parts + 1] = inst.id .. state
    end
    local selected = {}
    for _, channel in ipairs(self.router.channels) do
        local targets = self.router:resolve(channel.id, session.instances)
        if #targets > 0 then
            local names = {}
            for _, inst in ipairs(targets) do names[#names + 1] = inst.id end
            selected[#selected + 1] = channel.id .. "=" .. table.concat(names, "+")
        end
    end
    local activeHost = self.getHost()
    local host = activeHost and string.format("%s:%s", activeHost.id, activeHost.active and "active" or tostring(activeHost.reason or "inactive")) or "none"
    return string.format("v%s host=%s instances=[%s] channels=[%s]", self.getVersion(), host,
        #parts > 0 and table.concat(parts, ", ") or "none", #selected > 0 and table.concat(selected, "; ") or "none")
end

function ConsoleCommands:queue(kind, parameters)
    local channelId = parameters and parameters[1] or "right_primary"
    if self.router:getChannel(channelId) == nil then channelId = "right_primary" end
    self.serial = self.serial + 1
    self.lastRequest = { kind = kind, channelId = channelId, serial = self.serial }
    self.requestPump(0, true)
end

function ConsoleCommands:markHandled()
    self.handledSerial = self.serial
end

function ConsoleCommands:takePending()
    if self.serial == self.handledSerial then return nil end
    self.handledSerial = self.serial
    return self.lastRequest
end

function ConsoleCommands:register()
    local function register(name, callback)
        pcall(function() RegisterConsoleCommandGlobalHandler(name, callback) end)
    end
    register("TWF_Status", function()
        local session = self.sessions.current
        if session == nil then self.log(1, "no active pilot session"); return true end
        self.log(1, self:statusText(session, os.clock())); return true
    end)
    register("TWF_DumpModules", function()
        local definitions = self.registry:list()
        if #definitions == 0 then self.log(1, "no external projectile types registered") end
        for _, def in ipairs(definitions) do
            self.log(1, string.format("type %s chargeEffects=%s", def.id,
                type(def.chargeEffects) == "table" and table.concat(def.chargeEffects, ",") or "none"))
        end
        return true
    end)
    register("TWF_Damage", function()
        local d = self.damageService:describe()
        self.log(1, string.format("damage backend=%s available=%s publishes=%d published=%d failed=%d invalid=%d lastRequestId=%s lastError=%s publishedDamage=%.2f",
            tostring(d.backend), tostring(d.backendAvailable), d.publishes, d.published, d.failed, d.invalid,
            tostring(d.lastRequestId), tostring(d.lastError), d.publishedDamage))
        return true
    end)
    register("TWF_Install", function(_, parameters)
        local id = parameters and parameters[1]
        if id == nil or self.registry:get(id) == nil then self.log(1, "usage: TWF_Install <registered-type-id>"); return true end
        local count = self.loadoutRuntime:addVirtual(id)
        self.requestPump(0, true)
        self.log(1, "virtual extra module: " .. id .. " x" .. count); return true
    end)
    register("TWF_Uninstall", function(_, parameters)
        local id = parameters and parameters[1]
        self.loadoutRuntime:removeVirtual(id)
        self.requestPump(0, true)
        self.log(1, "virtual uninstall: " .. tostring(id or "none")); return true
    end)
    register("TWF_ClearVirtual", function()
        self.loadoutRuntime:clearVirtual()
        self.requestPump(0, true)
        self.log(1, "cleared virtual installs"); return true
    end)
    register("TWF_Fire", function(_, parameters) self:queue("fire", parameters); return true end)
end

return ConsoleCommands
