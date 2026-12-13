-- ShipGear bag labels: while the bag is open, each ship scroll linked to a ship gets a
-- label with the ship's name on its bag slot (green: out, grey: put away, blue: not
-- known), the way WorldSatNav labels treasure maps. Scanning the bag window also keeps
-- each scroll's saved bag slot right when the scroll was moved.
--
-- The bag window (UIC.BAG) holds its slot buttons in slots.btns, keyed by their place
-- on screen (virtualSlotIdx); btn.realSlotIdx is the bag slot that BAG_UPDATE and
-- api.Bag:GetBagItemInfo use (found in game: button 146 was bag slot 143).
-- btn:GetInfo() gives the item (WorldSatNav calls it the same way); a slot is only
-- saved when GetBagItemInfo(1, realSlotIdx) shows the same item.
local api = require("api")
local tracker = require("ShipGear/tracker")
local diag = require("ShipGear/diag")

local bagmarks = {}

local SCAN_MS = 1000
local LABEL_HEIGHT = 14
local LABEL_OFFSET = -2 -- from the bottom of the slot
local FONT_SIZE = 10
local MAX_CHARS = 9
local COLORS = {
	out = { 0.10, 0.45, 0.12, 0.85 },
	away = { 0.30, 0.30, 0.30, 0.85 },
	unknown = { 0.15, 0.22, 0.45, 0.85 },
}

local labels = {}         -- slot key (text) -> label widget on that slot button
local lastScan = -SCAN_MS
local lastVersion = -1
local wasVisible = false
local failed = false

local function now()
	local ok, t = pcall(function() return api.Time:GetUiMsec() end)
	if ok and type(t) == "number" then return t end
	return 0
end

local function bagWindow()
	local ok, w = pcall(function() return ADDON:GetContent(UIC.BAG) end)
	if not ok or type(w) ~= "table" then return nil end
	local okV, vis = pcall(function() return w:IsVisible() end)
	if not okV or vis ~= true then return nil end
	if type(w.slots) ~= "table" or type(w.slots.btns) ~= "table" then return nil end
	return w
end

local function labelFor(key, btn)
	local label = labels[key]
	if label ~= nil then return label end
	label = btn:CreateChildWidget("label", "ShipGearBagMark" .. key, 0, true)
	label:SetExtent(btn:GetWidth(), LABEL_HEIGHT)
	label.style:SetFontSize(FONT_SIZE)
	label.style:SetAlign(ALIGN.CENTER)
	pcall(function() label.style:SetShadow(true) end)
	label.bg = label:CreateColorDrawable(0, 0, 0, 0, "background")
	label.bg:AddAnchor("TOPLEFT", label, 0, 0)
	label.bg:AddAnchor("BOTTOMRIGHT", label, 0, 0)
	label:AddAnchor("BOTTOM", btn, 0, LABEL_OFFSET)
	labels[key] = label
	return label
end

local function hideAll()
	for _, label in pairs(labels) do
		pcall(function() label:Show(false) end)
	end
end

local function short(name)
	if string.len(name) <= MAX_CHARS then return name end
	return string.sub(name, 1, MAX_CHARS - 1) .. "."
end

-- The ship scroll at this bag slot button, from GetBagItemInfo, when the button shows
-- the same item: info, else nil.
-- The ship scroll on this slot button, and its bag slot: btn.realSlotIdx (the key and
-- virtualSlotIdx are its place on screen, not the bag slot). GetBagItemInfo(1, slot)
-- must show the same item. nil when it is not a ship scroll.
local function scrollAt(btn)
	local okB, info = pcall(function() return btn:GetInfo() end)
	if not okB or type(info) ~= "table" then return nil end
	if info.item_impl ~= "summon_slave" or info.category ~= "Ship" then return nil end
	local slot = tonumber(btn.realSlotIdx)
	if slot == nil or slot < 1 or slot % 1 ~= 0 then return nil end
	local ok, bagInfo = pcall(function() return api.Bag:GetBagItemInfo(1, slot) end)
	if not ok or type(bagInfo) ~= "table" or bagInfo.itemType ~= info.itemType then return nil end
	return info, tracker.idText(slot)
end

local function scan(w)
	local spawnOf = {}
	for _, sc in ipairs(tracker.Scrolls()) do spawnOf[sc.ship] = sc.spawn end
	local shown = {}
	for k, btn in pairs(w.slots.btns) do
		if type(btn) == "table" then
			local info, slot = scrollAt(btn)
			if info ~= nil then
				local key = tracker.idText(k)
				local ship = tracker.ScrollSeen(tracker.idText(info.itemType), slot)
				if ship ~= nil then
					local label = labelFor(key, btn)
					label:SetText(short(ship))
					local c = COLORS[spawnOf[ship] or "unknown"] or COLORS.unknown
					label.bg:SetColor(c[1], c[2], c[3], c[4])
					label:Show(true)
					shown[key] = true
				end
			end
		end
	end
	for key, label in pairs(labels) do
		if not shown[key] then pcall(function() label:Show(false) end) end
	end
end

function bagmarks.Update()
	if failed then return end
	local w = bagWindow()
	if w == nil then
		if wasVisible then hideAll() end
		wasVisible = false
		return
	end
	local t = now()
	if wasVisible and tracker.version == lastVersion and t - lastScan < SCAN_MS then return end
	wasVisible = true
	lastScan = t
	lastVersion = tracker.version
	local ok, err = pcall(scan, w)
	if not ok then
		failed = true
		hideAll()
		diag.Error("bag labels", err)
	end
end

function bagmarks.Free()
	for _, label in pairs(labels) do
		pcall(function() label:Show(false) end)
		pcall(function() api.Interface:Free(label) end)
	end
	labels = {}
end

return bagmarks
