-- Native UMG table view: slot name | module placeholder | primary presets 1..4 | separator | secondary.
local Canvas = require("ui.shared.umg_canvas")
local Locale = require("ui.slot_panel.locale")
local View = {}
View.__index = View
local VISIBLE, COLLAPSED = 3, 1
local function valid(object) if not object then return false end local ok, v = pcall(function() return object:IsValid() end); return ok and v == true end
local function widgetName(prefix, key) return prefix .. tostring(key):gsub("[^%w_]", "_") end

function View.new(options)
    options = options or {}
    local language = Locale.normalize(options.language)
    local base = require("ui.slot_panel.theme")
    local theme = options.theme
    if theme == nil then
        -- Copy only the top level so the shared default theme is never mutated.
        theme = setmetatable({ labels = Locale.strings(language), language = language }, { __index = base })
    end
    return setmetatable({ theme = theme, language = language }, View)
end

function View:create(playerController, model)
    if self:isValid() then if self.signature == model.signature then return true end; self:destroy() end
    -- A hidden/stale root can become invalid without passing through destroy().
    -- Never let row coordinates depend on cached state from that old widget.
    if self.canvas then self.canvas:destroy() end
    self.model, self.playerController, self.fallbackWorldContext, self.signature = nil, nil, nil, nil
    self.rows, self.chrome, self.headers, self.presetHeaders, self.triangles = {}, {}, nil, nil, nil
    self.separatorLine, self.title, self.footer = nil, nil, nil
    self._orderedRows = {}
    self.error = nil; local theme = self.theme.slotPanel; local columns, rowTheme = theme.columns, theme.rows
    local canvas = Canvas.new(playerController, { theme = self.theme })
    local ok, err = pcall(function()
        canvas:createRoot(theme.rootName); canvas.root:SetVisibility(COLLAPSED); self.chrome = {}
        for _, image in ipairs(theme.chrome) do self.chrome[#self.chrome + 1] = canvas:addImage("SlotPanel_" .. image.id, image.rect, image) end
        self.title = canvas:addText("SlotPanelTitle", self.theme.labels.title, theme.title.rect, { z = theme.title.z, size = self.theme.fonts.title, color = self.theme.colors.title, center = true })
        local function header(name, text, x, width, center, y, height, color)
            return canvas:addText(name, text, { x, y or columns.headerY, width, height or 26 }, {
                z = 220, size = self.theme.fonts.header, color = color or self.theme.colors.text,
                alpha = .92, center = center,
            })
        end
        self.headers = {
            slot = header("SlotPanelHeaderSlot", self.theme.labels.slot, columns.labelX, columns.labelWidth, false),
        }
        local headerRects = Locale.headerLayout(self.language, columns, rowTheme.checkboxSize)
        self.headers.module = header("SlotPanelHeaderModule", self.theme.labels.module, headerRects.module.x, headerRects.module.width, true)
        self.headers.primary = header("SlotPanelHeaderPrimary", self.theme.labels.primaryPresets, headerRects.primary.x,
            headerRects.primary.width, true, columns.groupY, 22, self.theme.colors.muted)
        self.headers.secondary = header("SlotPanelHeaderSecondary", self.theme.labels.secondary,
            headerRects.secondary.x, headerRects.secondary.width, true)
        self.separatorLine = canvas:addImage("SlotPanelSeparatorColumn", {
            columns.separatorX, -151, 2, 320,
        }, { z = 224, color = { R = 1, G = 1, B = 1, A = .78 } })
        self.presetHeaders, self.triangles = {}, {}
        for preset, x in ipairs(columns.primaryPresetX) do
            self.presetHeaders[preset] = header("SlotPanelPresetHeader_" .. preset, tostring(preset), x, rowTheme.checkboxSize, true)
            self.triangles[preset] = canvas:addText("SlotPanelPresetTriangle_" .. preset, "▼",
                { x, columns.triangleY, rowTheme.checkboxSize, 22 }, {
                    z = 230, size = self.theme.fonts.header + 1,
                    color = self.theme.colors.accent, alpha = 1, center = true,
                })
        end
        self.rows = {}
        for index, row in ipairs(model.rows) do
            -- Stable unified row order follows catalog rows (right inner/outer, left inner/outer).
            local ordered = self._orderedRows
            local y = rowTheme.firstY + (index - 1) * rowTheme.stepY
            ordered[index] = row
            local background = canvas:addImage(widgetName("SlotRow_", row.key), { columns.rowX, y, rowTheme.width, rowTheme.height }, { z = rowTheme.rowZ, color = rowTheme.states.unavailable.color })
            local label = canvas:addText(widgetName("SlotLabel_", row.key), row.label, { columns.labelX, y + rowTheme.labelYOffset, columns.labelWidth, rowTheme.labelHeight }, { z = rowTheme.labelZ, size = self.theme.fonts.row, color = self.theme.colors.text, alpha = .92 })
            local moduleCell = canvas:addImage(widgetName("SlotModulePlaceholder_", row.key), { columns.moduleX, y + rowTheme.checkboxYOffset, rowTheme.checkboxSize, rowTheme.checkboxSize }, { z = rowTheme.checkboxZ, color = { R = .08, G = .18, B = .24, A = .75 } })
            -- Separate icon overlay: the dark base remains as the clickable empty
            -- cell, while item art can be collapsed completely and can never
            -- leave a stale thumbnail behind after the slot is emptied.
            local moduleIcon = canvas:addImage(widgetName("SlotModuleIcon_", row.key), { columns.moduleX, y + rowTheme.checkboxYOffset, rowTheme.checkboxSize, rowTheme.checkboxSize }, { z = rowTheme.checkboxZ + 1, color = { R = 1, G = 1, B = 1, A = 1 } })
            pcall(function() moduleIcon.widget:SetVisibility(COLLAPSED) end)
            local centerY = y + rowTheme.checkboxYOffset + rowTheme.checkboxSize * .5
            local primaryCheckboxes, hits = {}, {}
            -- The module cell is always clickable: it selects which independent
            -- 1x1 native inventory opens to the right of the player's backpack.
            hits[#hits + 1] = { role = "module_slot", centerX = columns.moduleX + rowTheme.checkboxSize * .5, centerY = centerY }
            for preset, x in ipairs(columns.primaryPresetX) do
                local prefix = preset == 1 and "SlotCheck_" or ("SlotCheckPrimaryP" .. preset .. "_")
                primaryCheckboxes[preset] = canvas:addImage(widgetName(prefix, row.key), { x, y + rowTheme.checkboxYOffset, rowTheme.checkboxSize, rowTheme.checkboxSize }, { z = rowTheme.checkboxZ, color = self.theme.colors.text })
                hits[#hits + 1] = { role = "primary", preset = preset, centerX = x + rowTheme.checkboxSize * .5, centerY = centerY }
            end
            local secondary = canvas:addImage(widgetName("SlotCheckSecondary_", row.key), { columns.secondaryX, y + rowTheme.checkboxYOffset, rowTheme.checkboxSize, rowTheme.checkboxSize }, { z = rowTheme.checkboxZ, color = self.theme.colors.text })
            hits[#hits + 1] = { role = "secondary", centerX = columns.secondaryX + rowTheme.checkboxSize * .5, centerY = centerY }
            self.rows[row.key] = { key = row.key, background = background, label = label, moduleCell = moduleCell, moduleIcon = moduleIcon, primaryCheckboxes = primaryCheckboxes, secondaryCheckbox = secondary, hits = hits, radius = rowTheme.hitRadius }
        end
        self.footer = canvas:addText("SlotPanelFooter", model.closeHint, theme.footer.rect, { z = theme.footer.z, size = self.theme.fonts.footer, color = self.theme.colors.muted, center = true })
        canvas:setViewportZ(theme.viewportZ)
    end)
    if not ok then canvas:destroy(); self.error = tostring(err); self.canvas, self.rows, self.signature, self._orderedRows = nil, {}, nil, nil; return false, self.error end
    self.canvas, self.signature = canvas, model.signature; return true
end

function View:render(model, playerController, fallbackWorldContext)
    if not self:isValid() then return false, self.error or "slot panel view is not created" end
    local theme = self.theme.slotPanel
    for _, row in ipairs(model.rows) do
        local w = self.rows[row.key]
        if w then
            self.canvas:applyImage(w.background, theme.rows.states[row.state] or theme.rows.states.unavailable)
            for preset = 1, model.primaryPresetCount do
                local state = row.primaryState[preset] or "unavailable"
                self.canvas:applyImage(w.primaryCheckboxes[preset], theme.checkbox[state] or theme.checkbox.unavailable)
            end
            local secondaryState = row.secondaryState or "unavailable"
            self.canvas:applyImage(w.secondaryCheckbox, theme.checkbox[secondaryState] or theme.checkbox.unavailable)
            if w.label and valid(w.label.widget) then w.label.widget:SetText(FText(row.label)) end
            if w.moduleCell and valid(w.moduleCell.widget) then
                local showingNativeIcon = false
                if row.moduleOccupied and row.moduleItemType then
                    -- WBP_Inventory uses the same UUWEItemType.Thumbnail soft
                    -- texture. Showing it directly makes each row a live view
                    -- of its independent native 1x1 slot, without polling.
                    showingNativeIcon = pcall(function()
                        w.moduleIcon.widget:SetBrushFromSoftTexture(row.moduleItemType.Thumbnail, false)
                    end)
                end
                if showingNativeIcon then
                    self.canvas:setColor(w.moduleIcon, { R = 1, G = 1, B = 1, A = 1 })
                    pcall(function() w.moduleIcon.widget:SetVisibility(VISIBLE) end)
                    self.canvas:setColor(w.moduleCell, { R = .05, G = .13, B = .18, A = .82 })
                else
                    pcall(function() w.moduleIcon.widget:SetVisibility(COLLAPSED) end)
                    if not row.moduleOccupied then
                        self.canvas:setColor(w.moduleCell, { R = .08, G = .18, B = .24, A = .75 })
                    else
                        -- Item occupies the slot but its thumbnail failed to load:
                        -- keep a clear occupied tint instead of looking empty.
                        self.canvas:setColor(w.moduleCell, { R = .10, G = .55, B = .68, A = .95 })
                    end
                end
            end
        end
    end
    for preset, triangle in ipairs(self.triangles) do
        if valid(triangle.widget) then pcall(triangle.widget.SetVisibility, triangle.widget, preset == model.selectedPrimaryPreset and VISIBLE or COLLAPSED) end
    end
    if self.footer and valid(self.footer.widget) then self.footer.widget:SetText(FText(model.closeHint)) end
    self.model, self.playerController, self.fallbackWorldContext = model, playerController or self.playerController, fallbackWorldContext or self.fallbackWorldContext
    return true
end

function View:isValid() return self.canvas ~= nil and self.canvas.root ~= nil and valid(self.canvas.root) end
function View:show() if not self:isValid() then return false end self.canvas.root:SetVisibility(VISIBLE); return true end
function View:getFocusWidget() if not self:isValid() then return nil end return self.canvas.root end
function View:hide() if not self:isValid() then return false end self.canvas.root:SetVisibility(COLLAPSED); return true end

function View:hitTest(playerController, fallbackWorldContext)
    if not self:isValid() or not self.model then return nil end
    playerController = playerController or self.playerController
    local world = nil
    if playerController then local ok, v = pcall(function() return playerController:GetWorld() end); if ok and valid(v) then world = v end end
    fallbackWorldContext = fallbackWorldContext or self.fallbackWorldContext
    if not world and fallbackWorldContext then local ok, v = pcall(function() return fallbackWorldContext:GetWorld() end); if ok and valid(v) then world = v end end
    if not world then local ok, v = pcall(function() return self.canvas.root:GetWorld() end); if ok and valid(v) then world = v end end
    if not world then self.hitError = "world unavailable"; return nil end
    local layout = StaticFindObject("/Script/UMG.Default__WidgetLayoutLibrary")
    local okP, p = pcall(function() return layout:GetMousePositionOnViewport(world) end)
    local okS, s = pcall(function() return layout:GetViewportSize(world) end)
    if not okP or not okS or not p or not s then self.hitError = "mouse position unavailable"; return nil end
    local scale = 1; pcall(function() local v = layout:GetViewportScale(world); if v and v > 0 then scale = v end end)
    local dx, dy = p.X - s.X / (2 * scale), p.Y - s.Y / (2 * scale)
    local theme = self.theme.slotPanel; local columns = theme.columns
    -- Clickable preset headers/triangle select which preset the primary key uses.
    for preset, x in ipairs(columns.primaryPresetX) do
        local cx = x + theme.rows.checkboxSize * .5
        if math.abs(dx - cx) <= 25 and dy >= columns.triangleY and dy <= columns.headerY + 28 then
            return nil, "preset_select", preset
        end
    end
    for _, row in ipairs(self.model.rows) do
        local w = self.rows[row.key]
        if w then
            for _, hit in ipairs(w.hits) do
                local hx, hy = dx - hit.centerX, dy - hit.centerY
                if (row.available or hit.role == "module_slot") and hx * hx + hy * hy <= w.radius * w.radius then
                    return row.key, hit.role, hit.preset
                end
            end
        end
    end
    return nil
end

function View:destroy()
    if self.canvas then self.canvas:destroy() end
    self.canvas, self.model, self.rows, self.chrome, self.headers, self.presetHeaders, self.triangles, self.separatorLine = nil, nil, {}, {}, nil, nil, nil, nil
    self.title, self.footer, self.signature, self.fallbackWorldContext, self.playerController, self._orderedRows = nil, nil, nil, nil, nil, nil
end
return View
