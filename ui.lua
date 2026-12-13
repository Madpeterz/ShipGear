-- ShipGear bar. The boat icon is always on screen, with a yellow ! when any of your
-- ships' equipment does not match its saved loadout. While a ship is targeted, its
-- equipment window is open, or a ship is out (summoned), the bar opens to one thin row:
--   (ship icon) Itsaboat  <!> (R) [S] v
-- <!> (red) when its equipment differs from the saved target loadout, (R) (yellow)
-- when parts are destroyed, [S] saves the equipment as the target loadout (only once
-- the equipment has been seen), v opens a list of the missing items below the bar.
-- Clicking the boat icon (or the settings button in the addon manager) pins the row
-- open, showing the last ship, with no ship targeted.
-- Window and drag done the way PlayerDB's settings window does them.
local api = require("api")
local tracker = require("ShipGear/tracker")
local diag = require("ShipGear/diag")

local ui = {}

local IMAGE_DIR = api.baseDir .. "/ShipGear/images/"
local POSITION_PATH = tracker.DATA_DIR .. "ui.dat"
local ID = "ShipGear"

local WIDTH = 330
local COMPACT_WIDTH = 36 -- the boat icon alone
local BAR_HEIGHT = 32
local ICON = 24
local PAD = 6
local ROW_HEIGHT = 18
local LIST_PAD = 6
local ROW_MARGIN = 8   -- space right of the longest list line
local CHAR_WIDTH = 7   -- estimated width of a character of the list's font
local MAX_ROWS = tracker.SLOT_COUNT

-- bar, left to right
local SHIP_X = PAD
local NAME_X = SHIP_X + ICON + 6
local EXPAND_X = WIDTH - PAD - 20
local SAVE_X = EXPAND_X - ICON - 6
local REPAIR_X = SAVE_X - ICON - 6
local ALERT_X = REPAIR_X - 30
local NAME_W = ALERT_X - NAME_X - 4
local ICON_Y = (BAR_HEIGHT - ICON) / 2

local TEXT = { 0.93, 0.88, 0.76 }
local DIM = { 0.62, 0.58, 0.5 }
local RED = { 1, 0.25, 0.2 }
local YELLOW = { 1, 0.82, 0.1 }
local PURPLE = { 0.55, 0.5, 1 }   -- blue-purple: wrong item in a slot

local window = nil
local bg = nil
local nameLabel, alert, expandLabel, expandButton, fleetMark = nil, nil, nil, nil, nil
local fleetRepair = nil   -- small repair icon on the boat icon: a ship has destroyed parts
local FLEET_REPAIR = 13
local saveHolder, repairHolder = nil, nil
local rows = {} -- list labels, top to bottom
local buttons = {} -- every button, for releasing its handlers
local drawnVersion = -1
local currentShip = nil
local expanded = false
local autoFor = nil        -- ship whose list opened by itself (equipment window open, items missing)
local autoOpened = false   -- the list was closed before it opened by itself
local pinned = false

local function color(label, c)
	label.style:SetColor(c[1], c[2], c[3], 1)
end

local function label(id, x, y, w, h, size, c)
	local l = api.Interface:CreateWidget("label", ID .. id, window)
	l:AddAnchor("TOPLEFT", window, x, y)
	l:SetExtent(w, h)
	l.style:SetAlign(ALIGN.LEFT)
	l.style:SetFontSize(size)
	color(l, c)
	l:SetText("")
	l:Show(true)
	return l
end

local function loadPosition()
	local ok, saved = pcall(function() return api.File:Read(POSITION_PATH) end)
	if ok and type(saved) == "table" then
		local x, y = tonumber(saved.x), tonumber(saved.y)
		if x ~= nil and y ~= nil then return x, y end
	end
	return nil
end

local function savePosition()
	local x, y = window:GetEffectiveOffset()
	if type(x) ~= "number" or type(y) ~= "number" then return end
	pcall(function()
		api.File:Write(POSITION_PATH, { x = string.format("%.0f", x), y = string.format("%.0f", y) })
	end)
end

-- Dragging `widget` moves the whole bar. Every button gets this too (as WorldSatNav's
-- makeWindowDraggable does for child widgets): a button takes the mouse, so without
-- it the bar could not be dragged by its icons.
local function attachDrag(widget)
	function widget:OnDragStart()
		pcall(function() api.Interface:SetTooltipOnPos("", widget, 0, 0) end)
		window:StartMoving()
		api.Cursor:ClearCursor()
		api.Cursor:SetCursorImage(CURSOR_PATH.MOVE, 0, 0)
	end
	widget:SetHandler("OnDragStart", widget.OnDragStart)
	function widget:OnDragStop()
		window:StopMovingOrSizing()
		api.Cursor:ClearCursor()
		savePosition()
	end
	widget:SetHandler("OnDragStop", widget.OnDragStop)
	if widget.RegisterForDrag ~= nil then
		widget:RegisterForDrag("LeftButton")
	end
	widget:EnableDrag(true)
end

-- The tooltip grows upward from the given point, so with the bar near the top of the
-- screen it went off screen. When there is no room above, it goes below the widget.
-- Its height is estimated from the number of lines.
local TOOLTIP_LINE_HEIGHT = 18
local TOOLTIP_PADDING = 16

local function showTooltip(widget, text)
	local x, y = widget:GetEffectiveOffset()
	local lines = 1
	for _ in string.gmatch(text, "\n") do lines = lines + 1 end
	local height = lines * TOOLTIP_LINE_HEIGHT + TOOLTIP_PADDING
	if y < height then
		y = y + widget:GetHeight() + height
	end
	api.Interface:SetTooltipOnPos("", widget, 0, 0)
	api.Interface:SetTooltipOnPos(text, widget, x + widget:GetWidth(), y)
end

local function hideTooltip(widget)
	api.Interface:SetTooltipOnPos("", widget, 0, 0)
end

-- Invisible button over an area, with a hover tooltip (tooltip() gives the text, nil
-- for none) and an optional click.
local function clickArea(parent, name, x, y, w, h, tooltip, onClick)
	local button = parent:CreateChildWidget("button", ID .. name .. "Button", 0, true)
	button:AddAnchor("TOPLEFT", parent, x, y)
	button:SetExtent(w, h)
	button:Show(true)
	button:Enable(true)
	button:SetHandler("OnClick", function()
		if onClick ~= nil then onClick() end
		pcall(hideTooltip, button)
		if tooltip ~= nil then pcall(showTooltip, button, tooltip()) end
	end)
	if tooltip ~= nil then
		button:SetHandler("OnEnter", function() pcall(showTooltip, button, tooltip()) end)
		button:SetHandler("OnLeave", function() pcall(hideTooltip, button) end)
	end
	attachDrag(button)
	button:Raise()
	buttons[#buttons + 1] = button
	return button
end

-- Picture and click area in a holder widget, so one Show() hides both.
local function icon(name, texture, x, tooltip, onClick)
	local holder = window:CreateChildWidget("emptywidget", ID .. name .. "Holder", 0, true)
	holder:AddAnchor("TOPLEFT", window, x, ICON_Y)
	holder:SetExtent(ICON, ICON)
	holder:Show(true)
	local picture = holder:CreateImageDrawable(ID .. name .. "Image", "artwork")
	picture:AddAnchor("TOPLEFT", holder, 0, 0)
	picture:SetExtent(ICON, ICON)
	picture:SetTexture(IMAGE_DIR .. texture)
	picture:Show(true)
	clickArea(holder, name, 0, 0, ICON, ICON, tooltip, onClick)
	holder:Raise()
	return holder
end

local function itemText(entry)
	if entry == nil or entry.itemType == nil then return "nothing" end
	return tostring(entry.name) .. " (" .. tostring(entry.grade) .. ")"
end

local function alertTooltip()
	local st = tracker.State()
	return st.diffCount .. (st.diffCount == 1 and " slot differs" or " slots differ") .. " from the saved loadout"
end

local function repairTooltip()
	local st = tracker.State()
	local text = st.deadCount .. (st.deadCount == 1 and " part destroyed: " or " parts destroyed: ")
		.. table.concat(st.deadNames, ", ")
	if st.sand ~= nil then
		text = text .. "\nRestore with " .. st.sand .. " handfuls of Shatigon's Sand"
	end
	return text
end

local function saveTooltip()
	return "Save the equipment last seen on " .. tostring(currentShip) .. " as its target loadout"
end

local function spawnText(spawn)
	return spawn == "out" and " (out)" or spawn == "away" and " (put away)" or ""
end

local function shipTooltip()
	local fleet = tracker.Fleet()
	local lines = {}
	if #fleet == 0 then
		table.insert(lines, "ShipGear: every ship matches its saved loadout")
	else
		table.insert(lines, "Not matching the saved loadout:")
		for _, f in ipairs(fleet) do
			table.insert(lines, f.ship .. ": " .. f.count .. (f.count == 1 and " slot" or " slots")
				.. spawnText(f.spawn))
		end
	end
	local dead = tracker.FleetDead()
	if #dead > 0 then
		table.insert(lines, "Destroyed parts:")
		for _, d in ipairs(dead) do
			table.insert(lines, d.ship .. ": " .. d.count .. (d.count == 1 and " part" or " parts")
				.. (d.sand and (", " .. d.sand .. " sand") or "") .. spawnText(d.spawn))
		end
	end
	table.insert(lines, pinned and "Click to unpin" or "Click to keep the bar open")
	return table.concat(lines, "\n")
end

-- The lines of the list under the bar: what the saved loadout has that the ship lacks,
-- and the destroyed parts.
local function listLines(st)
	if st.ship == nil then return { { "Target your ship.", DIM } } end
	if st.lst == nil then return { { "Not seen yet: open its equipment window.", DIM } } end
	local lines = {}
	for i = 0, tracker.SLOT_COUNT - 1 do
		local cur = st.lst.slots[tostring(i)]
		local dead = st.dead[i] and " - destroyed" or ""
		if st.diff[i] then
			local want = st.tgr.slots[tostring(i)]
			if want == nil or want.itemType == nil then
				table.insert(lines, { "remove " .. itemText(cur) .. dead, RED })
			elseif cur == nil or cur.itemType == nil then
				table.insert(lines, { itemText(want), RED })
			else
				-- Something else is fitted here: show it, not the saved item.
				table.insert(lines, { itemText(cur) .. " - wrong location" .. dead, PURPLE })
			end
		elseif st.dead[i] then
			table.insert(lines, { itemText(cur) .. dead, YELLOW })
		end
	end
	if st.tgr == nil then
		table.insert(lines, { "No saved loadout: click the save icon.", DIM })
	elseif #lines == 0 then
		table.insert(lines, { "Nothing missing.", DIM })
	end
	return lines
end

-- A label's text width: GetTextWidth where the label has it (as PlayerDB and
-- WorldSatNav measure), else an estimate for the list's 13 px font.
local function textWidth(label, text)
	if label.GetTextWidth ~= nil then
		local ok, w = pcall(function() return label:GetTextWidth() end)
		if ok and type(w) == "number" and w > 0 then return w end
	end
	return string.len(text) * CHAR_WIDTH
end

local function resize(width, listCount)
	local height = BAR_HEIGHT
	if listCount > 0 then height = BAR_HEIGHT + listCount * ROW_HEIGHT + 2 * LIST_PAD end
	window:SetExtent(width, height)
	bg:SetExtent(width, height)
end

local function create()
	window = api.Interface:CreateEmptyWindow(ID .. "Window")
	local x, y = loadPosition()
	if x ~= nil then
		window:AddAnchor("TOPLEFT", "UIParent", x, y)
	else
		window:AddAnchor("CENTER", "UIParent", 0, -200)
	end
	window:SetExtent(WIDTH, BAR_HEIGHT)
	window:SetCloseOnEscape(false)

	bg = window:CreateColorDrawable(0.08, 0.06, 0.04, 0.88, "background")
	bg:AddAnchor("TOPLEFT", window, 0, 0)
	bg:SetExtent(WIDTH, BAR_HEIGHT)
	bg:Show(true)

	local shipHolder = icon("Ship", "ship.png", SHIP_X, shipTooltip, function() ui.Toggle() end)
	-- A drawable on the boat icon's holder, so it takes no clicks from the icon.
	local okR, pic = pcall(function() return shipHolder:CreateImageDrawable(ID .. "FleetRepair", "overlay") end)
	if not okR or pic == nil then
		pic = shipHolder:CreateImageDrawable(ID .. "FleetRepair", "artwork")
	end
	pic:AddAnchor("TOPLEFT", shipHolder, ICON - FLEET_REPAIR + 3, ICON - FLEET_REPAIR + 3)
	pic:SetExtent(FLEET_REPAIR, FLEET_REPAIR)
	pic:SetTexture(IMAGE_DIR .. "repair.png")
	pic:Show(false)
	fleetRepair = pic
	fleetMark = label("Fleet", SHIP_X + ICON - 5, -1, 12, 16, 16, YELLOW)
	fleetMark:SetText("!")
	fleetMark:Raise()
	nameLabel = label("Name", NAME_X, 0, NAME_W, BAR_HEIGHT, 15, TEXT)

	alert = label("Alert", ALERT_X, 0, 28, BAR_HEIGHT, 15, RED)
	alert:SetText("<!>")
	alert.hover = clickArea(window, "Alert", ALERT_X, ICON_Y, 28, ICON, alertTooltip, nil)
	repairHolder = icon("Repair", "repair.png", REPAIR_X, repairTooltip, nil)
	saveHolder = icon("Save", "save.png", SAVE_X, saveTooltip, function()
		if currentShip ~= nil then tracker.SaveTarget(currentShip) end
	end)

	expandLabel = label("Expand", EXPAND_X + 5, 0, 20, BAR_HEIGHT, 15, TEXT)
	expandButton = clickArea(window, "Expand", EXPAND_X, ICON_Y, 20, ICON,
		function() return expanded and "Hide the missing items" or "Show the missing items" end,
		function()
			expanded = not expanded
			drawnVersion = -1
			ui.Update()
		end)

	for i = 1, MAX_ROWS do
		rows[i] = label("Row" .. i, PAD + 4, BAR_HEIGHT + LIST_PAD + (i - 1) * ROW_HEIGHT,
			WIDTH - 2 * PAD - 4, ROW_HEIGHT, 13, TEXT)
		rows[i]:Show(false)
	end
	attachDrag(window)
end

local function draw()
	local st = tracker.State()
	currentShip = st.ship
	fleetMark:Show(#tracker.Fleet() > 0)
	fleetRepair:Show(#tracker.FleetDead() > 0)

	-- With the ship's equipment window open and items missing, the list opens by itself
	-- (once per opening: closing it by hand keeps it closed), and closes again with the
	-- window if it was closed before.
	if st.windowOpen and (st.diffCount > 0 or st.deadCount > 0) then
		if autoFor ~= st.ship then
			autoFor = st.ship
			autoOpened = not expanded
			expanded = true
		end
	elseif autoFor ~= nil and not st.windowOpen then
		if autoOpened then expanded = false end
		autoFor = nil
		autoOpened = false
	end

	local full = st.targeted or st.spawn == "out" or pinned
	nameLabel:Show(full)
	expandLabel:Show(full)
	expandButton:Show(full)
	nameLabel:SetText(st.ship and ("\"" .. st.ship .. "\"") or "No ship")
	-- Dim when the ship is put away (or not known to be out and not targeted).
	color(nameLabel, (st.targeted or st.spawn == "out") and TEXT or DIM)
	alert:Show(full and st.diffCount > 0)
	alert.hover:Show(full and st.diffCount > 0)
	repairHolder:Show(full and st.deadCount > 0)
	saveHolder:Show(full and st.canSave == true)
	expandLabel:SetText(expanded and "^" or "v")

	local lines = (full and expanded) and listLines(st) or {}
	local width = full and WIDTH or COMPACT_WIDTH
	for i = 1, MAX_ROWS do
		local line = lines[i]
		if line ~= nil then
			rows[i]:SetText(line[1])
			color(rows[i], line[2])
			-- Labels do not clip: widen the bar to the longest line.
			width = math.max(width, textWidth(rows[i], line[1]) + 2 * PAD + 4 + ROW_MARGIN)
		end
		rows[i]:Show(line ~= nil)
	end
	for i = 1, MAX_ROWS do
		rows[i]:SetExtent(width - 2 * PAD - 4, ROW_HEIGHT)
	end
	resize(width, math.min(#lines, MAX_ROWS))
end

-- Redraws when the tracker's state moved. The bar is always shown; it opens to the
-- full row while a ship is targeted or out, or while pinned.
function ui.Update()
	if tracker.version == drawnVersion then return end
	drawnVersion = tracker.version
	if window == nil then
		local ok, err = pcall(create)
		if not ok then
			diag.Error("window create", err)
			pcall(function() if window ~= nil then api.Interface:Free(window) end end)
			window = nil
			return
		end
	end
	draw()
	if not window:IsVisible() then
		window:Show(true)
	end
end

-- Boat icon or settings button: pin the full row open (with no ship targeted it shows
-- the last ship), or unpin it.
function ui.Toggle()
	pinned = not pinned
	drawnVersion = -1
	ui.Update()
end

-- Bring the bar up now (the equipment window opened for a targeted ship).
function ui.Show()
	drawnVersion = -1
	ui.Update()
end

function ui.Free()
	if window == nil then return end
	for _, b in ipairs(buttons) do
		pcall(function()
			b:ReleaseHandler("OnClick")
			b:ReleaseHandler("OnEnter")
			b:ReleaseHandler("OnLeave")
			b:ReleaseHandler("OnDragStart")
			b:ReleaseHandler("OnDragStop")
		end)
	end
	buttons = {}
	pcall(function()
		window:ReleaseHandler("OnDragStart")
		window:ReleaseHandler("OnDragStop")
	end)
	pcall(function() window:Show(false) end)
	pcall(function() api.Interface:Free(window) end)
	window, bg, nameLabel, alert, expandLabel, expandButton, fleetMark = nil, nil, nil, nil, nil, nil, nil
	saveHolder, repairHolder, fleetRepair = nil, nil, nil
	rows = {}
	drawnVersion = -1
end

return ui
