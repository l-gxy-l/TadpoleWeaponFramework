-- Reusable low-level canvas builder for small code-authored UMG screens.
-- It owns object construction, viewport-centre slots, text styling and texture
-- loading. Higher-level views own their component tree and state mapping.
local Canvas = {}
Canvas.__index = Canvas

local WHITE = { R = 1, G = 1, B = 1, A = 1 }

local function valid(object)
    if not object then return false end
    local ok, value = pcall(function() return object:IsValid() end)
    return ok and value == true
end

local function rgba(color, alpha)
    color = color or WHITE
    return { R = color.R or 1, G = color.G or 1, B = color.B or 1, A = alpha or color.A or 1 }
end

function Canvas.new(playerController, options)
    local self = setmetatable(options or {}, Canvas)
    self.playerController = playerController
    self.textures = {}
    self.font = nil
    self:_captureFont()
    return self
end

function Canvas:_captureFont()
    if type(FindFirstOf) ~= "function" then return end
    local ok, textBlock = pcall(FindFirstOf, "TextBlock")
    if not ok or not valid(textBlock) then return end
    local okFont, font = pcall(function() return textBlock.Font end)
    if okFont and type(font) == "table" then self.font = font end
end

function Canvas:createRoot(name)
    if valid(self.root) then return true end
    local library = StaticFindObject("/Script/UMG.Default__WidgetBlueprintLibrary")
    local root = library:Create(self.playerController, StaticFindObject("/Script/UMG.UserWidget"), self.playerController)
    local canvas = StaticConstructObject(StaticFindObject("/Script/UMG.CanvasPanel"), root, FName(name or "Canvas"))
    root.WidgetTree.RootWidget = canvas
    self.root, self.canvas = root, canvas
    return true
end

function Canvas:setViewportZ(z)
    if not valid(self.root) then return false end
    z = math.floor(tonumber(z) or 0)
    if self.viewportAttached and self.viewportZ == z then return true end
    -- UUserWidget exposes Add/RemoveFromViewport but no reflected setter for
    -- viewport Z. Re-adding the same live widget changes only its viewport
    -- layer; child tree, visibility and state are retained.
    if self.viewportAttached then pcall(function() self.root:RemoveFromViewport() end) end
    self.root:AddToViewport(z)
    self.viewportAttached, self.viewportZ = true, z
    return true
end

function Canvas:_slot(widget, rect, z, anchors)
    local slot = self.canvas:AddChildToCanvas(widget)
    local anchor = anchors or { X = .5, Y = .5 }
    slot:SetAnchors({ Minimum = anchor, Maximum = anchor })
    slot:SetAlignment({ X = 0, Y = 0 })
    slot:SetAutoSize(false)
    slot:SetPosition({ X = rect[1], Y = rect[2] })
    slot:SetSize({ X = rect[3], Y = rect[4] })
    slot:SetZOrder(z or 200)
    return slot
end

function Canvas:addImage(name, rect, style)
    style = style or {}
    local widget = StaticConstructObject(StaticFindObject("/Script/UMG.Image"), self.root, FName(name))
    local entry = { widget = widget, name = name }
    entry.slot = self:_slot(widget, rect, style.z, style.anchors)
    self:applyImage(entry, style)
    return entry
end

function Canvas:addText(name, value, rect, style)
    style = style or {}
    local widget = StaticConstructObject(StaticFindObject("/Script/UMG.TextBlock"), self.root, FName(name))
    local entry = { widget = widget, name = name }
    entry.slot = self:_slot(widget, rect, style.z, style.anchors)
    widget:SetText(FText(value))
    if self.font and self.font.FontObject and style.size then
        pcall(function() widget:SetFont({ FontObject = self.font.FontObject, Size = style.size }) end)
    end
    if style.center then pcall(function() widget:SetJustification(1) end) end
    -- UTextBlock takes FSlateColor (SpecifiedColor); UImage takes FLinearColor.
    self:setTextColor(entry, style.color)
    return entry
end

function Canvas:setColor(entry, color, alpha)
    if not entry or not valid(entry.widget) then return false end
    local ok = pcall(function() entry.widget:SetColorAndOpacity(rgba(color, alpha)) end)
    return ok
end

function Canvas:setTextColor(entry, color, alpha)
    if not entry or not valid(entry.widget) then return false end
    local value = rgba(color, alpha)
    return pcall(function() entry.widget:SetColorAndOpacity({ SpecifiedColor = value }) end)
end

function Canvas:texture(spec)
    if type(spec) ~= "table" or (not spec.asset and not spec.file) then return nil end
    local key = spec.cacheKey or spec.asset or spec.file
    if valid(self.textures[key]) then return self.textures[key] end
    local texture = nil
    if spec.asset and type(LoadAsset) == "function" then
        local ok, value = pcall(LoadAsset, spec.asset)
        if ok and valid(value) then texture = value end
    end
    if not valid(texture) and spec.file then
        if not valid(self.importer) and type(StaticFindObject) == "function" then
            local ok, value = pcall(StaticFindObject, "/Script/Engine.Default__KismetRenderingLibrary")
            if ok and valid(value) then self.importer = value end
        end
        if valid(self.importer) then
            local ok, value = pcall(function()
                return self.importer:ImportFileAsTexture2D(self.playerController, spec.file)
            end)
            if ok and valid(value) then texture = value end
        end
    end
    if valid(texture) then self.textures[key] = texture; return texture end
    return nil
end

function Canvas:applyImage(entry, style)
    if not entry or not valid(entry.widget) then return false end
    style = style or {}
    local texture = self:texture(style)
    if texture then
        pcall(function() entry.widget:SetBrushFromTexture(texture, false) end)
        entry.texture = texture
        self:setColor(entry, style.color or style.tint)
        return true
    end
    entry.texture = nil
    self:setColor(entry, style.fallbackColor or style.color or style.tint, style.alpha)
    return false
end

function Canvas:destroy()
    if valid(self.root) then pcall(function() self.root:RemoveFromViewport() end) end
    self.root, self.canvas, self.textures, self.font, self.importer = nil, nil, {}, nil, nil
    self.viewportAttached, self.viewportZ = false, nil
end

return Canvas
