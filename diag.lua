-- ShipGear errors: shown in chat (api.Log reaches only the chat window) and kept in
-- ShipGear/data/errors.dat so they can be read after the session.
local api = require("api")

local diag = {}

local PATH = "ShipGear/data/errors.dat"
local MAX_ERRORS = 20

local errors = nil
local version = "?"

local function now()
	local ok, t = pcall(function() return api.Time:GetUiMsec() end)
	if ok and type(t) == "number" then return string.format("%.0f", t) end
	return "?"
end

function diag.SetVersion(v)
	version = tostring(v)
end

function diag.Error(where, err)
	if errors == nil then errors = {} end
	if #errors >= MAX_ERRORS then return end
	table.insert(errors, where .. ": " .. tostring(err) .. " @" .. now())
	pcall(function() api.File:Write(PATH, { version = version, errors = errors }) end)
	pcall(function() api.Log:Err("[ShipGear] " .. where .. ": " .. tostring(err)) end)
end

return diag
