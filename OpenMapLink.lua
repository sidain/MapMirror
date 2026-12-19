-- MapMirror - a second, scalable copy of the world map.
-- Copyright (C) 2026 Robert
-- SPDX-License-Identifier: GPL-3.0-or-later
-- This program is free software: you can redistribute it and/or modify it under the terms of the GNU General Public
-- License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later
-- version. It is distributed WITHOUT ANY WARRANTY. See LICENSE.

--[[
	OpenMap / OpenMapPlus integration (optional)
	--------------------------------------------
	OpenMapPlus (a fork of OpenMap) is read the same way: the setting openMapSource chooses which of the two supplies
	the data (see SOURCES below). Wherever this file says OpenMap for the data it reads, it means the one in use.

	OpenMap (openmap-world/openmap, by jiforever) is a seamless world-map addon for WoW Forever. It keeps
	its code and data in the addon's own namespace, which it publishes as the global `OpenMap`, so this file
	reads what it needs from there:

	  * friends and guild  - nothing is read from OpenMap: its users share where they are as addon
	                         messages (prefix "OpenMapLoc"), and this listens for the same messages, so
	                         the dots show up even without OpenMap installed on this side.
	  * unexplored areas   - OpenMap.MapReveal: the pictures of every zone's explored-area pieces. The ones
	                         the client doesn't list as explored are the unexplored ones.
	  * dungeon maps       - OpenMap.MapDungeonMaps / MapDungeonDrawn / MapDungeonMinimap (the floors) and
	                         OpenMap.MapDungeonBosses (where each boss is on a floor).

	Dungeon Journal (ForeverDungeonJournal, optional) is a second source for dungeon floors and bosses. Its
	global `ForeverDungeonJournal_NS` holds DUNGEON_MAPS (floor pictures and boss positions as fractions of
	that art) and INSTANCE_ID_TO_DUNGEON. It is only read at run time and none of its data or pictures are
	copied here. It is used for a dungeon when OpenMap has no boss list for it (The Drowned City, for one),
	and then its own art is drawn too, because its boss positions only fit its own pictures. The dungeon is
	asked of Dungeon Journal itself first (its CurrentDungeon(), the same call OpenMap uses), then found by
	instance ID, then by name.

	Everything is looked up when it's used and skipped if it isn't there, so an OpenMap update that renames
	or removes a table costs that one option, not the addon. These are OpenMap's internals, not its public
	API (OpenMapAPI), which has no friends or reveal data.
]]

local OM = {}
MapMirrorOpenMap = OM

local function IsSecret(value)
	return issecretvalue ~= nil and issecretvalue(value) or false
end

local function Safe(fn, ...)
	local ok, a, b, c, d = pcall(fn, ...)
	if ok and not IsSecret(a) then return a, b, c, d end
end

local function DB()
	return MapMirrorDB
end

----------------------------------------------------------------------
-- OpenMap's data
----------------------------------------------------------------------

-- Two addons can supply this: OpenMap (global `OpenMap`, saved settings OpenMapDB) and OpenMapPlus, its fork
-- (global `OpenMapPlus`, OpenMapPlusDB). Both keep the same data tables (MapReveal, MapDungeonMaps, MapDungeonDrawn,
-- MapDungeonMinimap, MapDungeonBosses). OpenMapPlus also has MapDungeonPainted (the painted floors of dungeons the game
-- has no map of). The setting openMapSource picks one; "auto" takes OpenMapPlus when it is loaded.
local SOURCES = {
	openmapplus = { global = "OpenMapPlus", saved = "OpenMapPlusDB", label = "OpenMapPlus" },
	openmap     = { global = "OpenMap",     saved = "OpenMapDB",     label = "OpenMap" },
}

-- set while a dungeon lookup runs with the dungeon map source forced to "openmap" / "openmapplus" (dungeonMapSource)
local dungeonOverride

function OM.SourceKey()
	local db = DB()
	local want = dungeonOverride or (db and db.openMapSource) or "auto"
	if SOURCES[want] then return want end
	if type(_G.OpenMapPlus) == "table" then return "openmapplus" end
	if type(_G.OpenMap) == "table" then return "openmap" end
end

local function OpenMapNS()
	local key = OM.SourceKey()
	local ns = key and _G[SOURCES[key].global]
	return type(ns) == "table" and ns or nil
end

-- "OpenMapPlus" / "OpenMap" for the one in use, nil if neither is loaded
function OM.SourceLabel()
	local key = OM.SourceKey()
	return key and OpenMapNS() and SOURCES[key].label or nil
end

function OM.SetSource(key)
	local db = DB()
	if not db then return end
	db.openMapSource = (key == "openmap" or key == "openmapplus") and key or "auto"
	OM.floor, OM.autoFloor = {}, {}     -- (a different addon's floors: find the floor again)
end

-- the chosen addon's saved "worldmap" settings (read only), or nil
function OM.SavedWorldmap()
	local key = OM.SourceKey()
	local saved = key and _G[SOURCES[key].saved]
	local worldmap = type(saved) == "table" and saved.worldmap
	return type(worldmap) == "table" and worldmap or nil
end

function OM.Data(name)
	local ns = OpenMapNS()
	return ns and ns[name] or nil
end

function OM.Version()
	local ns = OpenMapNS()
	return ns and ns.version or nil
end

function OM.HasReveal()
	return type(OM.Data("MapReveal")) == "table" and C_Map ~= nil and C_MapExplorationInfo ~= nil
end

-- Dungeon Journal's namespace, if it is loaded (its dungeon maps are only read, never copied)
local function DJNS()
	local ns = _G.ForeverDungeonJournal_NS
	return type(ns) == "table" and ns or nil
end

function OM.HasDJ()
	local ns = DJNS()
	return ns ~= nil and type(ns.DUNGEON_MAPS) == "table"
end

function OM.HasDungeons()
	return type(OM.Data("MapDungeonMaps")) == "table" or type(OM.Data("MapDungeonDrawn")) == "table"
		or type(OM.Data("MapDungeonMinimap")) == "table" or OM.HasDJ()
end

function OM.HasPeople()
	return C_ChatInfo ~= nil and C_ChatInfo.RegisterAddonMessagePrefix ~= nil
end


----------------------------------------------------------------------
-- friends and guild: listening for OpenMap's location messages
----------------------------------------------------------------------
-- The messages (tab-separated): "L1 uiMapID x y class level" and "L0" (stopped sharing). Guild members
-- send them on the GUILD channel, friends by whisper (or Battle.net game data).
-- Only guild messages and friends' are taken, as OpenMap does.

local PREFIX = "OpenMapLoc"
local GONE_AFTER = 150     -- seconds without word before someone's dot goes (OpenMap's own figure)

local live = {}            -- "name-realm" -> { name, map, x, y, class, level, guild, friend, at }
OM.live = live

if C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix then
	pcall(C_ChatInfo.RegisterAddonMessagePrefix, PREFIX)
end

local function Plain(realm)
	return ((realm or ""):gsub("[%s%-']", "")):lower()
end

local function MyRealm()
	local realm = Safe(GetNormalizedRealmName)
	if type(realm) ~= "string" or realm == "" then
		realm = Safe(GetRealmName)
	end
	return type(realm) == "string" and realm or ""
end

-- "Name" or "Name-Realm" -> a key, the name to show, and whether it's you
local function Identify(from)
	if IsSecret(from) or type(from) ~= "string" or from == "" then return end
	local name, realm = from:match("^([^%-]+)%-(.+)$")
	name = name or from
	local realmKey = Plain(realm or MyRealm())
	local me = Safe(UnitName, "player")
	local isMe = (name == me) and (not realm or realmKey == Plain(MyRealm()))
	return name .. "-" .. realmKey, name, isMe
end

local function IsFriendName(from)
	if not (C_FriendList and C_FriendList.GetFriendInfo) then return false end
	local short = from:match("^[^%-]+") or from
	for _, who in ipairs({ from, short }) do
		local ok, info = pcall(C_FriendList.GetFriendInfo, who)
		if ok and type(info) == "table" then return true end
	end
	return false
end

local function Heard(key, name, text, guild, friend)
	local kind, m, x, y, class, level = strsplit("\t", text, 6)
	if kind == "L0" then
		live[key] = nil
		return
	end
	if kind ~= "L1" then return end
	m, x, y = tonumber(m), tonumber(x), tonumber(y)
	if not (m and x and y) or x < 0 or x > 1 or y < 0 or y > 1 then return end
	local previous = live[key]
	live[key] = {
		name = name, map = m, x = x, y = y,
		class = class and class:match("^%u+$") or nil,
		level = tonumber(level),
		guild = guild or (previous and previous.guild) or false,
		friend = friend or (previous and previous.friend) or false,
		at = GetTime(),
	}
end

-- what has reached the listener, for /mapmirror people
local seen = { total = 0, GUILD = 0, WHISPER = 0, other = 0, bn = 0, ownEcho = 0, whisperNotFriend = 0, badName = 0, bnRejected = 0 }
OM.seen = seen

local function OnAddonMessage(prefix, text, channel, from)
	if prefix ~= PREFIX or IsSecret(text) or IsSecret(channel) or type(text) ~= "string" then return end
	seen.total = seen.total + 1
	if channel ~= "GUILD" and channel ~= "WHISPER" then seen.other = seen.other + 1 return end
	seen[channel] = seen[channel] + 1
	local key, name, isMe = Identify(from)
	if not key then seen.badName = seen.badName + 1 return end
	if isMe then seen.ownEcho = seen.ownEcho + 1 return end
	if channel == "GUILD" then
		Heard(key, name, text, true, false)
	elseif IsFriendName(from) then      -- a whisper only from a friend
		Heard(key, name, text, false, true)
	else
		seen.whisperNotFriend = seen.whisperNotFriend + 1
	end
end

local function OnBattleNetMessage(prefix, text, _, id)
	if prefix ~= PREFIX or IsSecret(text) or IsSecret(id) or type(text) ~= "string" or type(id) ~= "number" then return end
	OM.seen.bn = OM.seen.bn + 1
	local info = C_BattleNet and C_BattleNet.GetGameAccountInfoByID and Safe(C_BattleNet.GetGameAccountInfoByID, id)
	if type(info) ~= "table" or IsSecret(info.characterName) or type(info.characterName) ~= "string" then return end
	-- (the other faction's place is never shown)
	local mine, mineLocal = Safe(UnitFactionGroup, "player")
	if not mine or (info.factionName ~= mine and info.factionName ~= mineLocal) then return end
	local full = info.characterName
	if type(info.realmName) == "string" and info.realmName ~= "" and not IsSecret(info.realmName) then
		full = full .. "-" .. info.realmName
	end
	local key, name, isMe = Identify(full)
	if not key or isMe then return end
	Heard(key, name, text, false, true)
end

local listener = CreateFrame("Frame")
listener:RegisterEvent("CHAT_MSG_ADDON")
listener:RegisterEvent("BN_CHAT_MSG_ADDON")
listener:SetScript("OnEvent", function(_, event, ...)
	local db = DB()
	if not db then return end
	if event == "CHAT_MSG_ADDON" then
		OnAddonMessage(...)
	else
		OnBattleNetMessage(...)
	end
end)

-- where a shared place is on the map the mirror shows (the same map, or one the place also lies on)
local function PositionOn(mapID, p)
	if p.map == mapID then return p.x, p.y end
	local ok, continent, world = pcall(C_Map.GetWorldPosFromMapPos, p.map, CreateVector2D(p.x, p.y))
	if not (ok and continent and world) then return end
	local ok2, _, pos = pcall(C_Map.GetMapPosFromWorldPos, continent, world, mapID)
	if ok2 and pos and pos.x >= 0 and pos.x <= 1 and pos.y >= 0 and pos.y <= 1 then
		return pos.x, pos.y
	end
end

local PERSON_PIN = "MapMirrorOpenMapPersonPinTemplate"

MapMirrorOpenMapPeopleProviderMixin = CreateFromMixins(MapCanvasDataProviderMixin)

function MapMirrorOpenMapPeopleProviderMixin:StartTicker()
	if self.ticker or not (C_Timer and C_Timer.NewTicker) then return end
	self.ticker = C_Timer.NewTicker(2, function()
		if self:GetMap() then
			pcall(self.RefreshAllData, self)
		end
	end)
end

function MapMirrorOpenMapPeopleProviderMixin:StopTicker()
	if self.ticker then
		self.ticker:Cancel()
		self.ticker = nil
	end
end

function MapMirrorOpenMapPeopleProviderMixin:OnAdded(map)
	MapCanvasDataProviderMixin.OnAdded(self, map)
	if map:IsShown() then self:StartTicker() end
end

function MapMirrorOpenMapPeopleProviderMixin:OnRemoved(map)
	self:StopTicker()
	MapCanvasDataProviderMixin.OnRemoved(self, map)
end

function MapMirrorOpenMapPeopleProviderMixin:OnShow()
	self:StartTicker()
end

function MapMirrorOpenMapPeopleProviderMixin:OnHide()
	self:StopTicker()
end

function MapMirrorOpenMapPeopleProviderMixin:RemoveAllData()
	local map = self:GetMap()
	if map then
		map:RemoveAllPinsByTemplate(PERSON_PIN)
	end
end

function MapMirrorOpenMapPeopleProviderMixin:RefreshAllData()
	local map = self:GetMap()
	if not map then return end
	-- (acquiring a pin makes protected calls; in combat the pins already there are left as they are)
	if InCombatLockdown and InCombatLockdown() then return end
	map:RemoveAllPinsByTemplate(PERSON_PIN)
	local db = DB()
	local mapID = map:GetMapID()
	if not (db and mapID) then return end
	-- in an instance, a friend's world position on a picture that isn't the real dungeon map means nothing
	if _G.MapMirrorPositionsReal and not _G.MapMirrorPositionsReal() then return end

	local now = GetTime()
	for key, p in pairs(live) do
		if now - p.at > GONE_AFTER then
			live[key] = nil
		elseif (p.friend and db.openMapFriends) or (p.guild and db.openMapGuild) then
			-- (your party and raid are on the map already: Blizzard's own dots)
			local grouped = (UnitInParty and Safe(UnitInParty, p.name)) or (UnitInRaid and Safe(UnitInRaid, p.name))
			if not grouped then
				local x, y = PositionOn(mapID, p)
				if x then
					map:AcquirePin(PERSON_PIN, p, x, y)
				end
			end
		end
	end
end

-- /mapmirror people: who has been heard from, and for each why it is or isn't drawn on the map now
function OM.PeopleLines()
	local lines = {}
	local function add(...) lines[#lines + 1] = string.format(...) end
	local db = DB()
	local map = BattlefieldMapFrame
	local mapID = map and map.GetMapID and map:GetMapID()
	add("mirror shows map %s; friends dots %s, guild dots %s", tostring(mapID),
		db and db.openMapFriends and "on" or "off", db and db.openMapGuild and "on" or "off")
	local s = OM.seen
	add("OpenMapLoc messages that reached MapMirror: %d (guild %d, whisper %d, other %d, Battle.net %d); ignored: own %d, unknown sender %d, whisper from a non-friend %d",
		s.total, s.GUILD, s.WHISPER, s.other, s.bn, s.ownEcho, s.badName, s.whisperNotFriend)
	local now, n = GetTime(), 0
	for _, p in pairs(live) do
		n = n + 1
		local why
		local age = now - p.at
		if age > GONE_AFTER then why = "too old"
		elseif not ((p.friend and db and db.openMapFriends) or (p.guild and db and db.openMapGuild)) then why = "its switch is off"
		elseif (UnitInParty and Safe(UnitInParty, p.name)) or (UnitInRaid and Safe(UnitInRaid, p.name)) then why = "in your group (the game's own dot)"
		elseif not mapID then why = "no map"
		else
			local x, y = PositionOn(mapID, p)
			why = x and string.format("drawn at %.2f, %.2f", x, y) or "not on the map being shown"
		end
		add("  %s  map %s (%.2f, %.2f)  %ds ago  %s%s  class %s: %s", p.name, tostring(p.map), p.x, p.y, age,
			p.friend and "friend " or "", p.guild and "guild" or "", tostring(p.class), why)
	end
	if n == 0 then add("  nobody heard from yet") end
	if _G.MapMirrorPositionsReal and not _G.MapMirrorPositionsReal() then
		add("people are hidden right now: the position isn't real here (/mapmirror position)")
	end
	return lines
end

function OM.PeopleCount()
	local n, now = 0, GetTime()
	for _, p in pairs(live) do
		if now - p.at <= GONE_AFTER then n = n + 1 end
	end
	return n
end


----------------------------------------------------------------------
-- unexplored areas, from OpenMap's reveal pictures
----------------------------------------------------------------------
-- OpenMap.MapReveal[artID] = { ["w:h:x:y"] = "fileID, fileID, ..." } lists every explored-area piece of a
-- zone's art, whether or not you've explored it; GetExploredMapTextures lists the ones you have, under
-- the same "w:h:x:y" keys. What's left over is unexplored.

local FOG_PIN = "MapMirrorOpenMapFogPinTemplate"

MapMirrorOpenMapFogProviderMixin = CreateFromMixins(MapCanvasDataProviderMixin)

function MapMirrorOpenMapFogProviderMixin:OnAdded(map)
	MapCanvasDataProviderMixin.OnAdded(self, map)
	if map:IsShown() then self:OnShow() end
end

function MapMirrorOpenMapFogProviderMixin:OnShow()
	self:RegisterEvent("MAP_EXPLORATION_UPDATED")   -- a piece you've just explored lights up
end

function MapMirrorOpenMapFogProviderMixin:OnHide()
	self:UnregisterEvent("MAP_EXPLORATION_UPDATED")
end

function MapMirrorOpenMapFogProviderMixin:OnEvent(event)
	if event == "MAP_EXPLORATION_UPDATED" then
		self:RefreshAllData()
	end
end

function MapMirrorOpenMapFogProviderMixin:RemoveAllData()
	local map = self:GetMap()
	if map then
		map:RemoveAllPinsByTemplate(FOG_PIN)
	end
end

-- the unexplored pieces of a map: { { ids = { fileID, ... }, x, y, w, h }, ... }; nil when OpenMap has none
function OM.UnexploredPieces(mapID)
	local reveal = OM.Data("MapReveal")
	if type(reveal) ~= "table" or not mapID or not (C_Map and C_MapExplorationInfo) then return end
	local artID = Safe(C_Map.GetMapArtID, mapID)
	local set = artID and reveal[artID]
	if type(set) ~= "table" then return end

	local seen = {}
	local explored = Safe(C_MapExplorationInfo.GetExploredMapTextures, mapID)
	if type(explored) == "table" then
		for _, info in ipairs(explored) do
			seen[info.textureWidth .. ":" .. info.textureHeight .. ":" .. info.offsetX .. ":" .. info.offsetY] = true
		end
	end

	local pieces = {}
	for key, files in pairs(set) do
		if not seen[key] then
			local w, h, x, y = strsplit(":", key)
			w, h, x, y = tonumber(w), tonumber(h), tonumber(x), tonumber(y)
			if w and h and x and y and w > 0 and h > 0 then
				local ids = {}
				for id in tostring(files):gmatch("%d+") do
					ids[#ids + 1] = tonumber(id)
				end
				pieces[#pieces + 1] = { ids = ids, x = x, y = y, w = w, h = h }
			end
		end
	end
	return pieces
end

function MapMirrorOpenMapFogProviderMixin:RefreshAllData()
	local map = self:GetMap()
	if not map then return end
	map:RemoveAllPinsByTemplate(FOG_PIN)
	local mapID = map:GetMapID()
	local pieces = OM.UnexploredPieces(mapID)
	if pieces and #pieces > 0 then
		local layers = Safe(C_Map.GetMapArtLayers, mapID)
		local layer = type(layers) == "table" and layers[1] or nil
		local db = DB()
		map:AcquirePin(FOG_PIN, pieces, db and db.dimStrength or 0.45, layer)
	end
end


----------------------------------------------------------------------
-- dungeon maps, from OpenMap's floor pictures
----------------------------------------------------------------------
-- The floors are keyed by the instance's own ID (GetInstanceInfo's 8th value). OpenMap prefers Blizzard's
-- picture of a dungeon, then one drawn for WoW Forever's own dungeons, then one built from the game's
-- minimap pictures; the same order is used here. Bosses (MapDungeonBosses) are keyed by the instance ID,
-- or "minimap:<ID>" for a floor set built from the minimap.

local FLOOR_PIN = "MapMirrorOpenMapFloorPinTemplate"
local DJ_FLOOR_PIN = "MapMirrorDJFloorPinTemplate"

OM.floor = {}        -- instanceID -> the floor index showing (picked by the sub-zone, or by the arrows)
OM.autoFloor = {}    -- instanceID -> the last floor the sub-zone said, so a manual pick isn't undone each tick

local function CurrentInstanceID()
	if not (IsInInstance and Safe(IsInInstance)) then return end
	local id = select(8, GetInstanceInfo())
	if type(id) == "number" and not IsSecret(id) then return id end
end

local function NormalizeName(text)
	return ((tostring(text or ""):lower()):gsub("^the%s+", ""):gsub("[^%w]", ""))
end

-- Dungeon Journal's name for this instance and its map entry. Three ways, in order:
--   1. Dungeon Journal's own CurrentDungeon() (what its map button uses; OpenMap relies on it too)
--   2. its instance-ID table / name function, where it has them
--   3. the instance's name against the names of its dungeons
local function DJDungeonFor(instanceID)
	local ns = DJNS()
	if not (ns and type(ns.DUNGEON_MAPS) == "table") then return end
	local maps = ns.DUNGEON_MAPS

	if type(ns.CurrentDungeon) == "function" then
		local ok, found = pcall(ns.CurrentDungeon)
		if ok and not IsSecret(found) then
			if type(found) == "table" then found = found.key or found.name or found[1] end
			if type(found) == "string" and type(maps[found]) == "table" then return found, maps[found], "CurrentDungeon()" end
		end
	end

	local byID = type(ns.INSTANCE_ID_TO_DUNGEON) == "table" and ns.INSTANCE_ID_TO_DUNGEON[instanceID]
	if byID and type(maps[byID]) == "table" then return byID, maps[byID], "instance ID" end

	local instanceName = GetInstanceInfo and Safe(GetInstanceInfo)
	if type(instanceName) == "string" and instanceName ~= "" then
		if type(ns.DungeonFromInstanceName) == "function" then
			local ok, found = pcall(ns.DungeonFromInstanceName, instanceName)
			if ok and found and type(maps[found]) == "table" then return found, maps[found], "its name function" end
		end
		local wanted = NormalizeName(instanceName)
		if wanted ~= "" then
			local prefix
			for key, spec in pairs(maps) do
				if type(key) == "string" and type(spec) == "table" then
					local plain = NormalizeName(key)
					if plain == wanted then return key, spec, "name match" end
					if not prefix and plain:sub(1, #wanted) == wanted then prefix = key end   -- "Scarlet Monastery: Library"
				end
			end
			if prefix then return prefix, maps[prefix], "name match (start of its name)" end
		end
	end
end

-- its floors in the shape the floor pins take: { texture, texRight, texBottom } for a single picture, or
-- { tiles } for the client's own 12-tile map pictures. A floor of any other shape leaves the dungeon to OpenMap.
local function DJFloors(spec)
	if type(spec.floors) ~= "table" then return end
	local out = {}
	for i, f in ipairs(spec.floors) do
		if type(f) ~= "table" then return end
		local info = { name = f.label, subzones = f.subzones }
		if type(f.texture) == "string" then
			info.texture = f.texture
			info.texRight = tonumber(f.texRight) or 1
			info.texBottom = tonumber(f.texBottom) or 1
		elseif type(f.tiles) == "string" then
			info.tiles = {}
			for t = 1, 12 do info.tiles[t] = f.tiles .. t end
		else
			return
		end
		out[i] = info
	end
	if #out > 0 then return out end
end

-- its bosses as a list of { name, floor, x, y } (a boss with no floor is on the first). Positions are
-- fractions of the art; a value above 1 is taken as a percentage.
local function DJBossFrom(name, b)
	if type(b) ~= "table" then return end
	name = name or b.name or b.boss or b.label or b[1]
	local x, y = tonumber(b.x or b.posX or b[2]), tonumber(b.y or b.posY or b[3])
	if type(name) ~= "string" or not (x and y) then return end
	if x > 1 or y > 1 then x, y = x / 100, y / 100 end
	return { name = name, floor = tonumber(b.floor or b.floorIndex or b.map) or 1, x = x, y = y }
end

local function DJBosses(spec)
	local out = {}
	if type(spec.bosses) == "table" then
		for key, b in pairs(spec.bosses) do
			local boss = DJBossFrom(type(key) == "string" and key or nil, b)
			if boss then out[#out + 1] = boss end
		end
		table.sort(out, function(a, b) return a.name < b.name end)
	end
	return out
end

-- OpenMap's bosses for a floor set: { [name] = { floor, x, y } }, the ones it ships plus any a player placed
-- by hand with /openmap bosses (kept in OpenMapDB.worldmap.bossPlaced; a hand-placed one wins, as in OpenMap)
local function OpenMapBossList(key)
	if not key then return end
	local merged, any = {}, false
	local all = OM.Data("MapDungeonBosses")
	local shipped = type(all) == "table" and all[key] or nil
	if type(shipped) == "table" then
		for name, place in pairs(shipped) do merged[name] = place; any = true end
	end
	local saved = OM.SavedWorldmap()
	local placed = type(saved) == "table" and type(saved.bossPlaced) == "table" and saved.bossPlaced[key] or nil
	if type(placed) == "table" then
		for name, place in pairs(placed) do
			if type(place) == "table" then merged[name] = place; any = true end
		end
	end
	if any then return merged end
end

local function OpenMapBossCount(key)
	local list = OpenMapBossList(key)
	local n = 0
	if list then for _ in pairs(list) do n = n + 1 end end
	return n
end

-- Where the dungeon pictures come from (setting dungeonMapSource):
--   auto        the best there is: OpenMap / OpenMapPlus, Dungeon Journal where those have no bosses
--   openmapplus OpenMapPlus only        openmap  OpenMap only
--   dj          Dungeon Journal only
--   client      the game's own dungeon map only: nothing is drawn over it
OM.DUNGEON_SOURCES = { "auto", "openmapplus", "openmap", "dj", "client" }

function OM.DungeonSourceMode()
	local db = DB()
	local want = db and db.dungeonMapSource
	for _, key in ipairs(OM.DUNGEON_SOURCES) do
		if key == want then return key end
	end
	return "auto"
end

function OM.SetDungeonSource(key)
	local db = DB()
	if not db then return end
	db.dungeonMapSource = "auto"
	for _, k in ipairs(OM.DUNGEON_SOURCES) do
		if k == key then db.dungeonMapSource = k end
	end
	OM.floor, OM.autoFloor = {}, {}     -- (a different picture: find the floor again)
end

-- runs fn(...) with the OpenMap / OpenMapPlus choice forced to the one the dungeon setting names (if it names one)
local function WithDungeonSource(fn, ...)
	local mode = OM.DungeonSourceMode()
	if mode ~= "openmap" and mode ~= "openmapplus" then return fn(...) end
	local before = dungeonOverride
	dungeonOverride = mode
	local result = { pcall(fn, ...) }
	dungeonOverride = before
	if not result[1] then error(result[2], 0) end
	return unpack(result, 2, 4)
end
OM.WithDungeonSource = WithDungeonSource

-- Dungeon Journal's floors, boss key, source and bosses for a dungeon, or nil
local function DJPick(instanceID)
	local name, spec = DJDungeonFor(instanceID)
	if spec then
		local djFloors, djBosses = DJFloors(spec), DJBosses(spec)
		if djFloors then return djFloors, "dj:" .. name, "dj", djBosses end
	end
end

-- floors, boss key, source ("blizzard" | "drawn" | "painted" | "minimap" | "dj"), boss list (only for "dj")
function OM.FloorsFor(instanceID)
	if not instanceID then return end
	local mode = OM.DungeonSourceMode()
	if mode == "client" then return end     -- the game's own map, nothing of ours on top
	if mode == "dj" then return DJPick(instanceID) end

	local floors, key, source = WithDungeonSource(OM.OpenMapFloorsFor, instanceID)
	if mode ~= "auto" then return floors, key, source end   -- OpenMap or OpenMapPlus, as chosen: no Dungeon Journal fallback

	local db = DB()
	if db and db.djDungeons == false then return floors, key, source end
	-- OpenMap with a boss list for this dungeon stays as it was
	if floors and OpenMapBossCount(key) > 0 then return floors, key, source end
	local djFloors, djKey, djSource, djBosses = DJPick(instanceID)
	-- Dungeon Journal's art is used together with its bosses (their positions only fit that art); with
	-- no bosses of its own it only steps in when OpenMap has no picture of the dungeon at all
	if djFloors and (#djBosses > 0 or not floors) then
		return djFloors, djKey, djSource, djBosses
	end
	return floors, key, source
end

-- floors, boss key, source ("blizzard" | "drawn" | "painted" | "minimap"), from OpenMap / OpenMapPlus alone
local paintedFloors = {}      -- instanceID -> OpenMapPlus's painted floors in the shape the floor pin takes (made once)

-- the floors this addon can draw are the ones made of 12 tiles; OpenMapPlus's top-down floors are stitched from
-- many small pictures (a "pics" list) and are left out
local function Drawable(floors)
	if type(floors) ~= "table" or #floors == 0 then return false end
	for _, floor in ipairs(floors) do
		if type(floor) ~= "table" or type(floor.tiles) ~= "table" then return false end
	end
	return true
end

function OM.OpenMapFloorsFor(instanceID)
	if not instanceID then return end
	local plus = OM.SourceKey() == "openmapplus"
	local minimap = OM.Data("MapDungeonMinimap")
	-- (OpenMap's own "dungeon maps from the minimap" setting, read only: the same pictures as its window)
	local saved = OM.SavedWorldmap()
	if not plus and saved and saved.dungeonMinimap and type(minimap) == "table" and minimap[instanceID] then
		return minimap[instanceID], "minimap:" .. instanceID, "minimap"
	end
	local blizzard = OM.Data("MapDungeonMaps")
	if type(blizzard) == "table" and blizzard[instanceID] then return blizzard[instanceID], instanceID, "blizzard" end
	local drawn = OM.Data("MapDungeonDrawn")
	if type(drawn) == "table" and drawn[instanceID] then return drawn[instanceID], instanceID, "drawn" end
	if plus then
		-- the painted floors of a dungeon with no map of its own: one list of 12 textures per top-down floor, and its
		-- bosses are listed under "minimap:<ID>" (the floors are the top-down ones, painted)
		local list = paintedFloors[instanceID]
		if not list then
			local painted = OM.Data("MapDungeonPainted")
			local sets = type(painted) == "table" and painted[instanceID]
			if type(sets) == "table" and #sets > 0 then
				local tops = type(minimap) == "table" and minimap[instanceID]
				list = {}
				for i, tiles in ipairs(sets) do
					local top = type(tops) == "table" and tops[i]
					list[i] = { tiles = tiles, name = type(top) == "table" and top.name or nil }
				end
				paintedFloors[instanceID] = list
			end
		end
		if list then return list, "minimap:" .. instanceID, "painted" end
		if type(minimap) == "table" and Drawable(minimap[instanceID]) then return minimap[instanceID], "minimap:" .. instanceID, "minimap" end
		return
	end
	if type(minimap) == "table" and minimap[instanceID] then return minimap[instanceID], "minimap:" .. instanceID, "minimap" end
end

local function Normalize(text)
	return ((tostring(text or ""):lower()):gsub("[^%w]", ""))
end

-- the floor whose name (or listed sub-zone names) matches the sub-zone you're standing in
local function FloorForSubZone(floors)
	local sub = GetSubZoneText and Safe(GetSubZoneText)
	if type(sub) ~= "string" or sub == "" then return end
	local plain = Normalize(sub)
	for i, f in ipairs(floors) do
		for _, name in ipairs(f.subzones or {}) do
			if name == sub then return i end
		end
		if plain ~= "" and f.name and Normalize(f.name) == plain then return i end
	end
end

-- the little floor switcher on the mirror (shown only for a dungeon with more than one floor)
local bar
local function BuildBar(map)
	bar = CreateFrame("Frame", nil, map)
	bar:SetSize(150, 18)
	bar:SetPoint("TOP", map, "TOP", 0, -2)
	-- (pins are stacked by frame level inside the map; this has to sit above all of them)
	bar:SetFrameLevel(math.min((map:GetFrameLevel() or 0) + 1500, 9990))
	bar:Hide()

	local function arrow(side, normal, pushed)
		local b = CreateFrame("Button", nil, bar)
		b:SetSize(18, 18)
		b:SetPoint(side, bar, side)
		b:SetNormalTexture(normal)
		b:SetPushedTexture(pushed)
		b:SetHighlightTexture("Interface\\Buttons\\UI-Common-MouseHilight", "ADD")
		return b
	end
	bar.prev = arrow("LEFT", "Interface\\Buttons\\UI-SpellbookIcon-PrevPage-Up", "Interface\\Buttons\\UI-SpellbookIcon-PrevPage-Down")
	bar.next = arrow("RIGHT", "Interface\\Buttons\\UI-SpellbookIcon-NextPage-Up", "Interface\\Buttons\\UI-SpellbookIcon-NextPage-Down")

	bar.label = bar:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
	bar.label:SetPoint("LEFT", bar.prev, "RIGHT", 2, 0)
	bar.label:SetPoint("RIGHT", bar.next, "LEFT", -2, 0)
	bar.label:SetJustifyH("CENTER")
	if bar.label.SetShadowOffset then bar.label:SetShadowOffset(1, -1) end

	bar.prev:SetScript("OnClick", function() OM.StepFloor(-1) end)
	bar.next:SetScript("OnClick", function() OM.StepFloor(1) end)
	return bar
end

local activeDungeonProvider
local function ShowBar(map, floors, index)
	local db = DB()
	if #floors < 2 or (db and db.btnFloors == false) then
		if bar then bar:Hide() end
		return
	end
	bar = bar or BuildBar(map)
	if bar:GetParent() ~= map then bar:SetParent(map) end
	local f = floors[index]
	bar.label:SetText((f and f.name) or ("Floor " .. index .. " / " .. #floors))
	bar:Show()
end

local function HideBar()
	if bar then bar:Hide() end
end

-- the arrows: one floor up or down (wrapping round)
function OM.StepFloor(delta)
	local id = CurrentInstanceID()
	local floors = id and OM.FloorsFor(id)
	if not floors or #floors < 2 then return end
	local index = OM.floor[id] or 1
	OM.floor[id] = ((index - 1 + delta) % #floors) + 1
	if activeDungeonProvider and activeDungeonProvider:GetMap() then
		activeDungeonProvider:RefreshAllData()
	end
end

local DUNGEON_EVENTS = { "PLAYER_ENTERING_WORLD", "ZONE_CHANGED", "ZONE_CHANGED_INDOORS", "ZONE_CHANGED_NEW_AREA", "NEW_WMO_CHUNK" }

MapMirrorOpenMapDungeonProviderMixin = CreateFromMixins(MapCanvasDataProviderMixin)

function MapMirrorOpenMapDungeonProviderMixin:OnAdded(map)
	MapCanvasDataProviderMixin.OnAdded(self, map)
	activeDungeonProvider = self
	if map:IsShown() then self:OnShow() end
end

function MapMirrorOpenMapDungeonProviderMixin:OnRemoved(map)
	if activeDungeonProvider == self then activeDungeonProvider = nil end
	HideBar()
	MapCanvasDataProviderMixin.OnRemoved(self, map)
end

function MapMirrorOpenMapDungeonProviderMixin:OnShow()
	for _, event in ipairs(DUNGEON_EVENTS) do
		self:RegisterEvent(event)
	end
	if self:GetMap() then self:RefreshAllData() end
end

function MapMirrorOpenMapDungeonProviderMixin:OnHide()
	for _, event in ipairs(DUNGEON_EVENTS) do
		self:UnregisterEvent(event)
	end
	HideBar()
end

function MapMirrorOpenMapDungeonProviderMixin:OnEvent(event)
	if event == "PLAYER_ENTERING_WORLD" then
		OM.floor, OM.autoFloor = {}, {}     -- a new visit: find the floor again
	end
	self:RefreshAllData()
end

function MapMirrorOpenMapDungeonProviderMixin:RemoveAllData()
	local map = self:GetMap()
	if map then
		map:RemoveAllPinsByTemplate(FLOOR_PIN)
		map:RemoveAllPinsByTemplate(DJ_FLOOR_PIN)
	end
	OM.shown = nil
	HideBar()
end

function MapMirrorOpenMapDungeonProviderMixin:RefreshAllData()
	local map = self:GetMap()
	if not map then return end
	map:RemoveAllPinsByTemplate(FLOOR_PIN)
	map:RemoveAllPinsByTemplate(DJ_FLOOR_PIN)
	OM.shown = nil
	local db = DB()
	local id = CurrentInstanceID()
	local floors, bossKey, source, djBosses = OM.FloorsFor(id)
	if not (db and db.openMapDungeons and floors and #floors > 0) then
		HideBar()
		return
	end

	local auto = FloorForSubZone(floors)
	if auto and auto ~= OM.autoFloor[id] then
		OM.autoFloor[id] = auto
		OM.floor[id] = auto
	end
	local index = math.max(1, math.min(OM.floor[id] or 1, #floors))
	local floorInfo = floors[index]
	if not (floorInfo and (floorInfo.tiles or floorInfo.texture)) then
		HideBar()
		return
	end

	-- this floor's bosses; they are drawn by the floor pin itself (see OpenMapPins.lua), so they sit on its art
	local bosses = {}
	if db.openMapBosses then
		if source == "dj" then
			for _, boss in ipairs(djBosses or {}) do
				if boss.floor == index then
					bosses[#bosses + 1] = { name = boss.name, x = boss.x, y = boss.y }
				end
			end
		else
			local list = WithDungeonSource(OpenMapBossList, bossKey)
			if list then
				for name, place in pairs(list) do
					if type(place) == "table" and place[1] == index and place[2] and place[3] then
						bosses[#bosses + 1] = { name = name, x = place[2], y = place[3] }
					end
				end
				table.sort(bosses, function(a, b) return a.name < b.name end)
			end
		end
	end

	-- (a floor made of the client's own tiles is drawn by OpenMap's floor pin, a single picture by ours)
	local pin = map:AcquirePin(floorInfo.texture and DJ_FLOOR_PIN or FLOOR_PIN, floorInfo, bosses)
	OM.shown = { id = id, source = source, floor = index, floors = #floors, bosses = bosses, pin = pin }

	ShowBar(map, floors, index)
end


----------------------------------------------------------------------
-- /mapmirror openmap: what's there and what it would draw (for bug reports)
----------------------------------------------------------------------

-- /mapmirror dj: what Dungeon Journal's data for this dungeon looks like (field names, first boss), so a
-- mismatch with what is expected here can be seen at once
function OM.DJLines()
	local lines = {}
	local function add(...) lines[#lines + 1] = string.format(...) end
	local ns = DJNS()
	if not ns then
		add("Dungeon Journal: not loaded (ForeverDungeonJournal_NS not found)")
		return lines
	end
	local function keysOf(t)
		local keys = {}
		for k in pairs(t) do keys[#keys + 1] = tostring(k) end
		table.sort(keys)
		return table.concat(keys, ", ")
	end
	add("Dungeon Journal: DUNGEON_MAPS %s, INSTANCE_ID_TO_DUNGEON %s, CurrentDungeon %s, DungeonFromInstanceName %s",
		type(ns.DUNGEON_MAPS), type(ns.INSTANCE_ID_TO_DUNGEON), type(ns.CurrentDungeon), type(ns.DungeonFromInstanceName))
	local id = CurrentInstanceID()
	local name, spec, how = DJDungeonFor(id)
	if not spec then
		add("no entry found for the current instance (%s); not in an instance, or Dungeon Journal doesn't list it", tostring(id))
		return lines
	end
	add("entry %s (found by %s): fields %s", name, tostring(how), keysOf(spec))
	if type(spec.floors) == "table" and spec.floors[1] then
		add("  floors: %d; the first has fields %s", #spec.floors, type(spec.floors[1]) == "table" and keysOf(spec.floors[1]) or type(spec.floors[1]))
	else
		add("  floors: none")
	end
	if type(spec.bosses) == "table" then
		local n = 0
		for _ in pairs(spec.bosses) do n = n + 1 end
		add("  bosses: %d entries (%d read as usable)", n, #DJBosses(spec))
		local k, first = next(spec.bosses)
		if type(first) == "table" then
			local parts = {}
			for fk, fv in pairs(first) do parts[#parts + 1] = tostring(fk) .. "=" .. tostring(fv) end
			table.sort(parts)
			add("  first boss (key %s): %s", tostring(k), table.concat(parts, ", "))
		end
	else
		add("  bosses: no 'bosses' list in the entry")
	end
	return lines
end

function OM.StatusLines()
	local lines = {}
	local function add(...) lines[#lines + 1] = string.format(...) end
	local ns = OpenMapNS()
	local db0 = DB() or {}
	add("OpenMap source setting: %s; OpenMapPlus %s, OpenMap %s", tostring(db0.openMapSource or "auto"),
		type(_G.OpenMapPlus) == "table" and "loaded" or "not loaded", type(_G.OpenMap) == "table" and "loaded" or "not loaded")
	if ns then
		add("%s: in use (version %s)", tostring(OM.SourceLabel()), tostring(ns.version))
	else
		add("OpenMap / OpenMapPlus: none in use (friends' dots still work if they use OpenMap; unexplored areas and dungeon maps need one of them)")
	end
	local db = DB() or {}
	add("friends %s, guild %s, dungeon maps %s, bosses %s, unexplored areas via OpenMap %s",
		tostring(db.openMapFriends), tostring(db.openMapGuild), tostring(db.openMapDungeons), tostring(db.openMapBosses),
		tostring(db.fogSource == "openmap"))
	add("people sharing their place right now: %d", OM.PeopleCount())

	local map = BattlefieldMapFrame
	local mapID = map and map.GetMapID and map:GetMapID()
	if OM.HasReveal() then
		local artID = mapID and Safe(C_Map.GetMapArtID, mapID)
		local pieces = OM.UnexploredPieces(mapID)
		add("reveal data: map %s (art %s): %s unexplored pieces", tostring(mapID), tostring(artID), pieces and tostring(#pieces) or "no data")
	else
		add("reveal data: none (MapReveal not found in the addon in use)")
	end
	local id = CurrentInstanceID()
	if id then
		local instanceName = Safe(GetInstanceInfo)
		local floors, key, source = OM.FloorsFor(id)
		add("in instance %s (%s): floors %s%s", tostring(id), tostring(instanceName), floors and tostring(#floors) or "none",
			source and (" (" .. source .. ", boss key " .. tostring(key) .. ", floor showing " .. tostring(OM.floor[id] or 1) .. ")") or "")
		local _, openKey = OM.OpenMapFloorsFor(id)
		add("bosses OpenMap lists for it: %d (key %s)", OpenMapBossCount(openKey), tostring(openKey))
		local djName, djSpec, djHow = DJDungeonFor(id)
		if djSpec then
			add("Dungeon Journal: %s (found by %s), %d bosses, floors %s", djName, tostring(djHow), #DJBosses(djSpec), DJFloors(djSpec) and "usable" or "not drawable here")
		else
			add("Dungeon Journal: %s", OM.HasDJ() and "no map for this instance" or "not loaded")
		end
		local shown = OM.shown
		if shown then
			add("drawn now: floor %d of %d, %d boss marker(s) on it (%s)", shown.floor, shown.floors, #shown.bosses,
				shown.pin and shown.pin.bossMarkers and ("markers made: " .. #shown.pin.bossMarkers) or "no markers made")
			for _, b in ipairs(shown.bosses) do
				add("   %s  (%.2f, %.2f)", b.name, b.x, b.y)
			end
			if #shown.bosses == 0 then
				add("   none of this dungeon's bosses are on this floor, or no boss list was found for it")
			end
		else
			add("drawn now: nothing (the dungeon provider has no floor to show; is 'Dungeon maps' on and is the mirror open?)")
		end
	else
		add("not in an instance: dungeon maps follow you inside one")
	end
	return lines
end
