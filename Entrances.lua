-- MapMirror - a second, scalable copy of the world map.
-- Copyright (C) 2026 Robert
-- SPDX-License-Identifier: GPL-3.0-or-later
-- This program is free software: you can redistribute it and/or modify it under the terms of the GNU General Public
-- License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later
-- version. It is distributed WITHOUT ANY WARRANTY. See LICENSE.

-- Dungeon and raid entrances on the mirror.
--
-- Where the entrances come from (0.31: all of them are read and merged; doors two sources both draw are sorted out by
-- the order of precedence on the Sources page):
--   1. The game's own list, C_EncounterJournal.GetDungeonEntrancesForMap(). It is what Blizzard's own entrance layer
--      draws, so when that layer is on (Blizzard icons page) these are left to it and MapMirror draws nothing.
--   2. Questie's zone database (it knows where every dungeon's door is, it just never draws them). Read at run time,
--      nothing of it is copied here.
--   3. EntranceData.lua: a list of your own (see that file for the format).
-- `/mapmirror entrances` says which of them has what for the map on the mirror.

local ART = "Interface\\AddOns\\MapMirror\\Art\\"
local PIN = "MapMirrorEntrancePinTemplate"

-- style = the key of the kind's size / opacity ("ent:<style>") and of its switch (MapMirrorDB.hiddenEntrances)
local KINDS = {
	dungeon = { style = "dungeon", label = "Dungeon entrance", atlas = "Dungeon", file = ART .. "entrance_dungeon", size = 22 },
	raid    = { style = "raid",    label = "Raid entrance",    atlas = "Raid",    file = ART .. "entrance_raid",    size = 22 },
	-- not an entrance: the game's flight points, drawn by MapMirror only when the game's own flight layer draws none (see CheckFlight)
	flight  = { style = "flight",  label = "Flight point",     atlas = "TaxiNode_Neutral", file = "Interface\\Minimap\\Tracking\\FlightMaster", size = 20 },
}

-- raids, by name with everything but letters and digits taken out ("Onyxia's Lair" -> "onyxiaslair"); anything else is a dungeon
local RAIDS = {}
for _, name in ipairs({
	"Molten Core", "Blackwing Lair", "Onyxia's Lair", "Zul'Gurub", "Ruins of Ahn'Qiraj", "Temple of Ahn'Qiraj", "Naxxramas",
	"Karazhan", "Gruul's Lair", "Magtheridon's Lair", "Serpentshrine Cavern", "Tempest Keep", "The Eye", "Hyjal Summit",
	"Black Temple", "Sunwell Plateau", "Ulduar", "Trial of the Crusader", "Icecrown Citadel", "Vault of Archavon",
	"The Obsidian Sanctum", "The Eye of Eternity", "Ruby Sanctum", "Blackwing Descent", "The Bastion of Twilight",
	"Throne of the Four Winds", "Firelands", "Baradin Hold", "Dragon Soul", "Mogu'shan Vaults", "Heart of Fear",
	"Terrace of Endless Spring", "Throne of Thunder", "Siege of Orgrimmar",
}) do
	RAIDS[(name:lower():gsub("^the%s+", ""):gsub("[^%w]", ""))] = true
end

local function Norm(name)
	name = tostring(name or ""):lower():gsub("^the%s+", "")
	return (name:gsub("[^%w]", ""))
end

local function DB() return _G.MapMirrorDB end

local function KindOfName(name)
	return RAIDS[Norm(name)] and "raid" or "dungeon"
end

local function Safe(fn, ...)
	local ok, a, b, c = pcall(fn, ...)
	if ok then return a, b, c end
end

----------------------------------------------------------------------
-- sources
----------------------------------------------------------------------

local MIN_GAP = 0.012   -- two entrances closer than this (of the map's width) are the same door

-- 1. the game's own list
local function FromGame(mapID)
	local out = {}
	local api = C_EncounterJournal and C_EncounterJournal.GetDungeonEntrancesForMap
	if not api then return out end
	local list = Safe(api, mapID)
	for _, info in ipairs(type(list) == "table" and list or {}) do
		local pos = info.position
		local x, y
		if type(pos) == "table" then
			if pos.GetXY then x, y = pos:GetXY() else x, y = pos.x, pos.y end
		end
		if type(x) == "number" and type(y) == "number" then
			local atlas = info.atlasName
			local kind = (type(atlas) == "string" and atlas:lower():find("raid", 1, true)) and "raid" or KindOfName(info.name)
			out[#out + 1] = { x = x, y = y, name = info.name, kind = kind, source = "the game", atlas = atlas }
		end
	end
	return out
end

-- The game's flight points for a map (C_TaxiMap). Only used by CheckFlight below, as a fallback.
local function FromFlight(mapID)
	local out = {}
	local api = C_TaxiMap and C_TaxiMap.GetTaxiNodesForMap
	if not api then return out end
	local list = Safe(api, mapID)
	for _, n in ipairs(type(list) == "table" and list or {}) do
		local pos = n.position
		local x, y
		if type(pos) == "table" then
			if pos.GetXY then x, y = pos:GetXY() else x, y = pos.x, pos.y end
		end
		if type(x) == "number" and type(y) == "number" then
			out[#out + 1] = { x = x, y = y, name = n.name, kind = "flight", source = "the game (flight points)", atlas = n.atlasName, styleKey = "bz:flight" }
		end
	end
	return out
end

-- 2. Questie's zone database: ZoneDB.GetDungeonLocation(dungeonAreaID) = { { zoneAreaID, x, y }, ... } (x, y in percent)
local questieIndex      -- mapID -> list of entries; built once
local questieNote

local function ZoneDB()
	local loader = _G.QuestieLoader
	local modules = type(loader) == "table" and loader._modules
	local z = type(modules) == "table" and modules.ZoneDB
	if type(z) == "table" then return z end
end

local zoneMapByName
local function MapOfZoneArea(z, areaID)
	-- Questie can turn an area id into a map id itself
	for _, fname in ipairs({ "GetUiMapIdByAreaId", "GetUiMapIDByAreaID" }) do
		local fn = z[fname]
		if type(fn) == "function" then
			local id = Safe(fn, z, areaID)
			if type(id) ~= "number" then id = Safe(fn, areaID) end
			if type(id) == "number" and id > 0 then return id end
		end
	end
	-- otherwise by the zone's name
	if not zoneMapByName then
		zoneMapByName = {}
		if C_Map and C_Map.GetMapInfo then
			for mapID = 1, 5000 do
				local info = C_Map.GetMapInfo(mapID)
				if info and info.mapType == 3 and type(info.name) == "string" then
					local n = Norm(info.name)
					if not zoneMapByName[n] then zoneMapByName[n] = mapID end
				end
			end
		end
	end
	local name = C_Map and C_Map.GetAreaInfo and Safe(C_Map.GetAreaInfo, areaID)
	return name and zoneMapByName[Norm(name)] or nil
end

local function BuildQuestie()
	questieIndex = {}
	local z = ZoneDB()
	if not z then questieNote = "Questie's zone database isn't loaded"; return end
	local get
	for _, fname in ipairs({ "GetDungeonLocation", "GetDungeonLocations" }) do
		if type(z[fname]) == "function" then get = z[fname]; break end
	end
	if not get then questieNote = "Questie's ZoneDB has no GetDungeonLocation"; return end

	local found = 0
	for areaID = 1, 6000 do
		local locs = Safe(get, z, areaID)
		if type(locs) ~= "table" then locs = Safe(get, areaID) end
		if type(locs) == "table" then
			local name = C_Map and C_Map.GetAreaInfo and Safe(C_Map.GetAreaInfo, areaID)
			for _, loc in ipairs(locs) do
				local zoneArea, x, y = loc[1], loc[2], loc[3]
				if type(zoneArea) == "number" and type(x) == "number" and type(y) == "number" then
					local mapID = MapOfZoneArea(z, zoneArea)
					if mapID then
						local list = questieIndex[mapID]
						if not list then list = {}; questieIndex[mapID] = list end
						list[#list + 1] = { x = x / 100, y = y / 100, name = name or "Dungeon", kind = KindOfName(name), source = "Questie" }
						found = found + 1
					end
				end
			end
		end
	end
	questieNote = found > 0 and (found .. " entrances read from Questie") or "Questie's ZoneDB answered, but with no entrances (a different layout than expected)"
end

local function FromQuestie(mapID)
	if not questieIndex then Safe(BuildQuestie) end
	return (questieIndex and questieIndex[mapID]) or {}
end

-- 3. EntranceData.lua: { map = <uiMapID or a zone's name>, x, y (percent), name, raid = true | nil }
local dataIndex
local function FromData(mapID)
	if not dataIndex then
		dataIndex = {}
		local names
		for _, e in ipairs(_G.MapMirrorEntranceData or {}) do
			local id = e.map
			if type(id) == "string" then
				if not names then
					names = {}
					for m = 1, 5000 do
						local info = C_Map and C_Map.GetMapInfo and C_Map.GetMapInfo(m)
						if info and info.mapType == 3 and type(info.name) == "string" and not names[Norm(info.name)] then names[Norm(info.name)] = m end
					end
				end
				id = names[Norm(id)]
			end
			if type(id) == "number" and type(e.x) == "number" and type(e.y) == "number" then
				local list = dataIndex[id]
				if not list then list = {}; dataIndex[id] = list end
				list[#list + 1] = { x = e.x / 100, y = e.y / 100, name = e.name or "Dungeon", kind = e.raid and "raid" or KindOfName(e.name), source = "EntranceData.lua" }
			end
		end
	end
	return dataIndex[mapID] or {}
end

-- What to draw on a map: every source is read and the lists are merged (the game's list only when Blizzard's own
-- entrance layer is off; when it is on, Blizzard draws those itself). Before 0.31 the game's list, when it had
-- anything for the map, hid every other source, so a zone whose door the game lists only once (Hyjal: a dungeon
-- and a raid) lost the other. Doors that two sources both draw are sorted out afterwards by the order of
-- precedence (Sources page): the pin from the lower source is hidden.
local function Collect(mapID)
	local blizzard = _G.MapMirrorBlizzardDrawsEntrances and _G.MapMirrorBlizzardDrawsEntrances()
	local db = DB()
	local lists = {}
	if not blizzard then lists[#lists + 1] = FromGame(mapID) end
	if not (db and db.hiddenOwners and db.hiddenOwners.Questie) then lists[#lists + 1] = FromQuestie(mapID) end
	lists[#lists + 1] = FromData(mapID)
	local out = {}
	for _, list in ipairs(lists) do
		for _, e in ipairs(list) do
			-- the same door from two lists, here: keep the first (a different dungeon at one door, Blackrock say, stays)
			local dup = false
			for _, o in ipairs(out) do
				if o.kind == e.kind then
					local dx, dy = math.abs(o.x - e.x), math.abs(o.y - e.y)
					if (Norm(o.name) == Norm(e.name) and dx < MIN_GAP and dy < MIN_GAP) or (dx < MIN_GAP / 3 and dy < MIN_GAP / 3) then dup = true; break end
				end
			end
			if not dup then out[#out + 1] = e end
		end
	end
	return out, "the game / Questie / EntranceData.lua", #out, blizzard
end

function MapMirrorEntrancesFor(mapID)
	local c = cache[mapID]
	if c == nil then
		c = Collect(mapID)
		cache[mapID] = c
	end
	return c
end

-- a new Questie / data / setting: forget what was worked out
function MapMirrorEntrancesReset()
	cache = {}
	questieIndex, dataIndex = nil, nil
end

-- for /mapmirror entrances
function MapMirrorEntranceReport(mapID)
	local lines = {}
	local db = DB()
	lines[#lines + 1] = ("entrances %s; map %s"):format(db and db.entrances and "on" or "off", tostring(mapID))
	local api = C_EncounterJournal and C_EncounterJournal.GetDungeonEntrancesForMap
	lines[#lines + 1] = ("the game's list: %s"):format(api and (#FromGame(mapID) .. " here") or "not on this client")
	if _G.MapMirrorBlizzardDrawsEntrances then
		lines[#lines + 1] = "Blizzard's own entrance layer on the mirror: " .. (_G.MapMirrorBlizzardDrawsEntrances() and "on (so the game's entrances are left to it)" or "off")
	end
	if not questieIndex then Safe(BuildQuestie) end
	lines[#lines + 1] = ("Questie: %s; %d on this map"):format(questieNote or "?", #FromQuestie(mapID))
	lines[#lines + 1] = ("EntranceData.lua: %d on this map"):format(#FromData(mapID))
	lines[#lines + 1] = ("the game's flight points for this map: %d (MapMirror draws them itself only if the game's flight layer draws none)"):format(#FromFlight(mapID))
	local list = MapMirrorEntrancesFor(mapID)
	lines[#lines + 1] = ("drawn by MapMirror: %d"):format(#list)
	for i, e in ipairs(list) do
		if i > 12 then lines[#lines + 1] = "..."; break end
		lines[#lines + 1] = ("  %s (%s, %s) at %.1f, %.1f"):format(tostring(e.name), e.kind, e.source, e.x * 100, e.y * 100)
	end
	return lines
end

----------------------------------------------------------------------
-- the pin
----------------------------------------------------------------------

MapMirrorEntrancePinMixin = CreateFromMixins(MapCanvasPinMixin)

function MapMirrorEntrancePinMixin:OnLoad()
	self:UseFrameLevelType("PIN_FRAME_LEVEL_AREA_POI")
	self:SetScalingLimits(1, 1.0, 1.2)
	if self.SetIgnoreGlobalPinScale then self:SetIgnoreGlobalPinScale(true) end
end

local function HasAtlas(atlas)
	return atlas and C_Texture and C_Texture.GetAtlasInfo and C_Texture.GetAtlasInfo(atlas) and true or false
end

function MapMirrorEntrancePinMixin:OnAcquired(entry, x, y, size)
	self.entry = entry
	self.mmBase = size
	self.mmKey = entry.styleKey or ("ent:" .. KINDS[entry.kind].style)
	-- for the order of precedence (MapMirror.lua, Ext.ApplyPrecedence)
	local src = entry.source
	self.mmSrc = (src == "Questie" and "questie") or ((type(src) == "string" and src:find("^the game")) and "blizzard") or "other"
	self.mmCat = entry.kind == "flight" and "flight" or ("entrance:" .. entry.kind)
	self:SetPosition(x, y)
	local kind = KINDS[entry.kind]
	local atlas = HasAtlas(entry.atlas) and entry.atlas or (HasAtlas(kind.atlas) and kind.atlas) or nil
	if atlas then
		self.icon:SetAtlas(atlas)
	else
		self.icon:SetTexture(kind.file)
	end
	self:ApplyStyle()
end

function MapMirrorEntrancePinMixin:ApplyStyle()
	local base = self.mmBase
	if not base then return end
	local size, alpha = MapMirrorPinStyle(self.mmKey)
	self:SetSize(base * size, base * size)
	self.icon:SetAlpha(alpha)
end

function MapMirrorEntrancePinMixin:OnReleased()
	self.entry = nil
	self.mmBase, self.mmKey, self.mmSrc, self.mmCat = nil, nil, nil, nil
	if MapCanvasPinMixin.OnReleased then MapCanvasPinMixin.OnReleased(self) end
end

function MapMirrorEntrancePinMixin:OnMouseEnter()
	local e = self.entry
	if not e then return end
	GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
	GameTooltip:AddLine(e.name or KINDS[e.kind].label, 1, 0.82, 0)
	GameTooltip:AddLine(KINDS[e.kind].label, 0.8, 0.8, 0.8)
	if e.description and e.description ~= "" then GameTooltip:AddLine(e.description, 1, 1, 1, true) end
	GameTooltip:AddLine("Entrance added by MapMirror (" .. tostring(e.source) .. ")", 0.5, 0.5, 0.5)
	GameTooltip:Show()
end

function MapMirrorEntrancePinMixin:OnMouseLeave()
	GameTooltip:Hide()
end

----------------------------------------------------------------------
-- the provider
----------------------------------------------------------------------

MapMirrorEntranceProviderMixin = CreateFromMixins(MapCanvasDataProviderMixin)

function MapMirrorEntranceProviderMixin:RemoveAllData()
	local map = self:GetMap()
	if map then map:RemoveAllPinsByTemplate(PIN) end
end

function MapMirrorEntranceProviderMixin:RefreshAllData()
	local map = self:GetMap()
	if not map then return end
	map:RemoveAllPinsByTemplate(PIN)
	local db = DB()
	if not (db and db.entrances) then return end
	local mapID = map:GetMapID()
	if not mapID then return end
	local hidden = db.hiddenEntrances or {}
	for _, e in ipairs(MapMirrorEntrancesFor(mapID)) do
		local kind = KINDS[e.kind]
		if kind and not hidden[kind.style] then
			map:AcquirePin(PIN, e, e.x, e.y, kind.size)
		end
	end
	-- the game's own flight layer gets a moment to draw, then CheckFlight sees whether it did
	C_Timer.After(0.8, function() Safe(self.CheckFlight, self) end)
end

-- Blizzard's flight points are drawn by the game's own provider (Blizzard icons page, "Flight points"). When that
-- provider is on the mirror and ticked but draws nothing while the game's taxi list has points for this map, draw
-- them here instead (same tick, size and opacity: the "bz:flight" row).
function MapMirrorEntranceProviderMixin:CheckFlight()
	local map = self:GetMap()
	local db = DB()
	if not (map and map.IsShown and map:IsShown() and db and db.poi and not (db.hiddenBlizz and db.hiddenBlizz.flight)) then return end
	local mapID = map:GetMapID()
	if not mapID then return end
	local old = {}
	for pin in map:EnumerateAllPins() do
		if pin.entry and pin.entry.kind == "flight" then old[#old + 1] = pin end
	end
	for _, pin in ipairs(old) do map:RemovePin(pin) end
	if type(map.pinPools) == "table" then
		for template, pool in pairs(map.pinPools) do
			if type(template) == "string" and not template:find("^MapMirror") and pool.EnumerateActive then
				local t = template:lower()
				if t:find("flight", 1, true) or t:find("taxi", 1, true) then
					for _ in pool:EnumerateActive() do return end   -- the game's layer is drawing: nothing to do
				end
			end
		end
	end
	for _, e in ipairs(FromFlight(mapID)) do
		map:AcquirePin(PIN, e, e.x, e.y, KINDS.flight.size)
	end
	if _G.MapMirrorPrecedenceSoon then _G.MapMirrorPrecedenceSoon() end
end

function MapMirrorEntranceProviderMixin:OnMapChanged()
	self:RefreshAllData()
end
