-- Horizontal native UProgressBar weapon HUD.
--
-- Each active weapon track is one native ProgressBar under the shared widget
-- root. Lua only signals start(duration)/stop through raw fields (no Slate
-- invalidation and no per-segment wakeups). Native C++ owns elapsed time and
-- drives SetPercent/SetFillColor every frame, like the Seafrog heat bar.

local Layout = require("ui.hud.layout")

local BarHud = {}
BarHud.__index = BarHud

local VISIBILITY_HIDDEN = 2
local VISIBILITY_HIT_TEST_INVISIBLE = 3
local VISIBILITY_COLLAPSED = 1

local function isValid(object)
    if not object then return false end
    local ok, value = pcall(function() return object:IsValid() end)
    return ok and value == true
end

local function clamp(value, low, high)
    return math.max(low, math.min(high, value))
end

local function thermalSignal(normalizedRate)
    local rate = tonumber(normalizedRate) or 0.0
    if rate > 0.0 then return 2.0 + rate end
    if rate < 0.0 then return rate - 1.0 end
    return 2.0
end

function BarHud.new(options)
    options = options or {}
    return setmetatable({
        options = options, widget = nil, canvas = nil,
        bars = { left = {}, right = {} },
        creationFailed = false, lastSignature = nil, rootVisibility = nil,
    }, BarHud)
end

function BarHud:_rect(side, index)
    local width = clamp(tonumber(self.options.barWidth) or 128, 32, 512)
    local height = clamp(tonumber(self.options.barHeight) or 10, 4, 64)
    local gap = tonumber(self.options.sideGap) or 180
    local topAboveLine = tonumber(self.options.topAboveCrosshair) or 64
    local rowSpacing = tonumber(self.options.rowSpacing) or 18
    local x = side == "right" and gap or (-gap - width)
    local y = -topAboveLine + ((tonumber(index) or 1) - 1) * rowSpacing
    return { x = x, y = y, width = width, height = height }
end

function BarHud:_ensureCreated(playerController)
    if isValid(self.widget) then return true end
    if self.creationFailed then return false, self.creationError or "bar HUD creation previously failed" end
    if not isValid(playerController) then return false, "player controller unavailable" end
    local ok, err = pcall(function()
        local wbLib = StaticFindObject("/Script/UMG.Default__WidgetBlueprintLibrary")
        local userWidgetClass = StaticFindObject("/Script/UMG.UserWidget")
        local canvasClass = StaticFindObject("/Script/UMG.CanvasPanel")
        local root = wbLib:Create(playerController, userWidgetClass, playerController)
        local canvas = StaticConstructObject(canvasClass, root, FName("WeaponBarCanvas"))
        root.WidgetTree.RootWidget = canvas
        self.widget, self.canvas, self.bars = root, canvas, { left = {}, right = {} }
        self.lastSignature, self.rootVisibility = nil, VISIBILITY_HIT_TEST_INVISIBLE
        pcall(function() root:SetVisibility(VISIBILITY_HIT_TEST_INVISIBLE) end)
        root:AddToViewport(self.options.viewportZOrder or 120)
    end)
    if not ok then
        self.creationFailed, self.creationError = true, tostring(err)
        self.widget, self.canvas, self.bars = nil, nil, { left = {}, right = {} }
        return false, self.creationError
    end
    return true
end

function BarHud:_ensureBar(playerController, side, index)
    local group = self.bars[side]
    local existing = group[index]
    if existing and isValid(existing.bar) then return existing end
    local class = StaticFindObject("/Script/UMG.ProgressBar")
    if not isValid(class) then return nil, "native UProgressBar class unavailable" end
    local bar = StaticConstructObject(class, self.widget, FName(string.format("WeaponBar_%s_t%d", side, index)))
    local slot = self.canvas:AddChildToCanvas(bar)
    local rect = self:_rect(side, index)
    slot:SetAnchors({ Minimum = { X = 0.5, Y = 0.5 }, Maximum = { X = 0.5, Y = 0.5 } })
    slot:SetAlignment({ X = 0.0, Y = 0.0 })
    slot:SetAutoSize(false)
    slot:SetPosition({ X = rect.x, Y = rect.y })
    slot:SetSize({ X = rect.width, Y = rect.height })
    slot:SetZOrder(100 + index)
    pcall(function() bar.BarFillType = 0 end) -- EProgressBarFillType::LeftToRight
    pcall(function() bar.BarFillStyle = 0 end) -- EProgressBarFillStyle::Mask
    -- Raw communication field for NativeProgressBarDriver: negative means
    -- inactive; a positive value is the required charge duration in seconds.
    bar.Percent = -1.0
    bar:SetRenderOpacity(self.options.opacity or 0.86)
    bar:SetVisibility(VISIBILITY_HIDDEN)
    local track = {
        bar = bar, slot = slot, visible = false, percent = -1.0,
        ready = false, opacity = self.options.opacity or 0.86,
        side = side, index = index, rect = rect,
    }
    group[index] = track
    return track
end

function BarHud:_applyBar(track, state)
    if not track then return true end
    local visible = state ~= nil and state.visible ~= false
    if track.visible ~= visible then
        track.visible = visible
        pcall(track.bar.SetVisibility, track.bar, visible and VISIBILITY_HIT_TEST_INVISIBLE or VISIBILITY_HIDDEN)
    end
    if not visible then
        track.bar.Percent = -1.0
        if track.bar then track.bar.RenderOpacity = track.opacity end
        track.percent, track.ready = -1.0, false
        track.kind = nil
        return true
    end

    if state.kind == "thermal" then
        local fraction = clamp(tonumber(state.value) or 0.0, 0.0, 1.0)
        local opacity = self.options.opacity or 0.86
        if track.opacity ~= opacity then
            track.opacity = opacity
            pcall(track.bar.SetRenderOpacity, track.bar, opacity)
        end
        track.kind = "thermal"
        track.bar.Percent = fraction
        -- Direct raw second channel; Slate's cached opacity is unchanged.
        track.bar.RenderOpacity = thermalSignal(state.normalizedRate)
        track.percent, track.ready = fraction, state.ready == true
        return true
    end
    if track.kind == "thermal" then track.kind = nil end
    local opacity = self.options.opacity or 0.86
    -- Direct raw float field only. C++ starts its own elapsed clock on the next
    -- native Tick and continuously drives the ProgressBar until we write -1.
    local duration = clamp(tonumber(state.duration) or tonumber(state.requiredSeconds) or 1.0, 0.001, 60.0)
    track.bar.Percent = duration
    track.bar.RenderOpacity = opacity
    track.percent, track.ready = duration, state.ready == true
    if track.opacity ~= opacity then
        track.opacity = opacity
        pcall(track.bar.SetRenderOpacity, track.bar, opacity)
    end
    return true
end

function BarHud:_applySlot(group, slotState)
    local tracks = slotState and (slotState.tracks or { slotState }) or {}
    local maxTracks = clamp(math.floor(tonumber(self.options.maxTracks) or 2), 1, 8)
    for index = 1, maxTracks do
        local ok, err = self:_applyBar(group[index], tracks[index])
        if not ok then return false, err end
    end
    return true
end

function BarHud:_deactivateAll()
    for _, side in ipairs({ "left", "right" }) do
        for _, track in pairs(self.bars[side]) do
            if track.bar then
                track.bar.Percent = -1.0
                track.bar.RenderOpacity = track.opacity
                track.percent, track.ready = -1.0, false
                track.kind = nil
            end
        end
    end
end

function BarHud:_stateSignature(states, enabled)
    if not enabled then return "disabled" end
    local parts = { "opacity=" .. tostring(self.options.opacity or 0.86) }
    local maxTracks = clamp(math.floor(tonumber(self.options.maxTracks) or 2), 1, 8)
    for _, side in ipairs({ "left", "right" }) do
        local slotState = states and states[side] or nil
        local tracks = slotState and (slotState.tracks or { slotState }) or {}
        for index = 1, maxTracks do
            local state = tracks[index]
            if state == nil or state.visible == false then
                parts[#parts + 1] = side .. index .. ":hidden"
            elseif state.kind == "thermal" then
                parts[#parts + 1] = string.format("%s%d:t%.9f:%.9f:%s", side, index,
                    clamp(tonumber(state.value) or 0, 0, 1), thermalSignal(state.normalizedRate), state.ready and "r" or "n")
            else
                local ready = state.ready == true
                local filled = Layout.displayedFilled(tonumber(state.value) or 0,
                    Layout.segmentCount(self.options), ready, self.options.progressStepSegments)
                parts[#parts + 1] = side .. index .. ":" .. tostring(filled) .. (ready and "r" or "f")
            end
        end
    end
    return table.concat(parts, "|")
end

function BarHud:update(playerController, states)
    local enabled = self.options.enabled == true
    if states and states.slot and not states.right and not states.left then states = { [states.slot] = states } end
    local hasState = states ~= nil and (states.right ~= nil or states.left ~= nil)
    if not enabled or not hasState then
        self:_deactivateAll()
        if isValid(self.widget) and self.rootVisibility ~= VISIBILITY_COLLAPSED then
            pcall(self.widget.SetVisibility, self.widget, VISIBILITY_COLLAPSED)
            self.rootVisibility = VISIBILITY_COLLAPSED
        end
        self.lastSignature = "collapsed"
        return true
    end
    local created, creationError = self:_ensureCreated(playerController)
    if not created then return false, creationError end
    if not isValid(self.widget) then self.widget = nil; return false, "bar HUD became invalid" end
    if self.rootVisibility ~= VISIBILITY_HIT_TEST_INVISIBLE then
        pcall(self.widget.SetVisibility, self.widget, VISIBILITY_HIT_TEST_INVISIBLE)
        self.rootVisibility = VISIBILITY_HIT_TEST_INVISIBLE
    end
    local maxTracks = clamp(math.floor(tonumber(self.options.maxTracks) or 2), 1, 8)
    for _, side in ipairs({ "left", "right" }) do
        local slotState = states and states[side] or nil
        local tracks = slotState and (slotState.tracks or { slotState }) or {}
        for index = 1, maxTracks do
            local state = tracks[index]
            if state ~= nil and state.visible ~= false then
                local _, err = self:_ensureBar(playerController, side, index)
                if err then return false, err end
            end
        end
    end
    local signature = self:_stateSignature(states, true)
    if signature == self.lastSignature then return true end
    self.lastSignature = signature
    local okRight, rightError = self:_applySlot(self.bars.right, states and states.right or nil)
    if not okRight then return false, rightError end
    local okLeft, leftError = self:_applySlot(self.bars.left, states and states.left or nil)
    if not okLeft then return false, leftError end
    return true
end

return BarHud
