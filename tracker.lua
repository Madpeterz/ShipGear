-- ShipGear tracker: reads the equipment fitted to the ship whose equipment window is
-- open and keeps two files per ship in ShipGear/.data:
--   <ship>.lst  the equipment last seen on the ship
--   <ship>.tgr  the equipment saved as the ship's target loadout
--
-- Where the data comes from (found by the probe builds, see README):
--   * Items: the game's ship equipment window (UIC.SLAVE_EQUIPMENT). Each widget in
--     equipWnd.slots has slotType (0-27) and info (the fitted item, nil when the slot
--     is empty). These are read as plain fields. The window's functions are never
--     called: calling GetSlaveEquipSlotInfo with a guessed argument crashed the client.
--   * Which ship: the window does not say. In order:
--       1. the targeted ship (api.Unit reports it with type "slave");
--       2. the ship last under the mouse (TARGET_OVER gives "unit", <id>), when that id
--          was seen on a targeted ship this session (ids of other units cannot be
--          looked up, and a ship's id changes when it is summoned again);
--       3. the one known ship of the window's kind (the InitEquipment argument: 4 for
--          Itsaboat, 3 for Rowboat), when only one known ship has that kind.
--     A ship never seen before has to be targeted the first time its window opens.
--   * Slot names: the game calls the window's GetSlaveEquipSlotInfo(slot) itself; a
--     wrapper keeps the slot name it returns and whether the slave has that slot.
--     InitEquipment(kind) gives the ship kind and starts a new slave's slots.
--   * Ships: carts and other slaves are type "slave" too. A slave is a ship once its
--     equipment window has shown it to have equipment slots; one with none is not a
--     ship and is not saved. Until then the bar stays closed for it.
--   * Out or away: SLAVE_SPAWN (not in api.lua; no arguments) fires when a ship is
--     summoned, together with BAG_UPDATE(1, slot) for the scroll used. A ship scroll's
--     BAG_UPDATE without SLAVE_SPAWN means the ship was put away, unless the scroll is
--     at another slot than the one saved: then it was moved in the bag. A scroll names
--     the ship's type, not the ship: the first ship identified after a summon (targeted
--     or its equipment window opened) is linked to that scroll (type and bag slot) and
--     kept in fleet.dat.
--     A ship whose unit id is known (targeted this session) is also checked every
--     CHECK_MS: the lookup fails once the ship is put away.
--   * Changes: the window is read every TICK_MS while open, and again EVENT_DELAY_MS
--     after the game's UPDATE_SLAVE_EQUIPMENT_SLOT event (the delay lets the window
--     refresh its slots first). The event also fires with the window closed; then it
--     cannot be told which ship changed, so it is only counted.
local api = require("api")
local diag = require("ShipGear/diag")

local tracker = {}

local DATA_DIR = "ShipGear/.data/"
local SLOT_COUNT = 28
local TICK_MS = 250
local OPEN_DELAY_MS = 300 -- the window fills its slots as it opens; read after this
local EVENT = "UPDATE_SLAVE_EQUIPMENT_SLOT"
local EVENT_DELAY_MS = 100
local INDEX_PATH = DATA_DIR .. "index.dat" -- names of the ships with files: addons cannot list a folder
local FLEET_PATH = DATA_DIR .. "fleet.dat" -- each ship's scroll (type, bag slot), and which ships are out
local SPAWN_EVENT = "SLAVE_SPAWN"
local BAG_EVENT = "BAG_UPDATE"
local SPAWN_PAIR_MS = 500  -- SLAVE_SPAWN and the scroll's BAG_UPDATE come within this of each other
local LINK_MS = 600000     -- a ship identified this long after a summon is not linked to its scroll
local CHECK_MS = 5000

local wrapped = {}        -- method name -> original function
local slotNames = {}      -- slot index -> slot name, from the game's GetSlaveEquipSlotInfo calls
local slotHas = nil       -- slot index -> true when the slave has that slot (since the last
                          -- InitEquipment); nil when no InitEquipment was seen since load
local shipKind = nil      -- last InitEquipment argument, as text
local ships = {}          -- ship name -> { lst = loadout or false, tgr = loadout or false }
local bound = nil         -- ship the open equipment window belongs to
local shown = false
local openedAt = nil
local lastTick = -TICK_MS
local targetName = nil    -- targeted ship, nil when the target is not a ship
local lastShip = nil      -- ship shown in the UI when no ship is targeted
local openListener = nil
local eventWnd = nil
local rereadAt = nil      -- set by the slot event: read the window again at this time
local known = {}          -- ship name -> true for every ship in index.dat
local ids = {}            -- unit id (text) -> ship name, seen on targeted ships this session
local hoverId, hoverAt = nil, nil -- last unit under the mouse (TARGET_OVER), and when
local HOVER_MS = 120000   -- a mouseover older than this does not name the ship
local boundBy = nil       -- how the open window's ship was found: target, mouseover or kind
local targetForeign = false -- the target is another player's slave: never guess the ship then
local seenAt = {}         -- ship name -> when its unit id was first seen this session
local scrolls = {}        -- ship name -> { itemType, slot, name } of its summon scroll
local spawn = {}          -- ship name -> "out" or "away" (last known, kept in fleet.dat)
local spawnAt = nil       -- time of the last SLAVE_SPAWN
local pending = {}        -- { itemType, name, slot, t }: ship scroll BAG_UPDATEs not yet decided
local summoned = nil      -- { itemType, name, slot, t }: last summon from a scroll not linked to a ship
local lastCheck = 0
local windowShip = nil    -- ship whose slots the equipment window holds (last opened for)
local lastHidden = 0
local HIDDEN_MS = 1000    -- how often the closed window is read

-- Bumped on every change the UI shows; the UI redraws when it moves.
tracker.version = 0

local function changed()
	tracker.version = tracker.version + 1
end

local function now()
	local ok, t = pcall(function() return api.Time:GetUiMsec() end)
	if ok and type(t) == "number" then return t end
	return 0
end

local function log(text)
	pcall(function() api.Log:Info("[ShipGear] " .. text) end)
end

local function path(name, ext)
	return DATA_DIR .. (string.gsub(name, "[^%w_%-]", "_")) .. ext
end

local function readFile(p)
	local ok, t = pcall(function() return api.File:Read(p) end)
	if ok and type(t) == "table" then return t end
	return nil
end

local function writeFile(p, t)
	local ok, err = pcall(function() api.File:Write(p, t) end)
	if not ok then diag.Error("write " .. p, err) end
	return ok
end

local function getWindow()
	local ok, w = pcall(function() return ADDON:GetContent(UIC.SLAVE_EQUIPMENT) end)
	if ok and type(w) == "table" then return w end
	return nil
end

local function isShown(w)
	if w == nil then return false end
	local ok, v = pcall(function() return w:IsVisible() end)
	return ok and v == true
end

-- The targeted unit's name when it is a ship, else nil. Every call gets the "target"
-- token or an id the game returned, never nil.
-- Also returns the unit id, as text.
local function idText(v)
	if type(v) == "number" and v % 1 == 0 then return string.format("%.0f", v) end
	return tostring(v)
end

local function readSlave()
	local okN, name = pcall(function() return api.Unit:UnitName("target") end)
	if not okN or type(name) ~= "string" or name == "" then return nil end
	local okI, id = pcall(function() return api.Unit:GetUnitId("target") end)
	if not okI or id == nil then return nil end
	local okB, info = pcall(function() return api.Unit:GetUnitInfoById(id) end)
	if okB and type(info) == "table" and info.type == "slave" then return name, idText(id) end
	return nil
end

local playerName = nil

local function getPlayerName()
	if playerName == nil then
		local ok, name = pcall(function() return api.Unit:UnitName("player") end)
		if ok and type(name) == "string" and name ~= "" then playerName = name end
	end
	return playerName
end

-- The target's owner, from the target frame's tooltip text ("Owner: Cawyn\n...", as
-- WorldSatNav reads a house's owner). A plain field read, no call. Returns the owner
-- (nil when the tooltip has no Owner line) and the tooltip text.
local function readOwner()
	local ok, frame = pcall(function() return ADDON:GetContent(UIC.TARGET_UNITFRAME) end)
	if not ok or type(frame) ~= "table" or type(frame.tooltipText) ~= "string" then return nil, nil end
	local text = frame.tooltipText
	local owner = string.match(text, "Owner:%s*([^\r\n]+)")
	if owner == nil then return nil, text end
	owner = string.gsub(owner, "%s+$", "")
	if owner == "" then return nil, text end
	return owner, text
end

-- A fitted part (sail, cannon...) can be targeted too, and is also type "slave". It must
-- never become a ship. It is named "<item>: <grade>" ("Growling Zephyr Square Mainsail:
-- Legendary"), so no name with a colon is a ship; in case a part is named as the plain
-- item, neither is the name of any item in the equipment window or in a ship's files.
local function hasItem(loadout, name)
	if not loadout or type(loadout.slots) ~= "table" then return false end
	for _, e in pairs(loadout.slots) do
		if e.name == name then return true end
	end
	return false
end

local function isPart(name)
	if string.find(name, ":", 1, true) then return true end
	local w = getWindow()
	local ew = w and w.equipWnd
	if type(ew) == "table" and type(ew.slots) == "table" then
		for _, widget in pairs(ew.slots) do
			if type(widget) == "table" and type(widget.info) == "table" and widget.info.name == name then
				return true
			end
		end
	end
	for _, s in pairs(ships) do
		if hasItem(s.lst, name) or hasItem(s.tgr, name) then return true end
	end
	return false
end

-- The targeted slave's name and unit id, when it is the player's: nil for anything
-- else, plus true when the target is another player's slave. A slave
-- whose tooltip names another owner is not the player's; one whose tooltip has no
-- Owner line is taken as the player's.
local function readTarget()
	local name, id = readSlave()
	if name == nil then return nil end
	local owner = readOwner()
	local me = getPlayerName()
	local mine = owner == nil or me == nil or string.lower(owner) == string.lower(me)
	if not mine then return nil, nil, true end
	if isPart(name) then return nil end
	return name, id
end

local function writeIndex()
	local list = {}
	for n in pairs(known) do list[n] = "yes" end
	writeFile(INDEX_PATH, { ships = list })
end

-- Adds a ship to index.dat (once).
local function register(name)
	if known[name] or isPart(name) then return end
	known[name] = true
	writeIndex()
end

-- Versions up to 1.0.1 could save a targeted part as a ship. Such an entry has the real
-- ship's kind, so the ship could no longer be told by its kind. Returns the names dropped.
local function dropParts()
	local parts = {}
	for name in pairs(known) do
		if isPart(name) then table.insert(parts, name) end
	end
	for _, name in ipairs(parts) do
		known[name] = nil
		ships[name] = nil
	end
	if #parts > 0 then writeIndex() end
	return parts
end

-- A ship's files, read from disk once per load.
local function ship(name)
	local s = ships[name]
	if s == nil then
		s = { lst = readFile(path(name, ".lst")) or false, tgr = readFile(path(name, ".tgr")) or false }
		ships[name] = s
		if s.lst or s.tgr then register(name) end
	end
	return s
end

-- Handfuls of Shatigon's Sand to restore a destroyed part, from its description
-- ("Restore with |nc;3 handfuls of Shatigon's Sand|r if destroyed..."), as text.
local function restoreCost(info)
	if type(info.description) ~= "string" then return nil end
	return string.match(info.description, "Restore with |nc;(%d+) handful")
end

-- Loadout: { ship, kind, slots = { ["0"] = { slot, name, grade, itemType, dead,
-- restore }, ... } }. An empty slot has only `slot`; `dead` is "true" only for a
-- destroyed part; `restore` is its sand cost. Everything is text: File:Write prints
-- numbers with %g. Only the slots the slave has are listed.
-- Returns nil, reason when there is no loadout: "no slots" (not a ship) or "unknown".
local function readLoadout(w, name, previous)
	local ew = w.equipWnd
	if type(ew) ~= "table" or type(ew.slots) ~= "table" then return nil, "unknown" end
	-- With no InitEquipment seen since load, which slots the slave has is unknown:
	-- take every slot if anything is fitted, else wait for a reading that tells.
	local fitted = false
	if slotHas == nil then
		for _, widget in pairs(ew.slots) do
			if type(widget) == "table" and type(widget.info) == "table" then fitted = true end
		end
		if not fitted then return nil, "unknown" end
	end
	local slots, count = {}, 0
	for _, widget in pairs(ew.slots) do
		local idx = type(widget) == "table" and tonumber(widget.slotType) or nil
		if idx ~= nil and slotHas ~= nil and not slotHas[idx] and type(widget.info) ~= "table" then
			idx = nil -- the slave has no such slot
		end
		if idx ~= nil then
			local key = tostring(idx)
			local info = widget.info
			local before = previous and previous.slots and previous.slots[key]
			local entry = {
				slot = slotNames[idx]
					or (type(info) == "table" and info.category ~= nil and tostring(info.category))
					or (before and before.slot)
					or ("Slot " .. (idx + 1)),
			}
			if type(info) == "table" then
				entry.name = tostring(info.name)
				entry.grade = tostring(info.grade)
				entry.itemType = tostring(info.itemType)
				entry.restore = restoreCost(info)
				if info.dead == true then entry.dead = "true" end
			end
			slots[key] = entry
			count = count + 1
		end
	end
	if count == 0 then return nil, "no slots" end
	return { ship = name, kind = shipKind or (previous and previous.kind) or "?", slots = slots }
end

local function slotAt(loadout, i)
	return loadout and loadout.slots and loadout.slots[tostring(i)] or nil
end

-- Same item (type and grade) in this slot of both loadouts.
local function sameSlot(a, b)
	local ta = a and a.itemType or nil
	local tb = b and b.itemType or nil
	if ta ~= tb then return false end
	if ta == nil then return true end
	return a.grade == b.grade
end

-- Slot index -> true for the slots where the equipment differs from the target; count.
local function diffOf(lst, tgr)
	local diff, count = {}, 0
	if not lst or not tgr then return diff, count end
	for i = 0, SLOT_COUNT - 1 do
		if not sameSlot(slotAt(lst, i), slotAt(tgr, i)) then
			diff[i] = true
			count = count + 1
		end
	end
	return diff, count
end

local function sameLoadout(a, b)
	if not a or not b then return false end
	for i = 0, SLOT_COUNT - 1 do
		if not sameSlot(slotAt(a, i), slotAt(b, i)) then return false end
	end
	return true
end

-- Slot names (they follow the ship's kind) and destroyed parts: not part of the
-- loadout, but kept up to date in the .lst file.
local function sameDetails(a, b)
	for i = 0, SLOT_COUNT - 1 do
		local sa, sb = slotAt(a, i), slotAt(b, i)
		if (sa and sa.slot) ~= (sb and sb.slot) then return false end
		if (sa and sa.dead) ~= (sb and sb.dead) then return false end
	end
	return true
end

local notShips = {} -- slave name -> true when its equipment window showed no slots

local function isShip(name)
	if name == nil or notShips[name] or isPart(name) then return false end
	local s = ship(name)
	if s.tgr then return true end
	if not s.lst or type(s.lst.slots) ~= "table" then return false end
	for _ in pairs(s.lst.slots) do return true end -- the sandbox has no next()
	return false
end

local function fittedCount(loadout)
	local n = 0
	if loadout and type(loadout.slots) == "table" then
		for _, e in pairs(loadout.slots) do
			if e.itemType ~= nil then n = n + 1 end
		end
	end
	return n
end

-- Reads the window into ship `name`'s .lst. `closed`: the window is closed and still
-- holds that ship's slots; then a reading that cannot be told, or one with nothing
-- fitted where something was (the slots cleared), is ignored. True when written.
local function capture(w, name, closed)
	if isPart(name) then return false end
	local s = ship(name)
	local loadout, why = readLoadout(w, name, s.lst or nil)
	if loadout == nil then
		if not closed and why == "no slots" and not notShips[name] then
			notShips[name] = true
			changed()
		end
		return false
	end
	if closed and s.lst and fittedCount(loadout) == 0 and fittedCount(s.lst) > 0 then return false end
	if notShips[name] then
		notShips[name] = nil
		changed()
	end
	if s.lst and sameLoadout(loadout, s.lst) and sameDetails(loadout, s.lst) and loadout.kind == s.lst.kind then
		return false
	end
	if writeFile(path(name, ".lst"), loadout) then
		register(name)
		s.lst = loadout
		lastShip = name
		changed()
		return true
	end
	return false
end

-- before(...) runs ahead of the game's function, after(result, ...) once it returns.
local function wrap(w, name, after, before)
	local orig = w[name]
	if type(orig) ~= "function" then return end
	wrapped[name] = orig
	-- The game's call runs exactly as made and unprotected; only ours is protected.
	w[name] = function(...)
		if before ~= nil then pcall(before, ...) end
		local a, b, c, d, e, f = orig(...)
		if after ~= nil then pcall(after, a, ...) end
		return a, b, c, d, e, f
	end
end

-- The ship for a window opened with no ship targeted (see the top of the file), and
-- how it was found; nil when it cannot be told.
local function untargetedShip(t)
	if hoverId ~= nil and hoverAt ~= nil and t - hoverAt <= HOVER_MS then
		local name = ids[hoverId]
		if name ~= nil and isShip(name) then return name, "mouseover" end
	end
	if shipKind == nil then return nil end
	local found = nil
	for name in pairs(known) do
		local s = ship(name)
		local kind = (s.lst and s.lst.kind) or (s.tgr and s.tgr.kind)
		if kind == shipKind and isShip(name) then
			if found ~= nil then return nil end -- two known ships of this kind
			found = name
		end
	end
	if found ~= nil then return found, "kind " .. shipKind end
	return nil
end

local function saveFleet()
	writeFile(FLEET_PATH, { scrolls = scrolls, state = spawn })
end

local function setSpawn(name, state)
	if name == nil or spawn[name] == state then return end
	spawn[name] = state
	if state == "out" then lastShip = name end -- the bar shows the ship last summoned
	saveFleet()
	changed()
end

-- Forgets a ship's unit id: it gets a new one when summoned again.
local function dropIds(name)
	for id, n in pairs(ids) do
		if n == name then ids[id] = nil end
	end
	seenAt[name] = nil
end

-- The ship whose scroll is this item type at this bag slot. Returns the ship and true
-- when the scroll was found by its type alone at another slot (it was moved), with
-- the saved slot unknown counting as not moved. nil when no ship, or two ships have
-- scrolls of this type and neither is at this slot.
local function scrollShip(itemType, slot)
	local byType, count = nil, 0
	for ship, sc in pairs(scrolls) do
		if sc.itemType == itemType then
			if sc.slot == slot then return ship, false end
			byType = ship
			count = count + 1
		end
	end
	if count ~= 1 then return nil, false end
	return byType, scrolls[byType].slot ~= nil
end

-- Records where a ship's scroll is in the bag.
local function noteSlot(ship, slot)
	local sc = scrolls[ship]
	if sc == nil or sc.slot == slot then return end
	sc.slot = slot
	saveFleet()
	changed()
end

-- A ship of the player's was identified (targeted, or its equipment window opened): it
-- is out, and it is the ship of the last summon when nothing says otherwise.
local function identified(name, t)
	if name == nil or not isShip(name) then return end
	setSpawn(name, "out")
	if summoned == nil then return end
	if t - summoned.t > LINK_MS then
		summoned = nil
		return
	end
	if scrolls[name] ~= nil then return end -- already linked to a scroll
	if scrollShip(summoned.itemType, summoned.slot) ~= nil then return end -- the scroll is linked
	if seenAt[name] ~= nil and seenAt[name] < summoned.t then return end -- was out before the summon
	scrolls[name] = { itemType = summoned.itemType, slot = summoned.slot, name = summoned.name }
	saveFleet()
	summoned = nil
	changed()
end

-- BAG_UPDATE(bag, slot): note it when the item there is a ship scroll.
local function onBag(bag, slot)
	if tonumber(bag) ~= 1 then return end
	slot = tonumber(slot)
	if slot == nil or slot < 1 or slot % 1 ~= 0 then return end
	local ok, info = pcall(function() return api.Bag:GetBagItemInfo(1, slot) end)
	if not ok or type(info) ~= "table" then return end
	if info.item_impl ~= "summon_slave" or info.category ~= "Ship" then return end
	table.insert(pending, { itemType = idText(info.itemType), name = tostring(info.name),
		slot = idText(slot), t = now() })
end

-- Ship scroll BAG_UPDATEs once SPAWN_PAIR_MS has passed: summoned, put away, or moved
-- in the bag (found at another slot than the one saved).
local function decideScrolls(t)
	local keep = {}
	for _, s in ipairs(pending) do
		if t - s.t < SPAWN_PAIR_MS then
			table.insert(keep, s)
		else
			local ship, moved = scrollShip(s.itemType, s.slot)
			local label = s.name .. " slot " .. s.slot .. (ship and (" (" .. ship .. ")") or "")
			if spawnAt ~= nil and math.abs(spawnAt - s.t) <= SPAWN_PAIR_MS then
				if ship ~= nil then
					noteSlot(ship, s.slot)
					dropIds(ship)
					setSpawn(ship, "out")
				else
					summoned = s
				end
			elseif moved then
				noteSlot(ship, s.slot)
			else
				if summoned ~= nil and summoned.itemType == s.itemType then summoned = nil end
				if ship ~= nil then
					noteSlot(ship, s.slot)
					dropIds(ship)
					setSpawn(ship, "away")
				end
			end
		end
	end
	pending = keep
end

-- Ships whose unit id is known: still there? A ship can have an old id from before it
-- was summoned again: it is out when any of its ids still looks up; failing ids are
-- dropped.
local function checkIds()
	local alive, checked = {}, {}
	for id, name in pairs(ids) do
		if isShip(name) then
			local ok, info = pcall(function() return api.Unit:GetUnitInfoById(id) end)
			if ok then
				checked[name] = true
				if type(info) == "table" and info.type == "slave" then
					alive[name] = true
				else
					ids[id] = nil
				end
			end
		end
	end
	for name in pairs(checked) do
		if alive[name] then
			setSpawn(name, "out")
		else
			seenAt[name] = nil
			setSpawn(name, "away")
		end
	end
end

local function onSlotEvent()
	rereadAt = now() + EVENT_DELAY_MS
end

local function listen()
	local ok, wnd = pcall(function() return api.Interface:CreateEmptyWindow("ShipGearEvents") end)
	if not ok or wnd == nil then
		diag.Error("event window", wnd)
		return
	end
	eventWnd = wnd
	pcall(function() eventWnd:Show(false) end)
	eventWnd:SetHandler("OnEvent", function(_, event, a, b)
		if event == EVENT then
			pcall(onSlotEvent)
		elseif event == SPAWN_EVENT then
			spawnAt = now()
		elseif event == BAG_EVENT then
			pcall(onBag, a, b)
		elseif event == "TARGET_OVER" and a == "unit" and b ~= nil then
			hoverId = idText(b)
			hoverAt = now()
		end
	end)
	eventWnd:RegisterEvent(EVENT)
	pcall(function() eventWnd:RegisterEvent("TARGET_OVER") end)
	pcall(function() eventWnd:RegisterEvent(SPAWN_EVENT) end)
	pcall(function() eventWnd:RegisterEvent(BAG_EVENT) end)
end

function tracker.OnLoad()
	local index = readFile(INDEX_PATH)
	if index ~= nil and type(index.ships) == "table" then
		for name in pairs(index.ships) do
			known[tostring(name)] = true
		end
		for name in pairs(known) do ship(name) end
	end
	local parts = dropParts()
	local fleet = readFile(FLEET_PATH)
	if fleet ~= nil then
		if type(fleet.scrolls) == "table" then
			for ship, sc in pairs(fleet.scrolls) do
				if type(sc) == "table" and sc.itemType ~= nil then
					scrolls[tostring(ship)] = { itemType = tostring(sc.itemType),
						slot = sc.slot and tostring(sc.slot) or nil, name = sc.name and tostring(sc.name) or nil }
				end
			end
		end
		if type(fleet.links) == "table" then -- 0.5.0: scroll item type -> ship, no slot
			for itemType, ship in pairs(fleet.links) do
				if scrolls[tostring(ship)] == nil then
					scrolls[tostring(ship)] = { itemType = tostring(itemType) }
				end
			end
		end
		if type(fleet.state) == "table" then
			for k, v in pairs(fleet.state) do spawn[tostring(k)] = tostring(v) end
		end
	end
	if #parts > 0 then
		for _, name in ipairs(parts) do
			scrolls[name] = nil
			spawn[name] = nil
		end
		saveFleet()
	end
	listen()
	local w = getWindow()
	if w == nil then
		diag.Error("equipment window", "not found; nothing will be tracked")
		return
	end
	wrap(w, "GetSlaveEquipSlotInfo", function(ret, _, idx)
		if type(idx) ~= "number" or type(ret) ~= "table" then return end
		if type(ret.name) == "string" then slotNames[idx] = ret.name end
		slotHas = slotHas or {}
		slotHas[idx] = ret.has == true or ret.itemInfo ~= nil
	end)
	-- A new slave's slots: forget the last one's before the game reads them (it may
	-- call GetSlaveEquipSlotInfo from inside InitEquipment).
	wrap(w, "InitEquipment", function(_, _, kind)
		if kind ~= nil then shipKind = tostring(kind) end
	end, function()
		slotHas = {}
		slotNames = {}
	end)
end

function tracker.OnUnload()
	local w = getWindow()
	if w ~= nil then
		for name, orig in pairs(wrapped) do
			w[name] = orig
		end
	end
	wrapped = {}
	openListener = nil
	if eventWnd ~= nil then
		pcall(function() eventWnd:ReleaseHandler("OnEvent") end)
		pcall(function() api.Interface:Free(eventWnd) end)
		eventWnd = nil
	end
	rereadAt = nil
end

-- fn(shipName) runs when the equipment window opens for a targeted ship.
function tracker.SetOpenListener(fn)
	openListener = fn
end

function tracker.Update()
	local t = now()
	local eventDue = rereadAt ~= nil and t >= rereadAt
	if not eventDue and t - lastTick < TICK_MS then return end
	lastTick = t
	if eventDue then rereadAt = nil end

	decideScrolls(t)
	if t - lastCheck >= CHECK_MS then
		lastCheck = t
		checkIds()
	end

	local target, targetId, foreign = readTarget()
	targetForeign = foreign == true
	if target ~= nil and targetId ~= nil and ids[targetId] == nil then
		ids[targetId] = target
		identified(target, t)
		seenAt[target] = seenAt[target] or t
	end
	if target ~= targetName then
		targetName = target
		if target ~= nil then
			if isShip(target) then lastShip = target end
		end
		changed()
	end

	local w = getWindow()
	local isOpen = isShown(w)
	if isOpen and not shown then
		windowShip = nil -- the window now holds this opening's slave, maybe not known
		bound = targetName
		boundBy = bound and "target" or nil
		if bound == nil and targetForeign then
			boundBy = "none"
		end
		openedAt = t
	elseif not isOpen and shown then
		bound = nil
		boundBy = nil
		rereadAt = nil
		changed()
	end
	shown = isOpen
	if isOpen and t - openedAt >= OPEN_DELAY_MS then
		-- Opened with a part targeted that only the filled window shows to be one.
		if bound ~= nil and isPart(bound) then bound, boundBy = nil, nil end
		-- Untargeted: decided once the window has opened, when InitEquipment has run.
		if boundBy == nil then
			bound, boundBy = untargetedShip(t)
			boundBy = boundBy or "none"
		end
		if bound ~= nil and boundBy ~= "shown" then
			boundBy = "shown"
			lastShip = bound
			changed()
			if openListener then
				local okL, errL = pcall(openListener, bound)
				if not okL then diag.Error("open listener", errL) end
			end
		end
		if bound ~= nil then
			capture(w, bound, false)
			identified(bound, t)
			windowShip = bound
		end
	end
	-- Closed: the window keeps the last ship's slots. If the game keeps them up to date
	-- (it calls the window's functions while closed), changes show up here.
	if not isOpen and windowShip ~= nil and w ~= nil and spawn[windowShip] ~= "away"
		and (eventDue or t - lastHidden >= HIDDEN_MS) then
		lastHidden = t
		capture(w, windowShip, true)
	end
end

-- Saves the ship's last seen equipment as its target loadout (<ship>.tgr).
function tracker.SaveTarget(name)
	local s = name and ships[name]
	if not s or not s.lst then return false end
	local copy = { ship = s.lst.ship, kind = s.lst.kind, slots = {} }
	for key, entry in pairs(s.lst.slots) do
		local e = {}
		for k, v in pairs(entry) do e[k] = v end
		e.dead = nil -- the target is what to fit, not the parts' condition
		copy.slots[key] = e
	end
	if not writeFile(path(name, ".tgr"), copy) then return false end
	s.tgr = copy
	register(name)
	changed()
	log("saved " .. name .. "'s target loadout")
	return true
end

-- What the UI shows:
--   ship     name of the ship shown (the targeted ship, else the one whose equipment
--            window is open, else the last one), or nil
--   targeted true when that ship is targeted or its equipment window is open
--   lst, tgr its loadouts (nil when there is no file)
--   canSave  targeted and its equipment has been seen
--   windowOpen true when that ship's equipment window is open
--   spawn    "out", "away" or nil (not known)
--   diff     slot index -> true for slots that differ from the target loadout
--   diffCount
--   dead     slot index -> true for destroyed parts (as last seen)
--   deadCount, deadNames (list of slot names), sand (total handfuls to restore them;
--            nil when a destroyed part's cost is unknown)
function tracker.State()
	local targetShip = isShip(targetName) and targetName or nil
	if targetShip == nil and shown and bound ~= nil and isShip(bound) then targetShip = bound end
	local name = targetShip
	if name == nil then
		-- No ship targeted: a ship that is out (the last one summoned or seen first).
		if lastShip ~= nil and spawn[lastShip] == "out" and isShip(lastShip) then
			name = lastShip
		else
			local out = {}
			for n, state in pairs(spawn) do
				if state == "out" and isShip(n) then table.insert(out, n) end
			end
			table.sort(out)
			name = out[1] or lastShip
		end
	end
	local st = { ship = name, targeted = targetShip ~= nil, diff = {}, diffCount = 0,
		dead = {}, deadCount = 0, deadNames = {}, sand = 0 }
	if name == nil then return st end
	local s = ship(name)
	st.lst = s.lst or nil
	st.tgr = s.tgr or nil
	st.canSave = st.targeted and st.lst ~= nil
	st.windowOpen = shown and bound == name
	st.spawn = spawn[name]
	for i = 0, SLOT_COUNT - 1 do
		local e = slotAt(st.lst, i)
		if e and e.dead == "true" then
			st.dead[i] = true
			st.deadCount = st.deadCount + 1
			table.insert(st.deadNames, tostring(e.slot))
			local cost = tonumber(e.restore)
			if cost == nil or st.sand == nil then st.sand = nil else st.sand = st.sand + cost end
		end
	end
	st.diff, st.diffCount = diffOf(st.lst, st.tgr)
	return st
end

-- Ship scrolls: list of { ship, itemType, slot, spawn }, for the bag labels.
function tracker.Scrolls()
	local list = {}
	for ship, sc in pairs(scrolls) do
		table.insert(list, { ship = ship, itemType = sc.itemType, slot = sc.slot, spawn = spawn[ship] })
	end
	return list
end

-- The ship whose scroll this is (item type and bag slot, as text), from the bag window;
-- records the slot when the scroll was moved. nil when not known.
function tracker.ScrollSeen(itemType, slot)
	local ship = scrollShip(itemType, slot)
	if ship ~= nil then noteSlot(ship, slot) end
	return ship
end

tracker.idText = idText

-- Every known ship whose equipment (as last seen) differs from its target loadout:
-- list of { ship, count }, sorted by name.
function tracker.Fleet()
	local list = {}
	for name, s in pairs(ships) do
		local _, count = diffOf(s.lst, s.tgr)
		if count > 0 then table.insert(list, { ship = name, count = count, spawn = spawn[name] }) end
	end
	table.sort(list, function(a, b) return a.ship < b.ship end)
	return list
end

-- Every known ship with destroyed parts (as last seen), out or not: list of
-- { ship, count, sand (nil when a part's cost is unknown), spawn }, sorted by name.
function tracker.FleetDead()
	local list = {}
	for name, s in pairs(ships) do
		local count, sand = 0, 0
		for i = 0, SLOT_COUNT - 1 do
			local e = slotAt(s.lst, i)
			if e and e.dead == "true" then
				count = count + 1
				local cost = tonumber(e.restore)
				if cost == nil or sand == nil then sand = nil else sand = sand + cost end
			end
		end
		if count > 0 then table.insert(list, { ship = name, count = count, sand = sand, spawn = spawn[name] }) end
	end
	table.sort(list, function(a, b) return a.ship < b.ship end)
	return list
end

tracker.SLOT_COUNT = SLOT_COUNT
tracker.DATA_DIR = DATA_DIR

return tracker
