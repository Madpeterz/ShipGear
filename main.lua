-- ShipGear: tracks the equipment fitted to your ships (the game calls them "slaves").
-- tracker.lua reads it from the game's ship equipment window and keeps the files in
-- ShipGear/.data; ui.lua shows it and saves a ship's target loadout. See DEVELOPMENT.md.
-- bagmarks.lua labels the ship scrolls in the bag. diag.lua reports errors.
local api = require("api")
local diag = require("ShipGear/diag")

local ShipGear = {
	name = "ShipGear",
	author = "Madpeter",
	version = "1.0.2",
	desc = "Tracks the equipment fitted to your ships"
}

diag.SetVersion(ShipGear.version)

-- A module that fails to load is recorded instead of taking the addon down silently.
local function load(name)
	local ok, mod = pcall(require, "ShipGear/" .. name)
	if ok and type(mod) == "table" then return mod end
	diag.Error("require " .. name, mod)
	return nil
end

local tracker = load("tracker")
local ui = load("ui")
local bagmarks = load("bagmarks")

local reportedError = false

local function log(text)
	pcall(function() api.Log:Info("[ShipGear] " .. text) end)
end

local function OnUpdate()
	local ok, err = pcall(tracker.Update)
	if ok then ok, err = pcall(ui.Update) end
	if ok and bagmarks ~= nil then ok, err = pcall(bagmarks.Update) end
	if not ok and not reportedError then
		reportedError = true
		diag.Error("update", err)
	end
end

local function OnLoad()
	log("Starting version " .. ShipGear.version)
	if tracker == nil or ui == nil then
		log("could not load; see ShipGear/data/errors.dat")
		return
	end
	local ok, err = pcall(tracker.OnLoad)
	if not ok then diag.Error("tracker load", err) end
	-- Opening a ship's equipment window brings up the ShipGear window.
	tracker.SetOpenListener(function() ui.Show(true) end)
	api.On("UPDATE", OnUpdate)
end

local function OnUnload()
	api.On("UPDATE", function() end)
	if tracker ~= nil then pcall(tracker.OnUnload) end
	if ui ~= nil then pcall(ui.Free) end
	if bagmarks ~= nil then pcall(bagmarks.Free) end
end

local function OnSettingToggle()
	if ui ~= nil then
		local ok, err = pcall(ui.Toggle)
		if not ok then diag.Error("toggle", err) end
	end
end

ShipGear.OnLoad = OnLoad
ShipGear.OnUnload = OnUnload
ShipGear.OnSettingToggle = OnSettingToggle

return ShipGear
