-- Continuous native-mask crosshair arcs.
--
-- Each track has one static dark arc UImage and one white full-arc UImage
-- inside a clipping CanvasPanel. Lua only starts/stops by raw RenderOpacity
-- duration signaling; NativeArcMaskDriver in dlls/main.dll advances elapsed
-- time and moves the rectangular mask in its native Tick every frame.

local ArcHud = {}
ArcHud.__index = ArcHud

local VISIBILITY_HIDDEN = 2
local VISIBILITY_HIT_TEST_INVISIBLE = 3
local VISIBILITY_COLLAPSED = 1
local TILE = 704
local TRACK_NAMES = { [1] = "inner", [2] = "outer" }

local function isValid(object)
    if not object then return false end
    local ok, value = pcall(function() return object:IsValid() end)
    return ok and value == true
end

local function clamp(value, low, high) return math.max(low, math.min(high, value)) end

-- Negative raw clip opacity encodes cooling; positive >1.5 encodes heating
-- (2.0 = heating with zero slope, e.g. perShot heat held between shots).
local function thermalSignal(normalizedRate)
    local rate = tonumber(normalizedRate) or 0.0
    if rate > 0.0 then return 2.0 + rate end
    if rate < 0.0 then return rate - 1.0 end
    return 2.0
end

function ArcHud.new(options)
    return setmetatable({
        options = options or {}, widget = nil, canvas = nil,
        slots = { left = {}, right = {} }, textures = {}, importer = nil,
        creationFailed = false, lastSignature = nil, rootVisibility = nil, aimStatus = nil,
    }, ArcHud)
end

function ArcHud:_ensureAimStatus(playerController)
    if isValid(self.aimStatus) then return self.aimStatus end
    local textClass = StaticFindObject("/Script/UMG.TextBlock")
    if not textClass then return nil, "UMG TextBlock class unavailable" end
    local ok, result = pcall(function()
        local text = StaticConstructObject(textClass, self.widget, FName("ArcAimAssistStatus"))
        local slot = self.canvas:AddChildToCanvas(text)
        slot:SetAnchors({ Minimum = { X = 0.5, Y = 0.5 }, Maximum = { X = 0.5, Y = 0.5 } })
        slot:SetAlignment({ X = 0.0, Y = 0.0 }); slot:SetAutoSize(false)
        -- Centered below the right arc's lower endpoint. One size step below
        -- the native "Fold Scourtray" hint at the bottom of the cockpit.
        slot:SetPosition({ X = 220, Y = 164 })
        slot:SetSize({ X = 140, Y = 22 })
        slot:SetZOrder(260)
        if type(FindFirstOf) == "function" then
            local found, sample = pcall(FindFirstOf, "TextBlock")
            local font = found and sample and sample.Font or nil
            if type(font) == "table" and font.FontObject then
                pcall(function() text:SetFont({ FontObject = font.FontObject, Size = 11 }) end)
            end
        end
        pcall(function() text:SetJustification(1) end)
        text:SetText(FText("AutoAim: Off"))
        text:SetColorAndOpacity({ SpecifiedColor = { R = 0.72, G = 0.78, B = 0.82, A = 0.82 } })
        return text
    end)
    if not ok or not isValid(result) then return nil, tostring(result) end
    self.aimStatus = result
    return result
end

function ArcHud:_applyAimStatus(state)
    if state == nil then
        if isValid(self.aimStatus) then pcall(self.aimStatus.SetVisibility, self.aimStatus, VISIBILITY_COLLAPSED) end
        return true
    end
    local text, statusError = self:_ensureAimStatus(self._playerController)
    if not text then return false, statusError end
    local enabled = state.enabled == true
    local signature = enabled and "on" or "off"
    if self.aimStatusSignature ~= signature then
        self.aimStatusSignature = signature
        text:SetText(FText(enabled and "AutoAim: On" or "AutoAim: Off"))
        text:SetColorAndOpacity({ SpecifiedColor = enabled
            and { R = 1.0, G = 0.35, B = 0.12, A = 1.0 }
            or { R = 0.72, G = 0.78, B = 0.82, A = 0.82 } })
    end
    pcall(text.SetVisibility, text, VISIBILITY_HIT_TEST_INVISIBLE)
    return true
end

function ArcHud:_texture(playerController, side, index, kind)
    local key = side .. ":" .. tostring(index) .. ":" .. kind
    if isValid(self.textures[key]) then return self.textures[key] end
    local track = TRACK_NAMES[index]
    if not track then return nil, "no arc texture for track " .. tostring(index) end
    local suffix = kind == "mask" and "_mask.png" or "_f00.png"
    local dir = tostring(self.options.textureDirectory or "ue4ss/Mods/TadpoleWeaponFramework/Textures/HUD/Arc"):gsub("/+$", "")
    local path = string.format("%s/arc_%s_%s%s", dir, side, track, suffix)
    if not isValid(self.importer) and type(StaticFindObject) == "function" then
        local ok, value = pcall(StaticFindObject, "/Script/Engine.Default__KismetRenderingLibrary")
        if ok and isValid(value) then self.importer = value end
    end
    if not isValid(self.importer) then return nil, "KismetRenderingLibrary unavailable" end
    local ok, texture = pcall(function() return self.importer:ImportFileAsTexture2D(playerController, path) end)
    if not ok or not isValid(texture) then
        return nil, "unable to import arc texture " .. path .. ": " .. tostring(texture)
    end
    self.textures[key] = texture
    return texture
end

function ArcHud:_ensureCreated(playerController)
    if isValid(self.widget) then return true end
    if self.creationFailed then return false, self.creationError or "arc HUD creation failed" end
    if not isValid(playerController) then return false, "player controller unavailable" end
    local ok, err = pcall(function()
        local wbLib = StaticFindObject("/Script/UMG.Default__WidgetBlueprintLibrary")
        local root = wbLib:Create(playerController, StaticFindObject("/Script/UMG.UserWidget"), playerController)
        local canvas = StaticConstructObject(StaticFindObject("/Script/UMG.CanvasPanel"), root, FName("WeaponArcCanvas"))
        root.WidgetTree.RootWidget = canvas
        self.widget, self.canvas, self.slots = root, canvas, { left = {}, right = {} }
        self.lastSignature, self.rootVisibility = nil, VISIBILITY_HIT_TEST_INVISIBLE
        pcall(function() root:SetVisibility(VISIBILITY_HIT_TEST_INVISIBLE) end)
        root:AddToViewport(self.options.viewportZOrder or 120)
    end)
    if not ok then
        self.creationFailed, self.creationError = true, tostring(err)
        self.widget, self.canvas, self.slots = nil, nil, { left = {}, right = {} }
        return false, self.creationError
    end
    return true
end

function ArcHud:_ensureTrack(playerController, side, index)
    local existing = self.slots[side][index]
    if existing and isValid(existing.base) and isValid(existing.clipHost) then return existing end
    local baseTexture, baseError = self:_texture(playerController, side, index, "base")
    if not baseTexture then return nil, baseError end
    local maskTexture, maskError = self:_texture(playerController, side, index, "mask")
    if not maskTexture then return nil, maskError end
    local imageClass = StaticFindObject("/Script/UMG.Image")
    local canvasClass = StaticFindObject("/Script/UMG.CanvasPanel")

    local base = StaticConstructObject(imageClass, self.widget, FName(string.format("ArcBase_%s_t%d", side, index)))
    local baseSlot = self.canvas:AddChildToCanvas(base)
    baseSlot:SetAnchors({ Minimum = { X = 0.5, Y = 0.5 }, Maximum = { X = 0.5, Y = 0.5 } })
    baseSlot:SetAlignment({ X = 0.0, Y = 0.0 }); baseSlot:SetAutoSize(false)
    baseSlot:SetPosition({ X = -TILE * 0.5, Y = -TILE * 0.5 })
    baseSlot:SetSize({ X = TILE, Y = TILE }); baseSlot:SetZOrder(index * 100)
    base:SetBrushFromTexture(baseTexture, false)
    local opacity = self.options.opacity or 0.86
    base:SetColorAndOpacity({ R = 1.0, G = 1.0, B = 1.0, A = opacity })

    local clipHost = StaticConstructObject(canvasClass, self.widget, FName(string.format("ArcClip_%s_t%d", side, index)))
    local clipSlot = self.canvas:AddChildToCanvas(clipHost)
    clipSlot:SetAnchors({ Minimum = { X = 0.5, Y = 0.5 }, Maximum = { X = 0.5, Y = 0.5 } })
    clipSlot:SetAlignment({ X = 0.0, Y = 0.0 }); clipSlot:SetAutoSize(false)
    clipSlot:SetPosition({ X = -TILE * 0.5, Y = TILE * 0.5 }); clipSlot:SetSize({ X = TILE, Y = 0.0 })
    clipSlot:SetZOrder(index * 100 + 1)
    clipHost:SetClipping(1) -- EWidgetClipping::ClipToBounds

    local fill = StaticConstructObject(imageClass, clipHost, FName(string.format("ArcFill_%s_t%d", side, index)))
    local fillSlot = clipHost:AddChildToCanvas(fill)
    fillSlot:SetAnchors({ Minimum = { X = 0.0, Y = 0.0 }, Maximum = { X = 0.0, Y = 0.0 } })
    fillSlot:SetAlignment({ X = 0.0, Y = 0.0 }); fillSlot:SetAutoSize(false)
    fillSlot:SetPosition({ X = 0.0, Y = 0.0 }); fillSlot:SetSize({ X = TILE, Y = TILE })
    fill:SetBrushFromTexture(maskTexture, false)
    fill:SetVisibility(VISIBILITY_HIT_TEST_INVISIBLE)
    fill:SetRenderOpacity(opacity)
    fill.RenderOpacity = -1.0 -- raw native-driver signal, Slate keeps cached opacity
    base:SetVisibility(VISIBILITY_HIDDEN)
    clipHost:SetVisibility(VISIBILITY_HIDDEN)

    local track = {
        base = base, clipHost = clipHost, fill = fill, fillSlot = fillSlot,
        visible = false, opacity = opacity, target = -1.0,
    }
    self.slots[side][index] = track
    return track
end

function ArcHud:_setOpacity(track, opacity)
    track.opacity = opacity
    track.base:SetColorAndOpacity({ R = 1.0, G = 1.0, B = 1.0, A = opacity })
    track.fill:SetRenderOpacity(opacity)
    -- SetRenderOpacity overwrote UObject.RenderOpacity; restore raw protocol.
    track.fill.RenderOpacity = track.target
end

function ArcHud:_applyTrack(track, state)
    if not track then return true end
    local visible = state ~= nil and state.visible ~= false
    if track.visible ~= visible then
        track.visible = visible
        local vis = visible and VISIBILITY_HIT_TEST_INVISIBLE or VISIBILITY_HIDDEN
        pcall(track.base.SetVisibility, track.base, vis)
        pcall(track.clipHost.SetVisibility, track.clipHost, vis)
        if not visible then
            track.fill.RenderOpacity = -1.0
            track.target = -1.0
            track.clipHost.RenderOpacity = 1.0
            track.kind = nil
        end
    end
    if not visible then return true end
    if state.kind == "thermal" then
        local fraction = clamp(tonumber(state.value) or 0.0, 0.0, 1.0)
        track.kind = "thermal"
        track.target = fraction
        track.fill.RenderOpacity = fraction
        track.clipHost.RenderOpacity = thermalSignal(state.normalizedRate)
        local opacity = self.options.opacity or 0.86
        if track.opacity ~= opacity then self:_setOpacity(track, opacity) end
        return true
    end
    if track.kind == "thermal" then
        track.kind = nil
        track.clipHost.RenderOpacity = 1.0
    end
    local duration = clamp(tonumber(state.duration) or 1.0, 0.001, 60.0)
    -- Raw communication only: native driver starts elapsed=0 on this edge.
    track.fill.RenderOpacity = duration
    track.target = duration
    local opacity = self.options.opacity or 0.86
    if track.opacity ~= opacity then self:_setOpacity(track, opacity) end
    return true
end

function ArcHud:_applySlot(group, slotState)
    local tracks = slotState and (slotState.tracks or { slotState }) or {}
    local maxTracks = clamp(math.floor(tonumber(self.options.maxTracks) or 2), 1, 8)
    for index = 1, maxTracks do
        local ok, err = self:_applyTrack(group[index], tracks[index])
        if not ok then return false, err end
    end
    return true
end

function ArcHud:_deactivateAll()
    for _, side in ipairs({ "left", "right" }) do
        for _, track in pairs(self.slots[side]) do
            if track.fill then track.fill.RenderOpacity = -1.0; track.target = -1.0 end
            if track.clipHost then track.clipHost.RenderOpacity = 1.0 end
            track.kind = nil
        end
    end
end

function ArcHud:_stateSignature(states)
    local parts = { "o=" .. tostring(self.options.opacity or 0.86) }
    local maxTracks = clamp(math.floor(tonumber(self.options.maxTracks) or 2), 1, 8)
    for _, side in ipairs({ "left", "right" }) do
        local slotState = states and states[side] or nil
        local tracks = slotState and (slotState.tracks or { slotState }) or {}
        for index = 1, maxTracks do
            local state = tracks[index]
            if state ~= nil and state.visible ~= false and state.kind == "thermal" then
                parts[#parts + 1] = string.format("%s%d:t%.9f:%.9f:%s", side, index, clamp(tonumber(state.value) or 0, 0, 1),
                    thermalSignal(state.normalizedRate), state.ready and "r" or "n")
            else
                parts[#parts + 1] = side .. index .. ((state and state.visible ~= false) and ":v" or ":h")
            end
        end
    end
    parts[#parts + 1] = "aim=" .. (states and type(states.aimAssist) == "table"
        and (states.aimAssist.enabled == true and "on" or "off") or "none")
    return table.concat(parts, "|")
end

function ArcHud:update(playerController, states)
    local enabled = self.options.enabled == true
    if states and states.slot and not states.right and not states.left then states = { [states.slot] = states } end
    local aimState = states and type(states.aimAssist) == "table" and states.aimAssist or nil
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
    local created, err = self:_ensureCreated(playerController)
    if not created then return false, err end
    self._playerController = playerController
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
                local _, trackError = self:_ensureTrack(playerController, side, index)
                if trackError then return false, trackError end
            end
        end
    end
    local signature = self:_stateSignature(states)
    if signature == self.lastSignature then return true end
    self.lastSignature = signature
    -- AutoAim follows the visible arcs on either side and during any preset or
    -- weapon switch. It appears only while at least one arc track is actually
    -- visible and hides together with the tracks.
    local anyVisible = false
    for _, side in ipairs({ "left", "right" }) do
        local sideState = states and states[side]
        local sideTracks = sideState and (sideState.tracks or { sideState }) or {}
        for index = 1, maxTracks do
            local trackState = sideTracks[index]
            if trackState ~= nil and trackState.visible ~= false then anyVisible = true; break end
        end
        if anyVisible then break end
    end
    local aimOk, aimError = self:_applyAimStatus(anyVisible and aimState or nil)
    if not aimOk then return false, aimError end
    local okr, er = self:_applySlot(self.slots.right, states and states.right or nil); if not okr then return false, er end
    local okl, el = self:_applySlot(self.slots.left, states and states.left or nil); if not okl then return false, el end
    return true
end

return ArcHud
