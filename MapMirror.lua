-- MapMirror - a second, scalable copy of the world map.
-- Copyright (C) 2026 Robert
-- SPDX-License-Identifier: GPL-3.0-or-later
-- This program is free software: you can redistribute it and/or modify it under the terms of the GNU General Public
-- License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later
-- version. It is distributed WITHOUT ANY WARRANTY. See LICENSE.

--[[
	MapMirror
	---------
	A second copy of the world map you can shrink, fade and toggle with a key.

	Design: instead of rebuilding the whole world map (what OmegaMap does, and
	why it breaks every patch), this borrows Blizzard's own secondary map,
	BattlefieldMapFrame. Blizzard already ships and maintains that frame on every
	client that has it, it is a real MapCanvas with its own data providers, and
	it follows the player's zone automatically.

	What this addon adds on top:
	  * quest markers   (quest blobs, quest POIs, quest givers, bonus objectives,
	                     tracked content, waypoint)
	  * world quests
	  * icons other addons place on the map through HereBeDragons (Questie's town
	    services and quest markers, GatherMate, Routes, ...), drawn as copies
	  * HandyNotes icons (a copy of HandyNotes' own map provider)
	  * TomTom waypoints (own pins; ctrl+right-click, or whatever TomTom's
	                      world-map modifier is, creates a waypoint)
	  * dungeon / instance maps, following floor changes, with a position arrow of its own
	    when the client can't give the map one
	  * a Points of Interest toggle (Blizzard's own POI layers on the mirror)
	  * scale, opacity and maximum-zoom sliders (the zoom one with a number box too), saved between sessions
	  * the map can't be dragged (or scaled) off the screen
	  * optional click-through
	  * a keybind (Key Bindings > AddOns > MapMirror)
	  * optional OpenMap extras (OpenMapLink.lua): friends' and guild members' shared places as dots, OpenMap's
	    pictures of the areas you haven't explored (fog of war), and OpenMap's dungeon floors and bosses

	Everything that touches Blizzard code goes through securecallfunction + pcall,
	and every provider is looked up by name and skipped if it does not exist, so
	a Blizzard change degrades to "that one layer is missing" instead of an error.
	/mapmirror debug prints exactly what was added or skipped.
]]

local ADDON_NAME = ...
local BLIZZ_ADDON = "Blizzard_BattlefieldMap"

-- securecallfunction keeps our (tainted) caller from tainting Blizzard's map code.
local secure = securecallfunction or function(func, ...) return func(...) end

local DEFAULTS = {
	scale        = 1.0,   -- 0.3 - 3.0
	bagBarScale  = 1.0,   -- 0.1 and up   size of the game's bag bar (backpack, bags, key ring); 1 leaves it alone
	maxZoom      = 3.0,   -- 1 - 10   how far past the game's own zoom limit the mouse wheel can zoom in (1 = no extra)
	alpha        = 0.7,   -- 0.1 - 1.0   (1 = fully opaque)
	clickThrough = false, -- true = clicks pass through the map to the game world
	quests       = true,  -- quest markers
	worldQuests  = true,
	hideFakePositions = true, -- in an instance, hide your arrow and the party dots unless the position is proven real
	groupOnTop   = true,  -- party / raid dots drawn above every other pin
	showGroup    = true,  -- party / raid member dots (Blizzard's "show party members")
	clamp        = true,  -- keep the map on screen
	poi          = true,  -- Blizzard's own points of interest (see POI_MIXINS)
	hiddenBlizz  = {},    -- kinds of Blizzard icon switched off on the mirror (key = area, event, gossip, flight, tamer, dungeon, delve, dig); Blizzard icons page
	entrances    = true,  -- dungeon and raid entrances drawn by MapMirror (Entrances.lua): the game's list, Questie's database, EntranceData.lua
	hiddenEntrances = {}, -- entrance kinds switched off (dungeon, raid)
	caveMaps     = true,  -- inside a cave or mine that has a map of its own, show that map (Ext.CaveMapForPlayer)
	instanceMaps = true,  -- show the dungeon's own map when the client says it has none for you
	playerMarker = true,  -- own "you are here" arrow when the map has no player position (instances)
	primeMainMap = true,  -- once per session, open and close the main world map unseen so pin tooltips work on the mirror from the start
	bossSize     = 1.0,   -- 0.3 - 4   size of the dungeon boss markers (1 = 14 px)
	followPlayer = false, -- keep the map centred on you (the button on the mirror switches it)
	followTimeout = 15,   -- seconds the centring waits after you move the map yourself (3 and up; the box takes any number)
	btnHerb      = true,  -- the herb button on the mirror
	btnOre       = true,  -- the ore button on the mirror
	btnFollow    = true,  -- the "keep me centred" button on the mirror
	btnFloors    = true,  -- the dungeon floor arrows on the mirror
	mapMargin    = 10,    -- % of the map you can pan beyond each edge (0 - 100; the box takes any number)
	marginBg     = true,  -- a background behind the margin (the empty space past the map's edge)
	marginBgR    = 0.05,  -- ... its colour (0 - 1 each)
	marginBgG    = 0.05,
	marginBgB    = 0.07,
	marginBgAlpha = 0.85, -- ... and its opacity (0 - 1; 0 = none). Fades with the mirror's own Opacity like everything else on it
	gatherSource = "auto", -- who supplies the herb / ore spots: auto (Naowh Forever if loaded, else GatherMate2) | naowh | gathermate
	hiddenTypes  = {},    -- addon icon types switched off on the mirror (key = "Owner|texture"), see the icon-type list
	hiddenPlugins = {},   -- HandyNotes plugins switched off on the mirror
	hiddenOwners = {},    -- addons whose copied icons are all switched off (key = "Questie", "GatherMate2", ...)
	hiddenLandmarks = {}, -- OneForAll landmark kinds switched off (flight, zeppelin, ship, tram, transition)
	pinStyle     = {},    -- per kind of icon: { size = multiplier, alpha = 0 - 1 }; see MapMirrorPinStyle in Pins.lua for the keys
	landmarks    = false, -- OneForAll's landmarks (flight masters, ships / zeppelins / tram, zone crossings), data in LandmarkData.lua
	lmFlight     = true,  -- ... flight masters
	lmTransport  = true,  -- ... ships, zeppelins, the Deeprun Tram
	lmTransitions = true, -- ... zone crossings
	landmarkSize = 1.0,   -- 0.5 - 2.5   size of ships, zeppelins, the tram and zone crossings
	flightTypes = {},      -- icon kinds ("Owner|id") marked as flight masters (true) or not (false); unmarked ones are judged by their name
	lmFlightSize = 1.0,   -- 0.3 - 4     size of the flight master icons (their own setting, apart from the other landmarks)
	dungeonPos   = true,  -- in a dungeon the game hides: work your position out from flight masters (DungeonLocator.lua)
	dungeonPosMethod = "auto", -- how: auto (the method that works) | screen (marker positions on the screen) | distance (arrow distances)
	addonIcons   = true,  -- always on since 0.31 (each addon's page has its own "use this addon's icons" tick; hiddenOwners holds them)
	precedence   = {},    -- order of the icon sources, best first (Sources page); empty = the default order, see Ext.PREC_DEFAULT
	fog          = true,  -- true while fogSource is "veilmap" (drives Veilmap's Battlefield Map fog, see ApplyFog)
	fogSource    = "veilmap", -- who draws unexplored areas on the mirror: veilmap | openmap | naowh | questie | dim | none
	keepMainMap  = true,  -- stop Veilmap re-centering the main (M) world map every time it opens
	dim          = false, -- built-in dimming of unexplored areas (no addon; approximate, see the provider)
	dimStrength  = 0.45,  -- how dark the built-in dimming is, 0.1 - 0.9
	handyNotes   = true,  -- only does anything if HandyNotes is loaded
	tomTom       = true,  -- only does anything if TomTom is loaded
	route        = true,  -- Naowh Forever's dotted route to your waypoint (Journeys); only if Naowh Forever is loaded
	routeSize    = 1.0,   -- 0.5 - 3.0   route dot size (1 = same as the main map)
	routeSpacing = 1.0,   -- 0.2 - 3.0   gap between route dots (smaller = more dots)
	routeWalkColor = false, -- {r,g,b} colour of the walking part; false = Naowh's blue
	routeLegColor  = false, -- {r,g,b} colour of flights/ships/portals; false = a colour per kind, like Naowh
	gather       = true,  -- Naowh Forever Glimmer's herb and vein icons (the ones it puts on the minimap); only if Naowh Forever: Quality of Life is loaded
	gatherHerbs  = true,  -- herb spots (independent of Naowh's own herb setting)
	gatherOre    = true,  -- vein spots (independent of Naowh's own ore setting)
	gatherSkillColors = true, -- ring colour by skill-up chance for your own skill (false = one colour per kind)
	gatherButtons = true, -- two small herb / ore buttons on the mirror that switch those icons on and off
	centerButton = true,  -- a "center on me" button beside them (shown even without Naowh Forever)
	gatherButtonSize = 22,   -- 14 - 48 px   (size of every button on the bar)
	settingsButton = true,  -- a gear button on the mirror that opens these settings
	settingsButtonCorner = "TOPLEFT", -- its own corner (it is not on the other buttons' bar)
	settingsButtonX = 6,    -- px in from that corner (-100 - 400)
	settingsButtonY = 6,
	settingsButtonSize = 22, -- 14 - 48 px
	gatherButtonCorner = "BOTTOMLEFT", -- which corner of the mirror the whole bar hugs
	gatherButtonX = 6,    -- px in from that corner (-100 - 400)
	gatherButtonY = 6,
	gatherSize   = 0.75,  -- 0.3 - 3.0   icon size, 1 = the size Naowh uses on the minimap (14)
	openMapFriends  = true, -- OpenMap: friends who share their place, as dots (they need OpenMap's sharing on)
	openMapGuild    = true, -- OpenMap: guild members who share their place
	openMapDungeons = true, -- OpenMap: its floor pictures of the dungeon you're in (only if OpenMap is loaded)
	openMapBosses   = true, -- ... with its boss markers on them
	djDungeons      = true, -- Dungeon Journal's map and boss markers for a dungeon OpenMap has no bosses for (only if it is loaded)
	dungeonMapSource = "auto", -- where the dungeon pictures come from: auto (the best one there is) | openmapplus | openmap | dj (Dungeon Journal) | client (the game's own map, nothing drawn over it)
	openMapSource   = "auto", -- which map addon supplies fog, dungeon floors and bosses: auto (OpenMapPlus if loaded, else OpenMap) | openmapplus | openmap
}

-- Providers added on top of what Blizzard's secondary map already has.
local GROUPS = {
	quests = {
		"QuestBlobDataProviderMixin",
		"QuestDataProviderMixin",
		"QuestOfferDataProviderMixin",
		"BonusObjectiveDataProviderMixin",
		"ContentTrackingDataProviderMixin",
		"WaypointLocationDataProviderMixin",
	},
	worldQuests = {
		"WorldMap_WorldQuestDataProviderMixin",
	},
}

local DB
local Ext = { instanceCandidates = {}, instanceWorldMaps = {} }   -- helpers added in 0.20 (GatherMate source, icon types, HandyNotes plugins): one name, to stay under the 200-locals limit
local ready = false
local added = {}   -- mixin name -> provider instance currently on the map
local log = {}     -- setup diagnostics, shown by /mapmirror debug

BINDING_HEADER_MAPMIRROR = "MapMirror"
BINDING_NAME_MAPMIRROR_TOGGLE = "Toggle MapMirror"
BINDING_NAME_MAPMIRROR_CONFIG = "Open MapMirror settings"

----------------------------------------------------------------------
-- helpers
----------------------------------------------------------------------

local function Print(...)
	print("|cff33ccffMapMirror|r:", ...)
end

----------------------------------------------------------------------
-- per-icon size and opacity (the pin lists on the options pages)
----------------------------------------------------------------------

-- Changes one field ("size" or "alpha") of a kind's style. A kind left at size 1 and opacity 1 is not stored at all.
function Ext.PinStyleSet(key, field, value)
	if not (DB and key) then return end
	local t = DB.pinStyle[key]
	if not t then t = {}; DB.pinStyle[key] = t end
	t[field] = value
	if (t.size == nil or math.abs(t.size - 1) < 0.001) and (t.alpha == nil or t.alpha >= 0.999) then
		DB.pinStyle[key] = nil
	end
end

-- Providers redraw themselves in one go however many switches were flipped (a list's "Show all" flips dozens).
local refreshPending, refreshScheduled = {}, false
function Ext.RefreshSoon(name)
	refreshPending[name] = true
	if refreshScheduled then return end
	refreshScheduled = true
	C_Timer.After(0.1, function()
		refreshScheduled = false
		local list = refreshPending
		refreshPending = {}
		for which in pairs(list) do
			local provider = added[which]
			local map = provider and provider:GetMap()
			if map and map:IsShown() then pcall(provider.RefreshAllData, provider) end
		end
		Ext.PrecedenceSoon()
	end)
end

-- A kind's size or opacity changed (key; nil = all of them): its pins on the map are restyled in place, once per frame,
-- without drawing anything again. Our own pins know their key (pin.mmKey) and restyle themselves; HandyNotes' pins are
-- recognised by their plugin name and changed from outside (MapMirrorStyleForeignPin in Pins.lua).
local restylePending, restyleScheduled = {}, false
function Ext.RestyleSoon(key)
	restylePending[key or "*"] = true
	if restyleScheduled then return end
	restyleScheduled = true
	C_Timer.After(0, function()
		restyleScheduled = false
		local keys = restylePending
		restylePending = {}
		local all = keys["*"]
		local map = _G.BattlefieldMapFrame
		if map and map.EnumerateAllPins then
			for pin in map:EnumerateAllPins() do
				local k = pin.mmKey
				if k then
					if (all or keys[k]) and pin.ApplyStyle then pcall(pin.ApplyStyle, pin) end
				else
					local name = pin.pluginName or pin.plugin
					if type(name) == "string" and (all or keys["hn:" .. name]) then
						pcall(MapMirrorStyleForeignPin, pin, "hn:" .. name)
					end
				end
			end
		end
		-- the game's own icons (Blizzard icons page) are sized and faded from outside
		do
			local need = all
			if not need then
				for k in pairs(keys) do
					if type(k) == "string" and k:find("^bz:") then need = true; break end
				end
			end
			if need then pcall(Ext.ScaleFlightPins) end
		end
		-- the boss markers (children of a dungeon floor) and the route line (dots drawn by one pin) are laid out again
		if all or keys["om:boss"] then
			local OM = _G.MapMirrorOpenMap
			if OM and OM.shown and OM.shown.pin and MapMirrorLayoutBosses then pcall(MapMirrorLayoutBosses, OM.shown.pin) end
		end
		if all or keys["naowh:route"] then
			if Ext.RefreshRoute then pcall(Ext.RefreshRoute) end
		end
	end)
end

----------------------------------------------------------------------
-- the addons MapMirror can work with, and the order of precedence (0.31)
----------------------------------------------------------------------

function Ext.Loaded(name)
	return C_AddOns and C_AddOns.IsAddOnLoaded and C_AddOns.IsAddOnLoaded(name) and true or false
end

-- every addon MapMirror has code for; detect() says whether it is loaded now
Ext.SUPPORTED = {
	{ name = "Naowh Forever", detect = function() return Ext.Loaded("NaowhForever") or Ext.Loaded("NaowhForever_QoL") or Ext.Loaded("NaowhForever_Utilities") or _G.NaowhForever ~= nil end,
		what = "route line, herb / ore icons" },
	{ name = "Questie", detect = function() return type(_G.QuestieLoader) == "table" or Ext.Loaded("Questie") end,
		what = "quest, town service and flight icons; dungeon doors" },
	{ name = "HandyNotes", detect = function() return type(_G.HandyNotes) == "table" or Ext.Loaded("HandyNotes") end,
		what = "every plugin's icons" },
	{ name = "GatherMate2", detect = function() return Ext.Loaded("GatherMate2") or type(_G.GatherMate2) == "table" end,
		what = "herb, ore and other nodes" },
	{ name = "TomTom", detect = function() return type(_G.TomTom) == "table" or Ext.Loaded("TomTom") end,
		what = "waypoints" },
	{ name = "Routes", detect = function() return type(_G.Routes) == "table" or Ext.Loaded("Routes") end,
		what = "routes (through HereBeDragons)" },
	{ name = "OpenMap", detect = function() return Ext.Loaded("OpenMap") end,
		what = "friends, guild, fog, dungeon floors, bosses" },
	{ name = "OpenMapPlus", detect = function() return Ext.Loaded("OpenMapPlus") end,
		what = "fog, dungeon floors, bosses" },
	{ name = "Dungeon Journal", detect = function() return Ext.Loaded("ForeverDungeonJournal") end,
		what = "dungeon maps and bosses" },
	{ name = "Veilmap", detect = function() return type(_G.Veilmap) == "table" or Ext.Loaded("Veilmap") end,
		what = "unexplored-area pictures" },
}

Ext.SOURCE_LABEL = {
	blizzard = "Blizzard (the game's own icons)", naowh = "Naowh Forever", questie = "Questie", handynotes = "HandyNotes",
	oneforall = "OneForAll landmarks", gathermate = "GatherMate2", other = "Other addons, MapMirror's own lists",
}
Ext.PREC_DEFAULT = { "blizzard", "naowh", "questie", "handynotes", "oneforall", "gathermate", "other" }

function Ext.PrecedenceList()
	local out, seen = {}, {}
	for _, id in ipairs(DB and DB.precedence or {}) do
		if Ext.SOURCE_LABEL[id] and not seen[id] then seen[id] = true; out[#out + 1] = id end
	end
	for _, id in ipairs(Ext.PREC_DEFAULT) do
		if not seen[id] then out[#out + 1] = id end
	end
	return out
end

function Ext.OwnerSource(owner)
	local o = tostring(owner):lower()
	if o:find("questie", 1, true) then return "questie" end
	if o:find("gathermate", 1, true) then return "gathermate" end
	if o:find("naowh", 1, true) then return "naowh" end
	return "other"
end

-- is this owner's copied icons switched off? (its own tick on its page; Naowh Forever's covers everything of Naowh's)
function Ext.OwnerHidden(owner)
	local h = DB and DB.hiddenOwners
	if not h then return false end
	return (h[owner] or (Ext.OwnerSource(owner) == "naowh" and h._naowh)) and true or false
end

-- Which source a pin on the mirror belongs to, and what kind of thing it is: only icons of the same category can
-- be the same icon. Returns nil for pins that take no part (quests, you, the group ...).
function Ext.ClassifyPin(pin, template)
	if pin.mmSrc and pin.mmCat then return pin.mmSrc, pin.mmCat end
	local key = pin.mmKey
	if template:find("^MapMirror") then
		if type(key) ~= "string" then return nil end
		if key == "lm:flight" then return "oneforall", "flight" end
		local gsrc, gkind = key:match("^gather:([^:]+):([^:]+)")
		if gsrc then return gsrc == "naowh" and "naowh" or "gathermate", gkind end
		local owner, id = key:match("^(.-)|(.+)$")
		if owner then
			local cat
			local lid = id:lower()
			if pin.isFlight then cat = "flight"
			elseif lid:find("herb", 1, true) then cat = "herb"
			elseif lid:find("node_ore", 1, true) or lid:find("vein", 1, true) or lid:find("mining", 1, true) then cat = "ore" end
			if cat then return Ext.OwnerSource(owner), cat end
		end
		return nil
	end
	local kind = Ext.BlizzKindOfTemplate and Ext.BlizzKindOfTemplate(template)
	if kind == "flight" then return "blizzard", "flight" end
	if kind == "dungeon" then
		local raid = false
		for _, name in ipairs(Ext.PinPictures and Ext.PinPictures(pin) or {}) do
			if name:lower():find("raid", 1, true) then raid = true end
		end
		return "blizzard", raid and "entrance:raid" or "entrance:dungeon"
	end
	local plugin = pin.pluginName or pin.plugin
	if type(plugin) == "string" and Ext.PinLooksFlight and Ext.PinLooksFlight(pin) then return "handynotes", "flight" end
	return nil
end

Ext.PREC_GAP = { flight = 0.012, ["entrance:dungeon"] = 0.012, ["entrance:raid"] = 0.012, herb = 0.006, ore = 0.006 }

-- Two addons drawing the same flight master, door or herb / ore node at (nearly) the same place: the pin from the
-- source that is higher in the order of precedence stays, the other is hidden. Pins from one source never hide each other.
function Ext.ApplyPrecedence()
	local map = _G.BattlefieldMapFrame
	if not (DB and map and type(map.pinPools) == "table") then return end
	local rank = {}
	for i, id in ipairs(Ext.PrecedenceList()) do rank[id] = i end
	local items = {}
	for template, pool in pairs(map.pinPools) do
		if type(template) == "string" and pool.EnumerateActive then
			for pin in pool:EnumerateActive() do
				local src, cat = Ext.ClassifyPin(pin, template)
				local x, y = pin.normalizedX, pin.normalizedY
				if src and Ext.PREC_GAP[cat] and type(x) == "number" and type(y) == "number" then
					items[#items + 1] = { pin = pin, src = src, cat = cat, x = x, y = y, rank = rank[src] or 99, n = #items }
				elseif pin.mmPrecHidden then
					pin.mmPrecHidden = nil
					pcall(pin.Show, pin)
				end
			end
		end
	end
	table.sort(items, function(a, b) if a.rank ~= b.rank then return a.rank < b.rank end return a.n < b.n end)
	local kept = {}
	for _, it in ipairs(items) do
		local gap = Ext.PREC_GAP[it.cat]
		local cx, cy = math.floor(it.x / gap), math.floor(it.y / gap)
		local hide = false
		for dx = -1, 1 do
			for dy = -1, 1 do
				local list = kept[it.cat .. ":" .. (cx + dx) .. ":" .. (cy + dy)]
				if list then
					for _, o in ipairs(list) do
						if o.src ~= it.src and math.abs(o.x - it.x) < gap and math.abs(o.y - it.y) < gap then hide = true end
					end
				end
			end
		end
		if hide then
			it.pin.mmPrecHidden = true
			if it.pin:IsShown() then pcall(it.pin.Hide, it.pin) end
		else
			local k = it.cat .. ":" .. cx .. ":" .. cy
			kept[k] = kept[k] or {}
			kept[k][#kept[k] + 1] = it
			if it.pin.mmPrecHidden then
				it.pin.mmPrecHidden = nil
				pcall(it.pin.Show, it.pin)
			end
		end
	end
end

Ext.precPending = false
function Ext.PrecedenceSoon()
	if Ext.precPending then return end
	Ext.precPending = true
	C_Timer.After(0.4, function()
		Ext.precPending = false
		pcall(Ext.ApplyPrecedence)
	end)
end
_G.MapMirrorPrecedenceSoon = Ext.PrecedenceSoon

local function Note(msg)
	log[#log + 1] = msg
end

local function Clamp(value, lo, hi)
	return math.max(lo, math.min(hi, value))
end

-- Returns Blizzard's secondary map frame, loading its (load-on-demand) addon if needed.
local function GetMap()
	if BattlefieldMapFrame then
		return BattlefieldMapFrame
	end
	if BattlefieldMap_LoadUI then
		pcall(BattlefieldMap_LoadUI)
	end
	if not BattlefieldMapFrame then
		local load = (C_AddOns and C_AddOns.LoadAddOn) or LoadAddOn
		if load then
			pcall(load, BLIZZ_ADDON)
		end
	end
	return BattlefieldMapFrame
end

----------------------------------------------------------------------
-- settings -> frame
----------------------------------------------------------------------

-- Keeping the map on screen. Blizzard only validates the little drag tab, not the map
-- hanging below it, so a big map could be dragged mostly off screen. Two layers:
--  1. engine clamp: the tab (and map) can't be dragged past the screen edge, and the
--     clamp rectangle is widened to cover the whole tab+map block;
--  2. KeepOnScreen: nudges the block back in after scale/resolution changes or a load.
local function ApplyClamp()
	local map, tab = BattlefieldMapFrame, BattlefieldMapTab
	if not (map and tab and DB) then return end

	if not DB.clamp then
		tab:SetClampedToScreen(false)
		map:SetClampedToScreen(false)
		return
	end

	local scale = map:GetScale() or 1
	local mapW, mapH = map:GetWidth() * scale, map:GetHeight() * scale
	local tabW, tabH = tab:GetWidth(), tab:GetHeight()

	-- negative inset = the clamp rectangle grows outward on that side
	tab:SetClampedToScreen(true)
	if tab.SetClampRectInsets then
		tab:SetClampRectInsets(0, -math.max(0, mapW - tabW), 0, -(mapH + 5 * scale))
	end
	map:SetClampedToScreen(true)
	if map.SetClampRectInsets then
		map:SetClampRectInsets(0, 0, -((tabH + 5) / scale), 0)
	end
end

local function KeepOnScreen()
	local map, tab = BattlefieldMapFrame, BattlefieldMapTab
	if not (map and tab and DB and DB.clamp and map:IsShown()) then return end

	local tl, tt, tr, tb = tab:GetLeft(), tab:GetTop(), tab:GetRight(), tab:GetBottom()
	local ml, mt, mr, mb = map:GetLeft(), map:GetTop(), map:GetRight(), map:GetBottom()
	if not (tl and tt and tr and tb and ml and mt and mr and mb) then return end

	local uiScale = UIParent:GetEffectiveScale()
	local ts = tab:GetEffectiveScale() / uiScale
	local ms = map:GetEffectiveScale() / uiScale

	-- bounding box of tab + map (+ a little for the border art), in UIParent units
	local pad = 6
	local left   = math.min(tl * ts, ml * ms) - pad
	local right  = math.max(tr * ts, mr * ms) + pad
	local top    = math.max(tt * ts, mt * ms) + pad
	local bottom = math.min(tb * ts, mb * ms) - pad

	local width, height = UIParent:GetWidth(), UIParent:GetHeight()
	local dx, dy = 0, 0
	-- if it's bigger than the screen, keep the top-left (where the tab is) visible
	if right > width then dx = width - right end
	if left + dx < 0 then dx = -left end
	if bottom < 0 then dy = -bottom end
	if top + dy > height then dy = height - top end
	if dx == 0 and dy == 0 then return end

	tab:ClearAllPoints()
	tab:SetPoint("BOTTOMLEFT", UIParent, "BOTTOMLEFT", tl + dx / ts, tb + dy / ts)
	tab:SetUserPlaced(true)   -- so Blizzard saves this position at logout
end

local function KeepOnScreenSoon()
	C_Timer.After(0, KeepOnScreen)
end

-- Blizzard's tab treats every left click as "pick up / drop" (the tab then sticks to the
-- mouse until you click it again) AND starts a second, separate drag of the map frame.
-- With the screen clamp that became very hard to drop. Replace it with a plain
-- press-and-drag: hold the left button on the tab to move, release to drop. Right-click
-- still opens Blizzard's menu (lock, opacity, show party members).
local tabFixed = false
local function InstallTabHandling()
	local tab = BattlefieldMapTab
	if tabFixed or not tab then return end
	tabFixed = true

	tab:RegisterForClicks("RightButtonUp")
	tab:SetScript("OnDragStart", function(self)
		if BattlefieldMapOptions and BattlefieldMapOptions.locked then return end
		self:StartMoving()
	end)
	tab:SetScript("OnDragStop", function(self)
		self:StopMovingOrSizing()
		self:SetUserPlaced(true)
		KeepOnScreen()
	end)
end

-- Party / raid dots are Blizzard's "Show party members" option; expose it here too. With "dots on top" they
-- get a stacking level of their own, added above every other one, so nothing (quest icons, addon pins, the
-- dungeon floor) is drawn over them.
local GROUP_TOP_LEVEL = "PIN_FRAME_LEVEL_MAPMIRROR_GROUP_TOP"

-- Are the positions on the map real? Always yes outside instances. Inside one the game often has no map for
-- the dungeon, so the arrow and the party dots would sit still (or be placed on a picture they don't belong
-- to). See UpdatePositionTrust. Other files ask through MapMirrorPositionsReal().
local positionsReal = true
function MapMirrorPositionsReal() return positionsReal end

local function ApplyGroupMembers()
	local map = BattlefieldMapFrame
	if not (map and DB) then return end
	local provider = map.groupMembersDataProvider
	local pin = provider and provider.pin
	if pin and pin.UseFrameLevelType then
		local mgr = map.GetPinFrameLevelsManager and map:GetPinFrameLevelsManager()
		local topOK = DB.groupOnTop and mgr and mgr.definitions and mgr.definitions[GROUP_TOP_LEVEL]
		pcall(secure, pin.UseFrameLevelType, pin, topOK and GROUP_TOP_LEVEL or "PIN_FRAME_LEVEL_GROUP_MEMBER")
		if pin.ApplyFrameLevel then pcall(secure, pin.ApplyFrameLevel, pin) end
	end
	if pin and pin.SetShouldShowUnits then
		pcall(pin.SetShouldShowUnits, pin, "player", positionsReal)   -- the game's own arrow
	end
	if BattlefieldMapOptions then
		-- (written as the game's own code, so what it reads back from here carries no taint)
		secure(rawset, BattlefieldMapOptions, "showPlayers", DB.showGroup and positionsReal and true or false)
	end
	if map.UpdateUnitsVisibility and BattlefieldMapOptions then
		pcall(secure, map.UpdateUnitsVisibility, map)
	end
end

-- Fog of war. The forever client hides areas you haven't explored and gives addons no data to draw
-- them with (the picture of the undiscovered parts has to ship inside an addon), so MapMirror can't
-- produce the tint itself. The Veilmap addon ships that data and draws the tint on Blizzard's
-- secondary map - the frame MapMirror is built on - so it shows up on the mirror by itself. This
-- just gives you the switch (Veilmap's own setting for the Battlefield Map) next to the others.
local function VeilmapFog()
	local vm = _G.Veilmap
	if type(vm) == "table" and type(vm.db) == "table" and type(vm.RefreshFog) == "function" then
		return vm
	end
	return nil
end

local function ApplyFog()
	local vm = VeilmapFog()
	if not (vm and DB) then return end
	vm.db.fogBattlefieldMap = DB.fog and true or false
	pcall(vm.RefreshFog)
end

local function FogInfo()
	if DB and DB.fogSource == "openmap" then
		local OM = _G.MapMirrorOpenMap
		if not (OM and OM.HasReveal()) then
			return "OpenMap isn't loaded, so there's nothing to draw the unexplored areas from"
		end
		local mapID = BattlefieldMapFrame and BattlefieldMapFrame.GetMapID and BattlefieldMapFrame:GetMapID()
		local pieces = OM.UnexploredPieces(mapID)
		return pieces and ("OpenMap's unexplored areas on the mirror: %d unexplored pieces on this map"):format(#pieces)
			or "OpenMap's unexplored areas on the mirror: OpenMap has no data for this map"
	end
	local vm = VeilmapFog()
	if not vm then
		if type(_G.Veilmap) == "table" then return "Veilmap is loaded but not ready yet" end
		return "no fog addon (Veilmap) installed, so unexplored areas stay hidden by the game's fog of war"
	end
	local mapID = BattlefieldMapFrame and BattlefieldMapFrame.GetMapID and BattlefieldMapFrame:GetMapID()
	local artID = mapID and C_Map and C_Map.GetMapArtID and C_Map.GetMapArtID(mapID)
	local data = artID and type(_G.VeilmapFogData) == "table" and _G.VeilmapFogData[artID]
	return ("Veilmap tint on the mirror: %s; its fog data for this map: %s"):format(
		vm.db.fogBattlefieldMap and "on" or "off", type(data) == "table" and (#data .. " areas") or "none")
end

local function ApplyScale()
	local map = BattlefieldMapFrame
	if map and DB then
		map:SetScale(DB.scale)
		ApplyClamp()
		KeepOnScreen()
	end
end

local function ApplyAlpha()
	local map = BattlefieldMapFrame
	if not (map and DB) then return end
	if map.SetGlobalAlpha then
		secure(map.SetGlobalAlpha, map, DB.alpha)
	end
	if map.BorderFrame then
		map.BorderFrame:SetAlpha(DB.alpha)
	end
end

local function ApplyClickThrough()
	local map = BattlefieldMapFrame
	if not (map and DB) then return end
	local interactive = not DB.clickThrough
	map:EnableMouse(interactive)
	if map.ScrollContainer then
		map.ScrollContainer:EnableMouse(interactive)
		map.ScrollContainer:EnableMouseWheel(interactive)
	end
end

----------------------------------------------------------------------
-- extra zoom
----------------------------------------------------------------------

-- The map zooms in steps, one per mouse-wheel notch, up to a limit the game works out for each map (often
-- only a step or two, and for a dungeon none at all). Those steps are a list on the map's scroll container
-- (zoomLevels, rebuilt for every map it shows). Extra steps are added after the last one, up to "maxZoom"
-- times its scale, each at most ZOOM_STEP_RATIO bigger than the one before. Only this mirror's own container
-- is touched, not the main world map's.
-- (what MapMirror remembers about the container is kept in its own tables, never written into the game's)
local zoomHooked, zoomExtended = setmetatable({}, { __mode = "k" }), setmetatable({}, { __mode = "k" })
local ZOOM_MIN, ZOOM_MAX = 1, 10   -- ZOOM_MAX is only the slider's end; the number box and /mapmirror zoom take any value
local ZOOM_STEP_RATIO = 1.5

local function ExtendZoomLevels(container)
	local levels = container and container.zoomLevels
	if not (DB and type(levels) == "table" and #levels > 0) then return end
	if zoomExtended[container] == levels then return end   -- this list already has its extra steps
	zoomExtended[container] = levels
	local mult = math.max(ZOOM_MIN, tonumber(DB.maxZoom) or 1)
	if mult <= 1.001 then return end
	local last = levels[#levels]
	local steps = math.max(1, math.ceil(math.log(mult) / math.log(ZOOM_STEP_RATIO)))
	-- The game's own code reads these numbers (every pin it adds looks at the zoom range), and anything it
	-- reads that insecure code wrote taints what it is doing, which then makes protected calls like
	-- SetPassThroughButtons on quest pins fail. So the entries are written through securecallfunction
	-- (rawset / table.insert run as the game's own code); the numbers themselves carry no taint.
	for i = 1, steps do
		local level = {}
		secure(rawset, level, "scale", last.scale * mult ^ (i / steps))
		secure(rawset, level, "layerIndex", last.layerIndex)
		secure(table.insert, levels, level)
	end
end

local function ApplyZoom()
	local map = BattlefieldMapFrame
	local container = map and map.ScrollContainer
	if not (container and DB) then return end

	-- at 1 (no extra zoom) and never hooked, the game's zoom code is left completely alone
	if not zoomHooked[container] and math.max(ZOOM_MIN, tonumber(DB.maxZoom) or 1) <= 1.001 then return end
	if not zoomHooked[container] and container.CreateZoomLevels then
		zoomHooked[container] = true
		hooksecurefunc(container, "CreateZoomLevels", ExtendZoomLevels)
	end

	-- rebuild the list from the game's own numbers (the hook adds ours), then keep the view inside it
	if container.mapID and container.CreateZoomLevels then
		pcall(secure, container.CreateZoomLevels, container)
	end
	local levels = container.zoomLevels
	if type(levels) == "table" and #levels > 0 and container.GetCanvasScale then
		local top = levels[#levels].scale
		if container:GetCanvasScale() > top + 0.0001 and container.InstantPanAndZoom then
			pcall(secure, container.InstantPanAndZoom, container, top, container.targetScrollX or 0.5, container.targetScrollY or 0.5)
		end
	end
end

----------------------------------------------------------------------
-- bag bar size
----------------------------------------------------------------------

-- The game's bag bar is one frame (BagsBar) on current clients; where there isn't one, the bag buttons are
-- scaled each by the same amount (they hang from one another, so the row grows or shrinks as a whole).
-- The size is a multiplier on whatever Edit Mode gives the bar. Nothing is touched while it is 1 and has
-- never been changed this session.
local BAG_BUTTONS = {
	"MainMenuBarBackpackButton", "CharacterBag0Slot", "CharacterBag1Slot", "CharacterBag2Slot",
	"CharacterBag3Slot", "CharacterReagentBag0Slot", "KeyRingButton",
}
local bagBarTouched, bagBarApplying, bagBarHooked = false, false, false
local bagBarBase   -- the size the game itself gave BagsBar (Edit Mode's "Size" slider); ours is applied on top

local function BagBarTargets()
	if _G.BagsBar and _G.BagsBar.SetScale then return { _G.BagsBar }, "BagsBar" end
	local list = {}
	for _, name in ipairs(BAG_BUTTONS) do
		local f = _G[name]
		if f and f.SetScale then list[#list + 1] = f end
	end
	return list, "the bag buttons"
end

local function ApplyBagBar()
	if not DB then return end
	local bar = _G.BagsBar
	-- BagsBar is an Edit Mode frame: the game calls SetScale on it whenever its Size slider or the layout
	-- changes. Watch for that, remember the game's value, and put ours on top of it.
	if bar and bar.SetScale and not bagBarHooked then
		bagBarHooked = true
		bagBarBase = bar:GetScale()
		hooksecurefunc(bar, "SetScale", function(self)
			if bagBarApplying then return end
			bagBarBase = self:GetScale()
			C_Timer.After(0, ApplyBagBar)
		end)
	end

	local mult = math.max(0.1, tonumber(DB.bagBarScale) or 1)
	if mult == 1 and not bagBarTouched then return end
	if InCombatLockdown and InCombatLockdown() then
		bagBarTouched = true   -- PLAYER_REGEN_ENABLED applies it
		return
	end
	local targets = BagBarTargets()
	if #targets == 0 then return end
	bagBarTouched = mult ~= 1
	bagBarApplying = true
	for _, f in ipairs(targets) do
		local base = (f == bar) and bagBarBase or 1
		pcall(f.SetScale, f, base * mult)
	end
	bagBarApplying = false
end

----------------------------------------------------------------------
-- pin stacking order
----------------------------------------------------------------------

-- Pins ask the map for a frame level by name. Blizzard's secondary map does not
-- define the quest-related names, so register them. Quest layers go just under
-- the group/flag/player pins so your own arrow is never hidden by a quest icon.
local function AddPinLevels(map)
	local mgr = map:GetPinFrameLevelsManager()
	if not mgr then
		Note("no pin frame levels manager")
		return
	end

	local maxQuests = (C_QuestLog and C_QuestLog.GetMaxNumQuests and C_QuestLog.GetMaxNumQuests()) or 35
	local offerRange = (QuestOfferDataProviderMixin and QuestOfferDataProviderMixin.PIN_LEVEL_RANGE) or 1

	local function exists(name)
		return mgr.definitions and mgr.definitions[name] ~= nil
	end

	local function placeAbove(name, ref, range)
		if mgr.InsertFrameLevelAbove and exists(ref) then
			return secure(mgr.InsertFrameLevelAbove, mgr, name, ref, range)
		else
			return secure(mgr.AddFrameLevel, mgr, name, range)
		end
	end

	local function placeBelow(name, ref, range)
		if mgr.InsertFrameLevelBelow and exists(ref) then
			return secure(mgr.InsertFrameLevelBelow, mgr, name, ref, range)
		else
			return secure(mgr.AddFrameLevel, mgr, name, range)
		end
	end

	-- the built-in "unexplored" dimming goes on first, just above fog of war and below everything else
	-- (so Blizzard's explored-area layer, which sits higher, shows at full brightness over it)
	placeAbove(MAPMIRROR_FOG_LEVEL, "PIN_FRAME_LEVEL_FOG_OF_WAR")

	-- the quest area highlight sits right above that, like on the big map
	placeAbove("PIN_FRAME_LEVEL_QUEST_BLOB", exists(MAPMIRROR_FOG_LEVEL) and MAPMIRROR_FOG_LEVEL or "PIN_FRAME_LEVEL_FOG_OF_WAR")

	-- everything else: bottom-to-top, each directly under the vehicle/group tier
	local anchor = "PIN_FRAME_LEVEL_VEHICLE_BELOW_GROUP_MEMBER"
	-- HandyNotes pins use this level; Blizzard's secondary map normally has it already
	if not exists("PIN_FRAME_LEVEL_AREA_POI") then
		placeBelow("PIN_FRAME_LEVEL_AREA_POI", anchor)
	end
	-- Naowh's gather icons go under the quest and addon icons, so they never cover a quest giver
	placeBelow(MAPMIRROR_GATHER_LEVEL, "PIN_FRAME_LEVEL_AREA_POI")
	placeBelow("PIN_FRAME_LEVEL_QUEST_OFFER", anchor, offerRange)
	placeBelow("PIN_FRAME_LEVEL_BONUS_OBJECTIVE", anchor)
	placeBelow("PIN_FRAME_LEVEL_WORLD_QUEST", anchor, 500)
	placeBelow("PIN_FRAME_LEVEL_QUEST_PING", anchor)
	placeBelow("PIN_FRAME_LEVEL_TRACKED_CONTENT", anchor)
	placeBelow("PIN_FRAME_LEVEL_ACTIVE_QUEST", anchor, maxQuests)
	placeBelow("PIN_FRAME_LEVEL_SUPER_TRACKED_CONTENT", anchor)
	placeBelow("PIN_FRAME_LEVEL_SUPER_TRACKED_QUEST", anchor)
	placeBelow("PIN_FRAME_LEVEL_WAYPOINT_LOCATION", "PIN_FRAME_LEVEL_GROUP_MEMBER")

	-- OpenMap's dungeon floor art covers everything below the group / player pins (inside a dungeon the
	-- world-map pins under it mean nothing). Inserted last so it's highest. (Its boss markers are children of
	-- the floor pin, so they need no level of their own.) The map refuses a level when it has run out of room;
	-- the floor then shares the points-of-interest level, which still works, and /mapmirror debug says so.
	if placeBelow(MAPMIRROR_DUNGEON_LEVEL, anchor) == false then
		Note("dungeon floor level not added (the map is out of frame levels); floors use the POI level")
	end

	-- last of all, above everything: OpenMap's friend / guild dots, then over them the party / raid dots
	-- (see ApplyGroupMembers)
	if not exists("PIN_FRAME_LEVEL_MAPMIRROR_PEOPLE_TOP") and secure(mgr.AddFrameLevel, mgr, "PIN_FRAME_LEVEL_MAPMIRROR_PEOPLE_TOP", 1) == false then
		Note("friend dot level not added (the map is out of frame levels); they stay at the normal level")
	end
	if not exists(GROUP_TOP_LEVEL) and secure(mgr.AddFrameLevel, mgr, GROUP_TOP_LEVEL, 1) == false then
		Note("party dot level not added (the map is out of frame levels); dots stay at their normal level")
	end
end

----------------------------------------------------------------------
-- data providers
----------------------------------------------------------------------

local function SyncGroup(map, group, wanted)
	for _, name in ipairs(GROUPS[group]) do
		local existing = added[name]

		if wanted and not existing then
			local mixin = _G[name]
			if type(mixin) ~= "table" then
				Note("skipped (not on this client): " .. name)
			else
				local ok, err = pcall(function()
					local provider = secure(CreateFromMixins, mixin)
					if name == "WorldMap_WorldQuestDataProviderMixin" then
						if provider.SetMatchWorldMapFilters then provider:SetMatchWorldMapFilters(true) end
						if provider.SetUsesSpellEffect then provider:SetUsesSpellEffect(true) end
					end
					secure(map.AddDataProvider, map, provider)
					added[name] = provider
				end)
				Note(ok and ("added: " .. name) or ("FAILED: " .. name .. " -> " .. tostring(err)))
			end

		elseif not wanted and existing then
			pcall(secure, map.RemoveDataProvider, map, existing)
			added[name] = nil
			Note("removed: " .. name)
		end
	end
end

local function RefreshProviders(map)
	if map:IsShown() and map.RefreshAllDataProviders then
		pcall(secure, map.RefreshAllDataProviders, map)
	end
end

----------------------------------------------------------------------
-- HandyNotes + TomTom
----------------------------------------------------------------------

local TOMTOM_PIN = "MapMirrorTomTomPinTemplate"

-- TomTom waypoints are tables: { mapID, x, y, title = ... } (older builds: { mapID, floor, x, y }).
local function WaypointXY(uid)
	local a, b, c = uid[2], uid[3], uid[4]
	if type(c) == "number" then return b, c end
	return a, b
end

local MODIFIER_DOWN = { A = IsAltKeyDown, C = IsControlKeyDown, S = IsShiftKeyDown }

MapMirrorTomTomProviderMixin = CreateFromMixins(MapCanvasDataProviderMixin)

function MapMirrorTomTomProviderMixin:OnAdded(map)
	MapCanvasDataProviderMixin.OnAdded(self, map)
	-- modifier + right-click on the mirror creates a waypoint, like TomTom does on the big map
	self.clickHandler = function(canvas, button)
		return self:OnCanvasClick(canvas, button)
	end
	map:AddCanvasClickHandler(self.clickHandler, 10)
end

function MapMirrorTomTomProviderMixin:OnRemoved(map)
	if self.clickHandler then
		map:RemoveCanvasClickHandler(self.clickHandler, 10)
		self.clickHandler = nil
	end
	MapCanvasDataProviderMixin.OnRemoved(self, map)
end

function MapMirrorTomTomProviderMixin:OnCanvasClick(canvas, button)
	if button ~= "RightButton" or not (TomTom and TomTom.AddWaypoint) then
		return false
	end
	local profile = TomTom.profile or (TomTom.db and TomTom.db.profile)
	local mods = profile and profile.worldmap and profile.worldmap.create_modifier
	if type(mods) ~= "string" or mods == "" then
		return false
	end
	for mod in mods:gmatch("[ACS]") do
		if not (MODIFIER_DOWN[mod] and MODIFIER_DOWN[mod]()) then
			return false
		end
	end

	local mapID = canvas:GetMapID()
	local x, y = canvas:GetNormalizedCursorPosition()
	if not (mapID and x and y) then
		return false
	end

	local title = (TomTomLocals and TomTomLocals["TomTom waypoint"]) or "TomTom waypoint"
	pcall(TomTom.AddWaypoint, TomTom, mapID, x, y, { title = title, source = "MapMirror" })
	return true
end

function MapMirrorTomTomProviderMixin:RemoveAllData()
	local map = self:GetMap()
	if map then
		map:RemoveAllPinsByTemplate(TOMTOM_PIN)
	end
end

function MapMirrorTomTomProviderMixin:RefreshAllData()
	local map = self:GetMap()
	if not map then return end
	map:RemoveAllPinsByTemplate(TOMTOM_PIN)

	local mapID = map:GetMapID()
	local all = TomTom and TomTom.waypoints
	local list = mapID and all and all[mapID]
	if type(list) ~= "table" then return end

	for _, uid in pairs(list) do
		if type(uid) == "table" then
			local x, y = WaypointXY(uid)
			if type(x) == "number" and type(y) == "number" and x >= 0 and x <= 1 and y >= 0 and y <= 1 then
				map:AcquirePin(TOMTOM_PIN, uid, x, y)
			end
		end
	end
end

-- Icons from other addons, via HereBeDragons-Pins. Each addon family may carry its own copy of
-- the library (Questie ships "HereBeDragonsQuestie-Pins-2.0"), so every copy is read.
local HBD_PIN = "MapMirrorHBDPinTemplate"
local HBD_HOOKED = { "AddWorldMapIconMap", "AddWorldMapIconWorld", "RemoveWorldMapIcon", "RemoveAllWorldMapIcons" }

-- Any library that looks like HereBeDragons-Pins counts, whatever it is called (an addon may carry
-- a renamed private copy), and the coordinate maths can come from any copy of HereBeDragons itself.
-- Older copies expose the tables `worldmapPins` (icon -> { uiMapID, x, y, instanceID }) and `worldmapPinRegistry` (owner -> icons).
-- Questie 12.21 keeps them private and offers EnumerateRegisteredWorldMapIcons() instead (same icon -> registration pairs,
-- but no owners, so all of its icons count as Questie's).
local function LooksLikePinsLib(lib)
	if type(lib) ~= "table" then return false end
	if type(lib.worldmapPins) == "table" and type(lib.worldmapPinRegistry) == "table" then return true end
	return type(lib.EnumerateRegisteredWorldMapIcons) == "function"
end

-- icon, registration pairs of a pins library, whichever way it offers them
local function SourceIcons(lib)
	if type(lib.worldmapPins) == "table" then return pairs(lib.worldmapPins) end
	local ok, iter, state, first = pcall(lib.EnumerateRegisteredWorldMapIcons)
	if ok and type(iter) == "function" then return iter, state, first end
	return pairs({})
end

local function LooksLikeHBD(lib)
	return type(lib) == "table" and type(lib.GetZoneCoordinatesFromWorldInstance) == "function"
end

local function FindHBD(pinsName)
	if LibStub and LibStub.libs then
		-- the copy that belongs with this pins library ("X-Pins-2.0" goes with "X-2.0")
		if pinsName then
			local partner = LibStub:GetLibrary((pinsName:gsub("%-Pins", "")), true)
			if LooksLikeHBD(partner) then return partner end
		end
		-- otherwise the standard one, then any copy at all: they all carry the same map data
		local standard = LibStub:GetLibrary("HereBeDragons-2.0", true)
		if LooksLikeHBD(standard) then return standard end
		for _, lib in pairs(LibStub.libs) do
			if LooksLikeHBD(lib) then return lib end
		end
	end
	return nil
end

-- Questie 12.9 no longer registers its HereBeDragons copy with LibStub: it is a Questie module,
-- kept in QuestieLoader._modules (read directly: ImportModule would create an empty placeholder).
local function QuestieSource()
	local loader = _G.QuestieLoader
	local modules = type(loader) == "table" and loader._modules
	if type(modules) ~= "table" then return nil end
	local pins = modules.HBDPins
	if not LooksLikePinsLib(pins) then return nil end
	local hbd = modules.HBD
	if not LooksLikeHBD(hbd) then hbd = FindHBD(nil) end
	if not hbd then return nil end
	return { name = "Questie (HBDPins module)", lib = pins, hbd = hbd }
end

local function HBDSources()
	local sources = {}
	if LibStub and LibStub.libs then
		for name, lib in pairs(LibStub.libs) do
			if type(name) == "string" and LooksLikePinsLib(lib) then
				local hbd = FindHBD(name)
				if hbd then
					sources[#sources + 1] = { name = name, lib = lib, hbd = hbd }
				end
			end
		end
	end
	local questie = QuestieSource()
	if questie then
		sources[#sources + 1] = questie
	end
	table.sort(sources, function(a, b) return a.name < b.name end)
	return sources
end

-- Which addon an icon belongs to, and what kind of icon it is, so single kinds can be switched off (the icon-type
-- list, /mapmirror types). The owner is whoever registered the icon with the library.
Ext.OWNER_GLOBALS = { "Questie", "GatherMate2", "TomTom", "Routes", "HandyNotes", "NaowhForever" }
Ext.ownerNames = {}
function Ext.OwnerName(ref, sourceName)
	local cached = Ext.ownerNames[ref]
	if cached then return cached end
	local name
	for _, global in ipairs(Ext.OWNER_GLOBALS) do
		if ref == _G[global] then name = global; break end
	end
	if not name and type(ref) == "table" then
		local n = ref.name or ref.moduleName or ref.addonName
		if type(n) == "string" and n ~= "" then name = n end
	elseif not name and type(ref) == "string" then
		name = ref
	end
	if not name then
		name = (sourceName and sourceName:find("Questie", 1, true)) and "Questie" or "other"
	end
	Ext.ownerNames[ref] = name
	return name
end

function Ext.IconOwners(source)
	local owners = {}
	local registry = source.lib.worldmapPinRegistry
	if type(registry) == "table" then
		for ref, set in pairs(registry) do
			if type(set) == "table" then
				local name = Ext.OwnerName(ref, source.name)
				for icon in pairs(set) do owners[icon] = name end
			end
		end
	end
	return owners
end

-- every kind of icon seen so far: key = "Owner|id" -> { owner, id, atlas, tex, here = how many on the current map }
Ext.seenTypes = {}
-- The game hands textures out as file numbers; where it can turn one back into a file name, do (readable labels and
-- name checks for flight masters).
function Ext.TextureName(tex)
	if type(tex) == "string" then return tex end
	if type(tex) == "number" and C_Texture and C_Texture.GetFilenameFromFileDataID then
		local ok, name = pcall(C_Texture.GetFilenameFromFileDataID, tex)
		if ok and type(name) == "string" and name ~= "" then return name end
	end
end

-- Questie's own picture names, in words (the file name stays in brackets)
Ext.QUESTIE_NAMES = {
	available = "Quest available", available_gray = "Quest available (grey, low level)", complete = "Quest turn-in",
	incomplete = "Quest in progress", repeatable = "Repeatable quest", repeatable_complete = "Repeatable quest turn-in",
	eventquest = "Event quest", eventquest_complete = "Event quest turn-in", pvpquest = "PvP quest",
	pvpquest_complete = "PvP quest turn-in", slay = "Kill objective", loot = "Loot objective", event = "Event objective",
	object = "Object objective", talk = "Talk objective", interact = "Interact objective", glow = "Highlight glow",
	node_herb = "Herb node", node_ore = "Ore node", node_fish = "Fishing node", chest = "Treasure chest",
	mount_up = "Mount up", petbattle = "Pet battle", sod_rune = "Rune",
}

function Ext.TypeLabel(t)
	local id = t.id
	local num = id:match("^tex:(%d+)$")
	if num then
		local name = Ext.TextureName(tonumber(num))
		if name then id = "tex:" .. (name:match("([^\\/]+)$") or name) end
	end
	local label = id:gsub("^atlas:", ""):gsub("^tex:", ""):gsub("%.%a+$", "")
	if t.owner == "Questie" then
		local friendly = Ext.QUESTIE_NAMES[label:lower()]
		if friendly then return friendly .. "  (" .. label .. ")" end
	end
	return label
end

-- Is this kind of icon a flight master? A tick on the Icon kinds list decides; otherwise its picture's name does.
function Ext.IsFlightKind(key, t)
	local marked = DB and DB.flightTypes and DB.flightTypes[key]
	if marked ~= nil then return marked end
	if t.autoFlight == nil then
		local names = { tostring(t.atlas or ""), tostring(t.id or "") }
		local file = t.tex ~= nil and Ext.TextureName(t.tex)
		if file then names[#names + 1] = file end
		t.autoFlight = false
		for _, n in ipairs(names) do
			n = n:lower()
			if n:find("flight", 1, true) or n:find("taxi", 1, true) then t.autoFlight = true end
		end
	end
	return t.autoFlight
end

MapMirrorHBDProviderMixin = CreateFromMixins(MapCanvasDataProviderMixin)

function MapMirrorHBDProviderMixin:RemoveAllData()
	local map = self:GetMap()
	if map then
		map:RemoveAllPinsByTemplate(HBD_PIN)
	end
end

function MapMirrorHBDProviderMixin:RefreshAllData()
	local map = self:GetMap()
	if not map then return end
	map:RemoveAllPinsByTemplate(HBD_PIN)

	local mapID = map:GetMapID()
	if not mapID then return end
	local mgr = map:GetPinFrameLevelsManager()
	local hidden = DB and DB.hiddenTypes or {}
	local hiddenOwners = DB and DB.hiddenOwners or {}
	for _, t in pairs(Ext.seenTypes) do t.here = 0 end
	-- with GatherMate2 as the gather source, its herb / ore pictures are left out here (the gather provider draws them)
	local skipGM = (DB and DB.gather and Ext.GatherBackend() == "gathermate") and Ext.GMHerbOreTextures() or nil

	for _, source in ipairs(HBDSources()) do
		-- TomTom's own world-map icons are drawn by the TomTom provider above; don't double up
		local ttIcons = _G.TomTom and source.lib.worldmapPinRegistry and source.lib.worldmapPinRegistry[_G.TomTom]
		local owners = Ext.IconOwners(source)

		for icon, data in SourceIcons(source.lib) do
			-- icons that belong to exactly this map (the common case: town services, quest givers, nodes)
			if data.uiMapID == mapID and not (ttIcons and ttIcons[icon])
				and MapMirrorHBDPinMixin.HasDrawableTexture(icon) then
				local x, y = source.hbd:GetZoneCoordinatesFromWorldInstance(data.x, data.y, data.instanceID, mapID)
				if type(x) == "number" and type(y) == "number" and x >= 0 and x <= 1 and y >= 0 and y <= 1 then
					local level = data.frameLevelType
					if level and not (mgr and mgr.definitions and mgr.definitions[level]) then
						level = nil
					end
					local id, atlas, tex = MapMirrorHBDPinMixin.TypeInfo(icon)
					local owner = owners[icon] or (source.name:find("Questie", 1, true) and "Questie") or "other"
					local key = owner .. "|" .. id
					local seen = Ext.seenTypes[key]
					if not seen then
						seen = { owner = owner, id = id, atlas = atlas, tex = tex, here = 0 }
						Ext.seenTypes[key] = seen
					end
					seen.here = seen.here + 1
					local skip = hidden[key] or hiddenOwners[owner] or Ext.OwnerHidden(owner)
						or (skipGM and owner == "GatherMate2" and tex ~= nil and skipGM[tostring(tex):lower()])
					if not skip then
						map:AcquirePin(HBD_PIN, icon, x, y, level, Ext.IsFlightKind(key, seen), key)
					end
				end
			end
		end
	end
end

-- Questie registers thousands of icons in bursts; redraw once things settle.
local hbdDirty = false
local function MarkHBDDirty()
	if hbdDirty then return end
	hbdDirty = true
	C_Timer.After(0.5, function()
		hbdDirty = false
		local provider = added.addonIcons
		local map = provider and provider:GetMap()
		if map and map:IsShown() then
			pcall(provider.RefreshAllData, provider)
		end
	end)
end

local hbdHooked = {}
local function HookHBD()
	for _, source in ipairs(HBDSources()) do
		if not hbdHooked[source.lib] then
			hbdHooked[source.lib] = true
			for _, name in ipairs(HBD_HOOKED) do
				if type(source.lib[name]) == "function" then
					hooksecurefunc(source.lib, name, MarkHBDDirty)
				end
			end
		end
	end
end

-- Player position marker. Blizzard's own arrow depends on C_Map.GetPlayerMapPosition, which many
-- instances don't answer. When it doesn't, work the position out from the world coordinates
-- (UnitPosition) and draw our own arrow. If the client can't do that either, nothing is drawn.
local PLAYER_PIN = "MapMirrorPlayerPinTemplate"

-- In a dungeon the game hides, the locator (DungeonLocator.lua) works the position out from flight-master
-- distances. Only asked while the option is on; nil when it has no fresh fix on this map.
local function LocatorPosition(mapID)
	local L = _G.MapMirrorLocator
	if not (L and DB and DB.dungeonPos and mapID) then return nil end
	local id = L.InstanceID()
	if not id then return L.MapPosition(mapID) end
	-- the map on the mirror, if it belongs to this instance
	local ok, inst = pcall(C_Map.GetWorldPosFromMapPos, mapID, CreateVector2D(0.5, 0.5))
	if ok and inst == id then return L.MapPosition(mapID) end
	-- Otherwise the mirror shows a picture of the dungeon over some other map (OpenMap's floor art, stretched over the
	-- whole mirror). The picture is the dungeon's own map, so the place on that map is the place on the picture.
	local list = Ext.WorldMapsOf(id)
	if #list == 0 then return nil end
	local best = L.BestMap(list, Ext.lastWorldMap)
	if not best then return nil end
	Ext.lastWorldMap = best
	return L.MapPosition(best)
end

-- The best facing there is: the game's, else (in a dungeon) the locator's view / walking direction.
local function PlayerFacing()
	local f = GetPlayerFacing and GetPlayerFacing()
	if issecretvalue and issecretvalue(f) then f = nil end
	if type(f) ~= "number" then
		local L = _G.MapMirrorLocator
		f = L and DB and DB.dungeonPos and L.Facing() or nil
	end
	return f
end

local function FallbackPlayerPosition(mapID)
	if not (C_Map and C_Map.GetPlayerMapPosition) then return nil end
	-- a fresh locator fix wins: inside the dungeons it works for, the game's own answer is the one that sits still
	local lx, ly = LocatorPosition(mapID)
	if lx then return lx, ly end
	local ok, native = pcall(C_Map.GetPlayerMapPosition, "player", mapID)
	if ok and native then
		return nil   -- the map has a position, so Blizzard's own arrow is showing
	end
	if not (UnitPosition and C_Map.GetMapPosFromWorldPos and CreateVector2D) then return nil end

	local ok2, x, y = pcall(function()
		local a, b, _, instanceID = UnitPosition("player")
		if not (a and b and instanceID) then return nil end
		local _, pos = C_Map.GetMapPosFromWorldPos(instanceID, CreateVector2D(a, b), mapID)
		if not pos then return nil end
		if pos.GetXY then return pos:GetXY() end
		return pos.x, pos.y
	end)
	if ok2 and type(x) == "number" and type(y) == "number" and x >= 0 and x <= 1 and y >= 0 and y <= 1 then
		return x, y
	end
	return nil
end

MapMirrorPlayerProviderMixin = CreateFromMixins(MapCanvasDataProviderMixin)

function MapMirrorPlayerProviderMixin:RemoveAllData()
	local map = self:GetMap()
	if map then
		map:RemoveAllPinsByTemplate(PLAYER_PIN)
	end
	self.pin = nil
end

function MapMirrorPlayerProviderMixin:RefreshAllData()
	self:RemoveAllData()
	self:UpdatePlayer()
end

function MapMirrorPlayerProviderMixin:UpdatePlayer()
	local map = self:GetMap()
	if not map then return end

	local mapID = map:GetMapID()
	local x, y
	if mapID and positionsReal then
		x, y = FallbackPlayerPosition(mapID)
	end

	if x then
		local facing = PlayerFacing()
		if self.pin then
			self.pin:SetPosition(x, y)
			self.pin:SetFacing(facing)
		else
			self.pin = map:AcquirePin(PLAYER_PIN, x, y, facing)
		end
	elseif self.pin then
		map:RemovePin(self.pin)
		self.pin = nil
	end
end

-- Your position on a map: the game's own answer, else worked out from world coordinates.
local function PlayerPositionOn(mapID)
	local lx, ly = LocatorPosition(mapID)
	if lx then return lx, ly end
	if C_Map and C_Map.GetPlayerMapPosition then
		local ok, pos = pcall(C_Map.GetPlayerMapPosition, mapID, "player")
		if ok and pos and pos.GetXY then
			local x, y = pos:GetXY()
			if type(x) == "number" and type(y) == "number" and not (x == 0 and y == 0) then return x, y end
		end
	end
	if UnitPosition and C_Map and C_Map.GetMapPosFromWorldPos and CreateVector2D then
		local ok, x, y = pcall(function()
			local a, b, _, instanceID = UnitPosition("player")
			if not (a and b and instanceID) then return nil end
			local _, pos = C_Map.GetMapPosFromWorldPos(instanceID, CreateVector2D(a, b), mapID)
			if not pos then return nil end
			if pos.GetXY then return pos:GetXY() end
			return pos.x, pos.y
		end)
		if ok and type(x) == "number" and type(y) == "number" and x >= 0 and x <= 1 and y >= 0 and y <= 1 then return x, y end
	end
end

-- In an instance a position counts as real once it has been seen to change on the map being shown, and stops
-- counting if you run for two seconds and it doesn't. No position at all is not real either. Standing still
-- right after zoning shows nothing until you take a step.
local trust = { mapID = nil, lastX = nil, lastY = nil, moved = false, still = 0, why = "" }

function MapMirrorResetPositionTrust()
	trust.mapID, trust.lastX, trust.lastY, trust.moved, trust.still = nil, nil, nil, false, 0
end

local function UpdatePositionTrust()
	local map = BattlefieldMapFrame
	if not (DB and ready and map) then return end
	local real, why = true, "not in an instance"
	if DB.hideFakePositions and IsInInstance and IsInInstance() then
		local mapID = map:GetMapID()
		if trust.mapID ~= mapID then
			MapMirrorResetPositionTrust()
			trust.mapID = mapID
		end
		local x, y
		if mapID then x, y = PlayerPositionOn(mapID) end
		if not x then
			real, why = false, "the game gives no position for you on this map"
		else
			local moving = false
			pcall(function() moving = GetUnitSpeed("player") > 0 end)
			if trust.lastX and math.abs(x - trust.lastX) + math.abs(y - trust.lastY) > 0.00001 then
				trust.moved, trust.still = true, 0
			elseif moving then
				trust.still = trust.still + 1
				if trust.still >= 20 then trust.moved = false end
			end
			trust.lastX, trust.lastY = x, y
			real = trust.moved
			why = real and "position moves with you" or "position hasn't moved with you yet"
		end
	elseif not DB.hideFakePositions then
		why = "hiding turned off"
	end
	trust.why = why
	if real ~= positionsReal then
		positionsReal = real
		ApplyGroupMembers()
		local player = added.playerMarker
		if player and player:GetMap() then player:UpdatePlayer() end
		local people = added.openMapPeople
		if people and people:GetMap() then pcall(people.RefreshAllData, people) end
	elseif not real then
		ApplyGroupMembers()   -- the game can bring its arrow back; keep it away
	end
end

function MapMirrorPositionStatus()
	return positionsReal, trust.why
end

-- Some clients (the forever client in classic dungeons, for one) answer "no map" for a player
-- inside an instance, so the game falls back to the world map. The dungeon's map still exists in
-- the game's own map data (often unlinked from the world map hierarchy, i.e. "hidden"), and we know
-- which dungeon we are in from GetInstanceInfo, so it is found from the game's data alone - no
-- dungeon addon is involved. Three ways, in order:
--   1. HereBeDragons' table of { instance, mapType } per map (if any addon carries it)
--   2. the client's dungeon maps under the world map, matched on the instance they belong to
--   3. every map the client knows, matched on name (and type) against the instance's name
local DUNGEON_MAP_TYPE = (Enum and Enum.UIMapType and Enum.UIMapType.Dungeon) or 4
local MAP_SCAN_LIMIT = 5000
local instanceMaps = {}        -- instanceID -> uiMapID, or false while none is known
local instanceMapSource = {}   -- instanceID -> how it was found, for /mapmirror where

local function NormalizeName(name)
	name = tostring(name or ""):lower()
	name = name:gsub("^the%s+", "")
	name = name:gsub("[^%w]", "")
	return name
end

-- every map the client knows whose name matches the instance's name
local function ScanMapsByName(instanceName)
	local wanted = NormalizeName(instanceName)
	if wanted == "" or not (C_Map and C_Map.GetMapInfo) then return {} end

	local exactDungeon, prefixDungeon, exactOther = {}, {}, {}
	for mapID = 1, MAP_SCAN_LIMIT do
		local ok, info = pcall(C_Map.GetMapInfo, mapID)
		if ok and type(info) == "table" and type(info.name) == "string" then
			local name = NormalizeName(info.name)
			local mapType = info.mapType
			if mapType == DUNGEON_MAP_TYPE then
				if name == wanted then
					exactDungeon[#exactDungeon + 1] = mapID
				elseif name:sub(1, #wanted) == wanted then
					prefixDungeon[#prefixDungeon + 1] = mapID      -- e.g. "Scarlet Monastery - Library"
				end
			elseif name == wanted and (mapType == 5 or mapType == 6) then
				exactOther[#exactOther + 1] = mapID               -- micro / orphan maps that hold dungeon art
			end
		end
	end

	if #exactDungeon > 0 then return exactDungeon end
	if #prefixDungeon > 0 then return prefixDungeon end
	return exactOther
end

-- Every map the client has a world rectangle for inside this instance, art or no art: the ones that can turn a
-- world position into a place on a picture of the dungeon. Found by asking every map ID once (cached).
function Ext.WorldMapsOf(instanceID)
	local cached = Ext.instanceWorldMaps[instanceID]
	if cached then return cached end
	local found = {}
	if C_Map and C_Map.GetMapInfo and C_Map.GetWorldPosFromMapPos and CreateVector2D then
		local center = CreateVector2D(0.5, 0.5)
		for mapID = 1, 4000 do
			if C_Map.GetMapInfo(mapID) then
				local ok, inst = pcall(C_Map.GetWorldPosFromMapPos, mapID, center)
				if ok and inst == instanceID then found[#found + 1] = mapID end
			end
		end
	end
	Ext.instanceWorldMaps[instanceID] = found
	return found
end

local function FindInstanceMap(instanceID, instanceName)
	local cached = instanceMaps[instanceID]
	if cached ~= nil then
		return cached or nil
	end

	local candidates, source = {}, nil

	-- 1. HereBeDragons keeps { instance, mapType, name } for every map (several addons carry a copy)
	if LibStub and LibStub.libs then
		for name, lib in pairs(LibStub.libs) do
			if type(name) == "string" and name:match("^HereBeDragons[%w]*%-2%.0$")
				and type(lib) == "table" and type(lib.mapData) == "table" then
				for mapID, info in pairs(lib.mapData) do
					if type(info) == "table" and info.instance == instanceID and info.mapType == DUNGEON_MAP_TYPE then
						candidates[#candidates + 1] = mapID
						source = "HereBeDragons map data"
					end
				end
			end
		end
	end

	-- 2. the client's own list of dungeon maps, and which instance each one is in
	if #candidates == 0 and C_Map and C_Map.GetMapChildrenInfo and C_Map.GetWorldPosFromMapPos and CreateVector2D then
		pcall(function()
			local root = (C_Map.GetFallbackWorldMapID and C_Map.GetFallbackWorldMapID()) or 947
			local center = CreateVector2D(0.5, 0.5)
			for _, info in ipairs(C_Map.GetMapChildrenInfo(root, DUNGEON_MAP_TYPE, true) or {}) do
				local mapInstance = C_Map.GetWorldPosFromMapPos(info.mapID, center)
				if mapInstance == instanceID then
					candidates[#candidates + 1] = info.mapID
					source = "the client's dungeon map list"
				end
			end
		end)
	end

	-- 3. hidden maps aren't in that list: match every map on the instance's name
	if #candidates == 0 and instanceName then
		candidates = ScanMapsByName(instanceName)
		if #candidates > 0 then source = "a name match on the client's map data" end
	end

	-- a dungeon with several floors has several maps; without a position we can't tell which
	-- floor you are on, so take the lowest-numbered one that has art
	table.sort(candidates)
	local chosen
	for _, mapID in ipairs(candidates) do
		if not (C_Map and C_Map.MapHasArt) or C_Map.MapHasArt(mapID) then
			chosen = mapID
			break
		end
	end
	instanceMaps[instanceID] = chosen or false
	instanceMapSource[instanceID] = chosen and source or nil
	-- every map of the dungeon that has art (its floors or wings): the locator picks among them by where you are
	local withArt = {}
	for _, mapID in ipairs(candidates) do
		if not (C_Map and C_Map.MapHasArt) or C_Map.MapHasArt(mapID) then withArt[#withArt + 1] = mapID end
	end
	Ext.instanceCandidates[instanceID] = withArt
	return chosen
end

local function InstanceMapForPlayer()
	if not (DB and DB.instanceMaps and C_Map and C_Map.GetBestMapForUnit and IsInInstance and GetInstanceInfo) then
		return nil
	end
	if not IsInInstance() then return nil end
	if C_Map.GetBestMapForUnit("player") then return nil end   -- the client knows the map; use Blizzard's choice
	local instanceName, _, _, _, _, _, _, instanceID = GetInstanceInfo()
	if not instanceID then return nil end
	return FindInstanceMap(instanceID, instanceName)
end

-- A map id the client refuses to show is remembered, so we say so once and use the game's choice
-- instead of retrying (and failing) every half second.
local badMaps = {}
local lastErrors = {}   -- shown by /mapmirror status

local function RememberError(text)
	lastErrors[#lastErrors + 1] = text
	if #lastErrors > 5 then table.remove(lastErrors, 1) end
end

local function SafeSetMap(map, mapID)
	if badMaps[mapID] then return false end
	local ok, err = pcall(secure, map.SetMapID, map, mapID)
	if not ok then
		badMaps[mapID] = true
		local text = ("couldn't show map %s on the mirror (%s); using the game's own choice instead"):format(tostring(mapID), tostring(err))
		RememberError(text)
		Print(text)
	end
	return ok
end

-- In a dungeon with several floors or wings the game can't say which one you are in, but the locator can: the
-- map of the dungeon that holds your position.
function Ext.FloorForFix()
	local L = _G.MapMirrorLocator
	if not (L and DB and DB.dungeonPos) then return nil end
	local id = L.InstanceID()
	local list = id and Ext.instanceCandidates[id]
	if not (list and #list >= 2) then return nil end
	local current = BattlefieldMapFrame and BattlefieldMapFrame.GetMapID and BattlefieldMapFrame:GetMapID()
	local best = L.BestMap(list, current)
	if best and not badMaps[best] then return best end
end

-- Caves, mines and the like out in the world. The client picks the zone's map for you there, even when the place has a
-- map of its own (a dungeon-type map, or a "micro" map) that is a child of the zone. They are found by the name of the
-- sub-zone you stand in (Fargodeep Mine ...): one scan of every map the client knows builds the index, once.
Ext.MICRO_MAP_TYPE, Ext.ORPHAN_MAP_TYPE = 5, 6
Ext.caveCache = {}     -- "base|name" -> { id, mapType } or false (Ext.caveIndex: normalized name -> list of { id, mapType, parent })

function Ext.CaveIndex()
	if Ext.caveIndex then return Ext.caveIndex end
	local caveIndex = {}
	Ext.caveIndex = caveIndex
	if not (C_Map and C_Map.GetMapInfo) then return caveIndex end
	for mapID = 1, MAP_SCAN_LIMIT do
		local ok, info = pcall(C_Map.GetMapInfo, mapID)
		if ok and type(info) == "table" and type(info.name) == "string"
			and (info.mapType == DUNGEON_MAP_TYPE or info.mapType == Ext.MICRO_MAP_TYPE or info.mapType == Ext.ORPHAN_MAP_TYPE) then
			local n = NormalizeName(info.name)
			local list = caveIndex[n]
			if not list then list = {}; caveIndex[n] = list end
			list[#list + 1] = { id = mapID, mapType = info.mapType, parent = info.parentMapID }
		end
	end
	for _, list in pairs(caveIndex) do   -- dungeon-type maps first, then the lowest id
		table.sort(list, function(a, b)
			if (a.mapType == DUNGEON_MAP_TYPE) ~= (b.mapType == DUNGEON_MAP_TYPE) then return a.mapType == DUNGEON_MAP_TYPE end
			return a.id < b.id
		end)
	end
	return caveIndex
end

-- is the map `id` part of the world map `base` (a child, grandchild ... of it, or in the same world as you)?
function Ext.CaveBelongsTo(entry, base)
	local parent, guard = entry.parent, 0
	while parent and parent ~= 0 and guard < 8 do
		if parent == base then return true end
		local pi = C_Map.GetMapInfo(parent)
		parent = pi and pi.parentMapID
		guard = guard + 1
	end
	if CreateVector2D and C_Map.GetWorldPosFromMapPos and GetInstanceInfo then
		local ok, inst = pcall(C_Map.GetWorldPosFromMapPos, entry.id, CreateVector2D(0.5, 0.5))
		return ok and inst ~= nil and inst == select(8, GetInstanceInfo())
	end
	return false
end

function Ext.InsideMapRect(id, base)
	if not (C_Map.GetMapRectOnMap and C_Map.GetPlayerMapPosition) then return false end
	local ok, l, r, t, b = pcall(C_Map.GetMapRectOnMap, id, base)
	local pos = ok and C_Map.GetPlayerMapPosition(base, "player")
	if not (ok and l and pos and pos.GetXY) then return false end
	local x, y = pos:GetXY()
	return type(x) == "number" and x >= l and x <= r and y >= t and y <= b
end

-- the map of the cave / mine you are in on the world map `base`, or nil. Returns the sub-zone name it went by too.
function Ext.CaveMapForPlayer(base)
	if not (DB and DB.caveMaps and base and C_Map and C_Map.GetMapInfo) then return nil end
	if IsInInstance and IsInInstance() then return nil end
	local info = C_Map.GetMapInfo(base)
	if not info or info.mapType == DUNGEON_MAP_TYPE or info.mapType == Ext.MICRO_MAP_TYPE or info.mapType == Ext.ORPHAN_MAP_TYPE then
		return nil   -- the client already gave you the place's own map
	end
	local zone = NormalizeName(info.name)
	local seen = {}
	for _, name in ipairs({ GetSubZoneText and GetSubZoneText() or "", GetMinimapZoneText and GetMinimapZoneText() or "" }) do
		local norm = NormalizeName(name)
		if norm ~= "" and norm ~= zone and not seen[norm] then
			seen[norm] = true
			local key = base .. "|" .. norm
			local hit = Ext.caveCache[key]
			if hit == nil then
				hit = false
				for _, entry in ipairs(Ext.CaveIndex()[norm] or {}) do
					if entry.id ~= base and (not C_Map.MapHasArt or C_Map.MapHasArt(entry.id)) and Ext.CaveBelongsTo(entry, base) then
						hit = entry
						break
					end
				end
				Ext.caveCache[key] = hit
			end
			-- a dungeon-type map is a place of its own; a micro map also needs you to be inside it (indoors, or on its patch of the zone)
			if hit and not badMaps[hit.id]
				and (hit.mapType == DUNGEON_MAP_TYPE or (IsIndoors and IsIndoors()) or Ext.InsideMapRect(hit.id, base)) then
				return hit.id, name
			end
		end
	end
	return nil
end

local function DesiredMapID()
	local instanceMap = InstanceMapForPlayer()
	if instanceMap and not badMaps[instanceMap] then
		return Ext.FloorForFix() or instanceMap
	end
	local base = MapUtil and MapUtil.GetDisplayableMapForPlayer and MapUtil.GetDisplayableMapForPlayer()
	if base and DB and DB.caveMaps then
		local ok, cave = pcall(Ext.CaveMapForPlayer, base)
		if ok and cave then return cave end
	end
	return base
end

-- Keep the mirror on the map you are standing in (dungeon floors change without a zone event),
-- and keep our arrow moving. One light ticker, only while the mirror is open.
local ticker, tickCount = nil, 0

-- Some pins (the game's own, and other addons' that wait for the main map) only get their hover text working
-- after the main world map has been shown once: Blizzard_WorldMap loads on demand and addons set themselves up on its
-- first OnShow. So after login, once out of combat, the main map is shown for a moment at zero opacity and closed.
function Ext.PrimeMainMap(force, tries)
	if Ext.primed and not force then return end
	tries = tries or 0
	if InCombatLockdown and InCombatLockdown() then
		if tries < 12 then C_Timer.After(5, function() Ext.PrimeMainMap(force, tries + 1) end) end
		return
	end
	local load = (C_AddOns and C_AddOns.LoadAddOn) or LoadAddOn
	if not _G.WorldMapFrame and load then pcall(load, "Blizzard_WorldMap") end
	local main = _G.WorldMapFrame
	if not main then
		if force then Print("the main world map isn't available") end
		return
	end
	Ext.primed = true
	if main:IsShown() then return end   -- already open: nothing to do
	local alpha = main:GetAlpha()
	main:SetAlpha(0)
	pcall(ShowUIPanel, main)
	C_Timer.After(0.2, function()
		pcall(HideUIPanel, main)
		main:SetAlpha(alpha)
	end)
end

-- Keep me centred: while on, the view is moved to you every few tenths of a second, except for a while after you
-- have moved or zoomed the map yourself (followTimeout seconds after the last drag / wheel turn).
Ext.lastInput, Ext.dragging = 0, false
function Ext.HookFollowInput(container)
	if Ext.followHooked == container then return end
	Ext.followHooked = container
	pcall(container.HookScript, container, "OnMouseDown", function() Ext.dragging = true; Ext.lastInput = GetTime() end)
	pcall(container.HookScript, container, "OnMouseUp", function() Ext.dragging = false; Ext.lastInput = GetTime() end)
	pcall(container.HookScript, container, "OnMouseWheel", function() Ext.lastInput = GetTime() end)
end

-- Where the follow tick is at: why it did (or didn't) move the view last time. Shown by /mapmirror followinfo.
Ext.followWhy = "not run yet"

-- True for a number the game hides from addons (they can't be compared or used in sums).
local function IsSecret(v)
	return issecretvalue and issecretvalue(v) or false
end

function Ext.FollowTick()
	if not (DB and DB.followPlayer) then Ext.followWhy = "keep-me-centered is off"; return end
	local map = BattlefieldMapFrame
	local container = map and map.ScrollContainer
	if not (ready and map and map:IsShown() and container) then Ext.followWhy = "mirror not ready / not shown"; return end
	Ext.HookFollowInput(container)
	-- A mouse-up that happened while the mirror was hidden never arrives, which used to leave "dragging" stuck on
	-- for good. Believe the mouse, not the flag.
	if Ext.dragging and not (IsMouseButtonDown and (IsMouseButtonDown("LeftButton") or IsMouseButtonDown("RightButton"))) then
		Ext.dragging = false
	end
	if Ext.dragging then Ext.followWhy = "you are dragging the map"; return end
	local waited = GetTime() - Ext.lastInput
	local wait = math.max(0, tonumber(DB.followTimeout) or 15)
	if waited < wait then Ext.followWhy = ("waiting %.0f s after you moved the map"):format(wait - waited); return end
	local mapID = map:GetMapID()
	local x, y
	if mapID then x, y = PlayerPositionOn(mapID) end   -- (not "mapID and f()": that keeps only the first value, so y was always nil)
	-- The position may be one of the game's hidden ("secret") numbers: those can be handed to the game's own
	-- code but not compared here, so every comparison is guarded and skipped for them.
	local secret = IsSecret(x) or IsSecret(y)
	if type(x) ~= "number" or type(y) ~= "number" then
		Ext.followWhy = ("the game gives no position for you on this map (got %s, %s)"):format(type(x), type(y))
		return
	end
	if not secret then
		local zero = false
		pcall(function() zero = (x == 0 and y == 0) end)
		if zero then Ext.followWhy = "the game says you are at 0, 0 on this map"; return end
	end

	local sameMap = Ext.followMap == mapID
	if not secret and sameMap and Ext.followX and Ext.followAt and Ext.lastInput <= Ext.followAt
		and math.abs(Ext.followX - x) < 0.0005 and math.abs(Ext.followY - y) < 0.0005 then
		Ext.followWhy = "already centred on you"
		return
	end

	-- At the smallest zoom the whole map fits the mirror, so there is nothing to pan and "centred" means nothing.
	-- Step in one zoom level once per map (not every tick, so you can still zoom back out afterwards).
	local scale = container:GetCanvasScale()
	local levels = container.zoomLevels
	if not sameMap or Ext.followZoomed ~= mapID then
		if type(levels) == "table" and #levels > 1 and type(scale) == "number" and scale <= levels[1].scale + 0.0001 then
			scale = levels[2].scale
		end
		Ext.followZoomed = mapID
	end

	if not container.InstantPanAndZoom then Ext.followWhy = "the map has no InstantPanAndZoom"; return end
	local ok, err = pcall(secure, container.InstantPanAndZoom, container, scale, x, y, true)
	Ext.followMap, Ext.followX, Ext.followY, Ext.followAt = mapID, x, y, GetTime()
	if secret then Ext.followX, Ext.followY = nil, nil end
	Ext.followWhy = ok and (secret and "moved the view to you (position is a hidden value)" or ("centred on you at %.3f, %.3f"):format(x, y)) or ("moving the view failed: " .. tostring(err))
end

function Ext.SetFollow(on)
	DB.followPlayer = on and true or false
	if Ext.ApplyMargin then Ext.ApplyMargin() end   -- (the margin the centring needs follows the switch)
	Ext.lastInput = 0     -- start centring right away
	Ext.followMap, Ext.followX, Ext.followZoomed = nil, nil, nil
end

-- The margin: the mirror's pan limits are widened by mapMargin % of the map on every side, so the map can be moved
-- off its edge onto empty space. Done by wrapping the scroll container's own extent calculation.
-- Every container method that hands back the four pan limits. The game's own name is CalculateScrollExtentsAtScale,
-- but the limits are also read through other getters (and the names differ between game versions), so every
-- method with "Extent" in its name is wrapped, not just the one.
Ext.extentWraps = Ext.extentWraps or {}
local function WidenLimits(self, xMin, xMax, yMin, yMax)
	local m = Ext.margin or 0
	if m <= 0 or not (type(xMin) == "number" and type(xMax) == "number" and type(yMin) == "number" and type(yMax) == "number") then
		return xMin, xMax, yMin, yMax
	end
	local kx, ky = 1, 1
	if math.max(math.abs(xMin), math.abs(xMax), math.abs(yMin), math.abs(yMax)) > 3 and self.Child then
		kx, ky = self.Child:GetWidth() or 1, self.Child:GetHeight() or 1   -- the limits are in pixels, not fractions
	end
	return xMin - m * kx, xMax + m * kx, yMin - m * ky, yMax + m * ky
end

-- Keep the game's remembered pan limits (fields on the container) equal to the widened limits for the current zoom.
-- Written through securecallfunction like the zoom steps, so nothing here taints the game's own code. With a margin
-- of 0 this puts the game's own numbers back.
local EXTENT_FIELDS = { "scrollXExtentsMin", "scrollXExtentsMax", "scrollYExtentsMin", "scrollYExtentsMax" }
function Ext.SyncCachedExtents(c)
	if not (c and Ext.origExtents and c.GetCanvasScale) then return end
	for i = 1, 4 do
		if type(rawget(c, EXTENT_FIELDS[i])) ~= "number" then return end   -- this game version doesn't keep them: nothing to do
	end
	local ok, a, b, d, e = pcall(Ext.origExtents, c, c:GetCanvasScale())
	if not (ok and type(a) == "number" and type(b) == "number" and type(d) == "number" and type(e) == "number") then return end
	local want = { WidenLimits(c, a, b, d, e) }
	for i = 1, 4 do
		local field = EXTENT_FIELDS[i]
		if math.abs(rawget(c, field) - want[i]) > 0.000001 then
			secure(rawset, c, field, want[i])
		end
	end
end

-- The game's own flight master pins (FlightMap_FlightPointPinTemplate) get the flight master size too: their scale
-- is multiplied by lmFlightSize every time the canvas sets it. Run after each provider refresh and by the slider.
function Ext.IsFlightTemplate(template)
	if type(template) ~= "string" then return false end
	local t = template:lower()
	return (t:find("flight", 1, true) or t:find("taxi", 1, true)) and true or false
end

-- What a pin's picture is called (its atlas or file name), looking at its own textures and those of its children.
local function PinPictures(pin)
	local out = {}
	local function look(frame)
		if not frame.GetRegions then return end
		for _, region in ipairs({ frame:GetRegions() }) do
			if region.GetObjectType and region:GetObjectType() == "Texture" then
				local name = (region.GetAtlas and region:GetAtlas()) or (region.GetTexture and region:GetTexture())
				if name ~= nil then out[#out + 1] = tostring(name) end
			end
		end
	end
	look(pin)
	if pin.GetChildren then
		for _, child in ipairs({ pin:GetChildren() }) do look(child) end
	end
	return out
end
Ext.PinPictures = PinPictures

function Ext.PinLooksFlight(pin)
	for _, name in ipairs(PinPictures(pin)) do
		local n = name:lower()
		if n:find("flight", 1, true) or n:find("taxi", 1, true) then return true end
	end
	return false
end

-- Which kind of Blizzard icon a pin template is (the keys of the Blizzard icons page), judged by the template's name.
function Ext.BlizzKindOfTemplate(template)
	if type(template) ~= "string" then return nil end
	local t = template:lower()
	if t:find("^mapmirror") then return nil end
	if t:find("dungeonentrance", 1, true) then return "dungeon" end
	if t:find("delveentrance", 1, true) then return "delve" end
	if t:find("digsite", 1, true) then return "dig" end
	if t:find("pettamer", 1, true) then return "tamer" end
	if t:find("gossip", 1, true) then return "gossip" end
	if t:find("flight", 1, true) or t:find("taxi", 1, true) then return "flight" end
	if t:find("areapoi", 1, true) then return t:find("event", 1, true) and "event" or "area" end
	return nil
end

-- Flight master pins of anyone's (the game's, HandyNotes plugins', ...) get the flight master size: a pin counts as
-- one when its template's name or one of its pictures says flight / taxi. The game's own icons (Blizzard icons page)
-- also get the size and opacity of their kind. A pin's scale is multiplied by both every time the canvas sets it.
-- Our own pins (OneForAll landmarks, entrances, copies of addon icons) size themselves.
function Ext.ScaleFlightPins()
	local map = BattlefieldMapFrame
	if not (map and type(map.pinPools) == "table") then return end
	for template, pool in pairs(map.pinPools) do
		if type(template) == "string" and not template:find("^MapMirror") and pool.EnumerateActive then
			local byName = Ext.IsFlightTemplate(template)
			local kind = Ext.BlizzKindOfTemplate(template)
			local size, alpha = 1, 1
			if kind then size, alpha = MapMirrorPinStyle("bz:" .. kind) end
			for pin in pool:EnumerateActive() do
				local flight = byName or Ext.PinLooksFlight(pin)
				if (flight or kind) and not pin.mmFlightHooked and pin.ApplyCurrentScale then
					pin.mmFlightHooked = true
					hooksecurefunc(pin, "ApplyCurrentScale", function(self)
						local m = (self.mmFlight and DB and tonumber(DB.lmFlightSize) or 1) * (self.mmBzSize or 1)
						if m ~= 1 then
							self:SetScale(self:GetScale() * m)
							if self.ApplyCurrentPosition then self:ApplyCurrentPosition() end
						end
					end)
				end
				if flight or pin.mmFlight or kind or pin.mmBzSize then
					pin.mmFlight = flight or nil   -- (a pooled pin reused for something else goes back to normal)
					pin.mmBzSize = (kind and size ~= 1) and size or nil
					if pin.ApplyCurrentScale then pcall(pin.ApplyCurrentScale, pin) end
				end
				if kind and alpha ~= 1 then
					pin.mmBzAlpha = true
					pcall(pin.SetAlpha, pin, alpha)
				elseif pin.mmBzAlpha then
					pin.mmBzAlpha = nil
					pcall(pin.SetAlpha, pin, 1)
				end
			end
		end
	end
end

-- the slider: the game's pins, OneForAll's landmarks and the copies of other addons' icons all take the new size
function Ext.ApplyFlightSize()
	pcall(Ext.ScaleFlightPins)
	local provider = added.landmarks
	local map = provider and provider:GetMap()
	if map and map:IsShown() then pcall(provider.RefreshAllData, provider) end
	MarkHBDDirty()
end

function Ext.RefreshRoute()
	local provider = added.route
	local map = provider and provider:GetMap()
	if map and map:IsShown() then
		pcall(provider.RefreshAllData, provider)
	end
end

function Ext.ApplyMargin()
	local map = BattlefieldMapFrame
	local c = map and map.ScrollContainer
	if not (c and DB) then return end
	local margin = math.max(0, tonumber(DB.mapMargin) or 0) / 100
	-- To be centred anywhere on the map, even near its edge, the view must be allowed half a map past every edge:
	-- with Keep me centered on (or after the center button) that much is the least the margin can be.
	if DB.followPlayer or Ext.centerBoost then margin = math.max(margin, 0.5) end
	Ext.margin = margin
	if Ext.marginContainer ~= nil and Ext.marginContainer ~= c then
		Ext.extentWraps = {}   -- a different container: forget the old one's wraps
	end
	Ext.marginContainer = c
	-- (re)wrap whatever extent methods the container has now; ones already wrapped are skipped, and the wrapper
	-- reads Ext.margin each call, so a margin of 0 simply leaves the game's limits as they are
	Ext.extentDepth = Ext.extentDepth or 0   -- shared by every wrapper (one counter per ApplyMargin call let them disagree)
	for name, fn in pairs(c) do
		if type(name) == "string" and name:find("Extent") and type(fn) == "function" and not Ext.extentWraps[name] then
			local orig = fn
			Ext.extentWraps[name] = orig
			c[name] = function(self, ...)
				Ext.extentDepth = Ext.extentDepth + 1
				local ok, a, b, d, e = pcall(orig, self, ...)
				Ext.extentDepth = Ext.extentDepth - 1   -- always undone, even if the game's method errors (a stuck counter switched the margin off for good)
				if not ok then error(a, 0) end
				if Ext.extentDepth > 0 then return a, b, d, e end   -- one method calling another: widen only once, at the outside
				return WidenLimits(self, a, b, d, e)
			end
		end
	end
	Ext.origExtents = Ext.extentWraps.CalculateScrollExtentsAtScale
	-- The game also keeps the four limits it last worked out as fields on the container (scrollXExtentsMin ...) and
	-- clamps every drag against those, so a margin that only widens the calculation can be ignored while zoomed in.
	-- After every frame of the container, make those fields match the widened limits.
	if Ext.syncHooked ~= c then
		Ext.syncHooked = c
		pcall(c.HookScript, c, "OnUpdate", function() Ext.SyncCachedExtents(c) end)
	end
	Ext.SyncCachedExtents(c)
	-- the game may have cached limits from before the wrap; make it look again
	-- zoomLevels only exists once the container has been given a map (CreateZoomLevels); before that the game's
	-- OnCanvasScaleChanged -> GetZoomLevelIndexForScale does ipairs(nil). The extent wraps above are already in place,
	-- so the widened limits apply on their own as soon as a map is shown; only this nudge is skipped until then.
	if Ext.margin > 0 and type(c.zoomLevels) == "table" and #c.zoomLevels > 0 and c.GetCanvasScale and c.InstantPanAndZoom and c.targetScrollX and c.targetScrollY then
		pcall(secure, c.InstantPanAndZoom, c, c:GetCanvasScale(), c.targetScrollX, c.targetScrollY, true)
	end
end

-- The margin's background: one colour texture across the whole scroll container, drawn behind the map's own canvas
-- (the canvas is a child frame of the container, so it always sits on top). Where the map covers the container
-- nothing of it shows; past the map's edge it is the margin. Colour and opacity are the marginBg* settings.
function Ext.ApplyMarginBg()
	local map = BattlefieldMapFrame
	local c = map and map.ScrollContainer
	if not (c and DB) then return end
	local bg = Ext.marginBgTex
	if not bg or Ext.marginBgParent ~= c then
		bg = c:CreateTexture(nil, "BACKGROUND", nil, -8)
		bg:SetAllPoints(c)
		Ext.marginBgTex, Ext.marginBgParent = bg, c
	end
	local function unit(v, default)
		v = tonumber(v)
		if not v then return default end
		return math.max(0, math.min(1, v))
	end
	local a = unit(DB.marginBgAlpha, 0)
	if DB.marginBg == false or a <= 0 then
		bg:Hide()
		return
	end
	bg:SetColorTexture(unit(DB.marginBgR, 0.05), unit(DB.marginBgG, 0.05), unit(DB.marginBgB, 0.07), a)
	bg:Show()
end

function Ext.MarginLines()
	local out = {}
	local map = BattlefieldMapFrame
	local c = map and map.ScrollContainer
	if not c then return { "the mirror isn't set up yet" } end
	local wrapped = {}
	for name in pairs(Ext.extentWraps or {}) do wrapped[#wrapped + 1] = name end
	table.sort(wrapped)
	out[#out + 1] = ("margin %s%%; wrapped methods: %s"):format(tostring(DB.mapMargin), #wrapped > 0 and table.concat(wrapped, ", ") or "none")
	if Ext.origExtents and c.GetCanvasScale then
		local ok, a, b, d, e = pcall(Ext.origExtents, c, c:GetCanvasScale())
		out[#out + 1] = ok and ("game's pan limits at this zoom: x %.3f .. %.3f, y %.3f .. %.3f"):format(a or 0, b or 0, d or 0, e or 0) or ("reading the limits failed: " .. tostring(a))
		if type(rawget(c, "scrollXExtentsMin")) == "number" then
			out[#out + 1] = ("limits the game is using now: x %.3f .. %.3f, y %.3f .. %.3f"):format(c.scrollXExtentsMin, c.scrollXExtentsMax or 0, c.scrollYExtentsMin or 0, c.scrollYExtentsMax or 0)
		end
	end
	local names = {}
	for k, v in pairs(c) do
		if type(v) == "function" and type(k) == "string" and (k:find("xtent") or k:find("uffer") or k:find("lamp") or k:find("Pan")) then names[#names + 1] = k end
	end
	table.sort(names)
	out[#out + 1] = "pan-related methods on the container: " .. table.concat(names, ", ")
	return out
end

local function FollowPlayer()
	local map = BattlefieldMapFrame
	if not (ready and map and map:IsShown()) then return end
	local mapID = DesiredMapID()
	if mapID and mapID ~= map:GetMapID() then
		SafeSetMap(map, mapID)
	end
end

-- Pan the mirror so you are in the middle of it. At the map's smallest zoom there is nothing to pan, so it
-- steps in one zoom level first.
local function CenterOnPlayer()
	local map = BattlefieldMapFrame
	local container = map and map.ScrollContainer
	if not (ready and map and container) then return end
	local want = DesiredMapID()
	if want and want ~= map:GetMapID() then SafeSetMap(map, want) end
	local mapID = map:GetMapID()
	local x, y
	if mapID then x, y = PlayerPositionOn(mapID) end
	if not (type(x) == "number" and type(y) == "number") or (x == 0 and y == 0) then
		return Print("the game gives no position for you on this map")
	end
	if not Ext.centerBoost then Ext.centerBoost = true; Ext.ApplyMargin() end   -- room to centre near the map's edge
	local scale = container:GetCanvasScale()
	local levels = container.zoomLevels
	if type(levels) == "table" and #levels > 1 and scale <= levels[1].scale + 0.0001 then
		scale = levels[2].scale
	end
	pcall(secure, container.InstantPanAndZoom, container, scale, x, y, true)   -- true: x, y are the new view center as given, not blended with the old one
end

-- Blizzard shows the secondary map from its zone-change handler *after* switching its map, so if
-- that switch throws (an instance map it can't handle, say) the map stays hidden and nothing is
-- reported. If the map is meant to be open (its setting says so) but isn't, finish the job.
local function EnsureShown()
	local map = BattlefieldMapFrame
	if not (ready and map and GetCVar) then return end
	if GetCVar("showBattlefieldMinimap") ~= "1" or map:IsShown() then return end
	local mapID = DesiredMapID()
	if mapID then SafeSetMap(map, mapID) end
	map:Show()
end

-- The locator (DungeonLocator.lua) runs while the mirror is open and you are in a dungeon it has anchors for.
local function UpdateLocator()
	local L = _G.MapMirrorLocator
	if not L then return end
	local map = BattlefieldMapFrame
	if DB and DB.dungeonPos and ready and map and map:IsShown() and L.InstanceID() and L.HasAnchors(L.InstanceID()) then
		-- the start guess is the middle of a map of this dungeon: the mirror's own if it is one, else one the client knows
		local id, mapID = L.InstanceID(), map:GetMapID()
		local ok, inst = pcall(C_Map.GetWorldPosFromMapPos, mapID, CreateVector2D(0.5, 0.5))
		if not (ok and inst == id) then
			local list = Ext.WorldMapsOf(id)
			mapID = list[1] or mapID
		end
		L.Start(mapID)
	elseif L.IsRunning() then
		L.Stop()
	end
end

local function Tick()
	tickCount = tickCount + 1
	if tickCount % 5 == 0 then
		FollowPlayer()
		UpdateLocator()
	end
	if tickCount % 3 == 0 then Ext.FollowTick() end
	UpdatePositionTrust()
	local provider = added.playerMarker
	if provider and provider:GetMap() then
		provider:UpdatePlayer()
	end
end

local function StartTicker()
	if ticker or not (C_Timer and C_Timer.NewTicker) then return end
	tickCount = 0
	ticker = C_Timer.NewTicker(0.1, Tick)
end

local function StopTicker()
	if _G.MapMirrorLocator then _G.MapMirrorLocator.Stop() end   -- gives the super-tracked pin back
	if ticker then
		ticker:Cancel()
		ticker = nil
	end
end

-- Built-in dimming of unexplored areas. The client only says which areas you HAVE explored (as
-- overlay pictures that Blizzard's own layer draws), never the outline of the ones you haven't, so
-- this can't be exact: it tints the whole map and the explored overlays show through at full
-- brightness above it. Maps with no explored overlay at all (cities, dungeons, a zone you have
-- never entered) are left alone, because there we can't tell "unexplored" from "has no overlays".
local FOG_PIN = "MapMirrorFogPinTemplate"

local function HasExploredOverlays(mapID)
	if not (C_MapExplorationInfo and C_MapExplorationInfo.GetExploredMapTextures) then return false end
	local ok, textures = pcall(C_MapExplorationInfo.GetExploredMapTextures, mapID)
	return ok and type(textures) == "table" and #textures > 0
end

MapMirrorFogProviderMixin = CreateFromMixins(MapCanvasDataProviderMixin)

function MapMirrorFogProviderMixin:OnShow()
	self:RegisterEvent("MAP_EXPLORATION_UPDATED")   -- the first overlay of a zone arriving turns the tint on
end

function MapMirrorFogProviderMixin:OnHide()
	self:UnregisterEvent("MAP_EXPLORATION_UPDATED")
end

function MapMirrorFogProviderMixin:OnEvent(event)
	if event == "MAP_EXPLORATION_UPDATED" then
		self:RefreshAllData()
	end
end

function MapMirrorFogProviderMixin:RemoveAllData()
	local map = self:GetMap()
	if map then
		map:RemoveAllPinsByTemplate(FOG_PIN)
	end
end

function MapMirrorFogProviderMixin:RefreshAllData()
	self:RemoveAllData()
	local map = self:GetMap()
	local mapID = map and map:GetMapID()
	if mapID and HasExploredOverlays(mapID) then
		map:AcquirePin(FOG_PIN, DB and DB.dimStrength or 0.45)
	end
end

-- HandyNotes' provider only uses self:GetMap(), so a copy of its functions on a fresh
-- provider works on any map. (Only functions are copied, never its state.)
local function CloneProvider(source)
	local provider = CreateFromMixins(MapCanvasDataProviderMixin)
	for key, value in pairs(source) do
		if type(value) == "function" then
			provider[key] = value
		end
	end
	return provider
end

local hnHooked, ttHooked

-- Plugins switched off for the mirror (the icon-type list): the clone skips them when it refreshes a plugin, and
-- afterwards removes any pin that carries a switched-off plugin's name, whichever way HandyNotes refreshed.
function Ext.PrunePlugins(self)
	local map = self:GetMap()
	if not (map and map.EnumerateAllPins) then return end
	local hidden = DB and DB.hiddenPlugins or {}
	local styled = false
	for key in pairs(DB and DB.pinStyle or {}) do
		if key:find("^hn:") then styled = true; break end
	end
	if not (next(hidden) or styled) and not Ext.hnStyled then return end
	local doomed = {}
	for pin in map:EnumerateAllPins() do
		local name = pin.pluginName or pin.plugin
		if type(name) == "string" then
			if hidden[name] then
				doomed[#doomed + 1] = pin
			else
				-- this plugin's own size and opacity
				Ext.hnStyled = true
				MapMirrorStyleForeignPin(pin, "hn:" .. name)
			end
		end
	end
	for _, pin in ipairs(doomed) do pcall(map.RemovePin, map, pin) end
end

Ext.FilterHandyNotes = function(provider)
	local refreshPlugin, refreshAll = provider.RefreshPlugin, provider.RefreshAllData
	if type(refreshPlugin) == "function" then
		provider.RefreshPlugin = function(self, name, ...)
			if DB and DB.hiddenPlugins and DB.hiddenPlugins[name] then return end
			local result = refreshPlugin(self, name, ...)
			pcall(Ext.PrunePlugins, self)
			return result
		end
	end
	if type(refreshAll) == "function" then
		provider.RefreshAllData = function(self, ...)
			local result = refreshAll(self, ...)
			pcall(Ext.PrunePlugins, self)
			return result
		end
	end
	return provider
end

-- the HandyNotes plugin names, sorted
function Ext.HandyNotesPluginNames()
	local names = {}
	local hn = _G.HandyNotes
	local plugins = type(hn) == "table" and hn.plugins
	if type(plugins) == "table" then
		for name in pairs(plugins) do
			if type(name) == "string" then names[#names + 1] = name end
		end
	end
	table.sort(names)
	return names
end

-- HandyNotes only tells its own world-map provider when notes change; tell ours too.
local function HookHandyNotes()
	if hnHooked then return end
	hnHooked = true
	hooksecurefunc(HandyNotes, "UpdateWorldMapPlugin", function(_, pluginName)
		local provider = added.handyNotes
		if provider and provider:GetMap() and HandyNotes:IsEnabled() then
			pcall(provider.RefreshPlugin, provider, pluginName)
		end
	end)
	hooksecurefunc(HandyNotes, "UpdateWorldMap", function()
		local provider = added.handyNotes
		if provider and provider:GetMap() and HandyNotes:IsEnabled() then
			pcall(provider.RefreshAllData, provider)
		end
	end)
end

-- Redraw our TomTom pins whenever TomTom's waypoint list changes.
local function HookTomTom()
	if ttHooked then return end
	ttHooked = true
	local function refresh()
		local provider = added.tomTom
		if provider and provider:GetMap() then
			pcall(provider.RefreshAllData, provider)
		end
	end
	for _, name in ipairs({ "AddWaypoint", "RemoveWaypoint", "ClearWaypoint", "ClearAllWaypoints", "ReloadWaypoints" }) do
		if type(TomTom[name]) == "function" then
			hooksecurefunc(TomTom, name, refresh)
		end
	end
end

-- The dotted route line from Naowh Forever's Journeys. It is drawn only on the real world map, so the
-- mirror reads the route's points (world coordinates) from Journeys and draws its own dots.
local ROUTE_PIN = "MapMirrorRoutePinTemplate"

local function RouteSource()
	local naowh = _G.NaowhForever
	local jy = type(naowh) == "table" and naowh.Journeys
	if type(jy) == "table" and type(jy.Guide) == "table"
		and type(jy.Guide.Points) == "function" and type(jy.Guide.Current) == "function" then
		return jy
	end
end

-- The route ahead of you, starting at where you stand; nil when there is no journey.
local function CollectRoute()
	local jy = RouteSource()
	if not jy then return nil end
	if type(jy.On) == "function" and not jy.On() then return nil end
	if not jy.Guide.Current() then return nil end
	local ahead = jy.Guide.Points()
	if not ahead then return nil end

	local points = {}
	local here = type(jy.World) == "table" and type(jy.World.Player) == "function" and jy.World.Player()
	if here then
		points[1] = { c = here.c, x = here.x, y = here.y, walk = true }
	end
	for _, p in ipairs(ahead) do
		points[#points + 1] = p
	end
	return points, jy.RouteTint
end

MapMirrorRouteProviderMixin = CreateFromMixins(MapCanvasDataProviderMixin)

function MapMirrorRouteProviderMixin:RemoveAllData()
	local map = self:GetMap()
	if map then
		map:RemoveAllPinsByTemplate(ROUTE_PIN)
	end
end

function MapMirrorRouteProviderMixin:RefreshAllData()
	local map = self:GetMap()
	if not map then return end
	map:RemoveAllPinsByTemplate(ROUTE_PIN)
	local ok, points, tints = pcall(CollectRoute)
	if ok and points and #points > 1 then
		map:AcquirePin(ROUTE_PIN, points, tints, {
			size = DB and DB.routeSize or 1,
			spacing = DB and DB.routeSpacing or 1,
			walkColor = DB and DB.routeWalkColor or nil,
			legColor = DB and DB.routeLegColor or nil,
			alpha = select(2, MapMirrorPinStyle("naowh:route")),
		})
	end
end

-- Journeys calls us whenever the route or your position along it changes; redraw once per frame.
local routeDirty = false
local function MarkRouteDirty()
	if routeDirty then return end
	routeDirty = true
	C_Timer.After(0, function()
		routeDirty = false
		local provider = added.route
		local map = provider and provider:GetMap()
		if map and map:IsShown() then
			pcall(provider.RefreshAllData, provider)
		end
	end)
end

local routeHooked = false
local function HookRoute()
	if routeHooked then return end
	local jy = RouteSource()
	if jy and type(jy.Guide.OnChange) == "function" then
		routeHooked = true
		jy.Guide.OnChange(MarkRouteDirty)
	end
end

-- Naowh Forever's Glimmer puts a ring and a herb / ore icon on the minimap for every spot where a herb or vein
-- grows. They exist only on the minimap, so the mirror reads Glimmer's own spot list for the zone it is showing
-- and draws the same icons. Which kinds, the ring colours and the skill-up tiers are all Glimmer's settings,
-- so changing them there changes the mirror too.
local GATHER_PIN = "MapMirrorGatherPinTemplate"
local GATHER_BASE_SIZE = 14   -- what Glimmer uses on the minimap by default
local GATHER_KIND_COLOR = {   -- Glimmer's default ring colours, used when skill colours are off
	herb = { r = 0.49, g = 0.83, b = 0.54 },
	ore  = { r = 0.88, g = 0.64, b = 0.35 },
}

-- Only Glimmer's data is used (where nodes grow, what each needs, the skill-up tiers); none of its
-- settings, so what shows here is decided by MapMirror's own switches.
Ext.GATHER_BUTTON_SPELL_IDS = { herb = 2383, ore = 2580 }   -- Find Herbs, Find Minerals
Ext.GATHER_BUTTON_FALLBACK_ICONS = { herb = "Interface\\Icons\\INV_Misc_Flower_02", ore = "Interface\\Icons\\INV_Pick_02" }

local function GatherSource()
	local naowh = _G.NaowhForever
	local g = type(naowh) == "table" and naowh.Glimmer
	if type(g) ~= "table" or type(g.Spots) ~= "table" or type(g.NODES) ~= "table" or type(g.C) ~= "table" then
		return nil
	end
	if type(g.Spots.Load) == "function" and type(g.Spots.Tier) == "function" and type(g.C.SPOT_SCALE) == "number" then
		return g, naowh
	end
end

-- GatherMate2 as the source of the herb and ore spots. Only its saved data is read (GatherMate2HerbDB /
-- GatherMate2MineDB: zone map ID -> { packed place -> node ID }), so what shows is decided by MapMirror's own switches.
Ext.GM_TYPES = {
	herb = { global = "GatherMate2HerbDB", nodeType = "Herb Bushes" },
	ore  = { global = "GatherMate2MineDB", nodeType = "Mining" },
}
Ext.GM_DISC = "Interface\\CHARACTERFRAME\\TempPortraitAlphaMask"
Ext.GM_SHIM = {}   -- stands in for Glimmer's table on a pin (the pin only looks for optional fields on it)

function Ext.GatherMateSource()
	local gm = _G.GatherMate2
	if type(gm) ~= "table" then return nil end
	if type(_G.GatherMate2HerbDB) ~= "table" and type(_G.GatherMate2MineDB) ~= "table" then return nil end
	return gm
end

-- Which source draws the herb / ore icons: "naowh", "gathermate", or nil when neither is loaded.
function Ext.GatherBackend()
	local want = DB and DB.gatherSource or "auto"
	local naowh = GatherSource() ~= nil
	local gm = Ext.GatherMateSource() ~= nil
	if want == "gathermate" then return gm and "gathermate" or (naowh and "naowh" or nil) end
	if want == "naowh" then return naowh and "naowh" or (gm and "gathermate" or nil) end
	return naowh and "naowh" or (gm and "gathermate" or nil)
end

-- a packed GatherMate2 place -> x, y as fractions of the map (its own decoder if it has one)
function Ext.GMDecode(gm, coord)
	if type(coord) ~= "number" then return nil end
	if type(gm.DecodeLoc) == "function" then
		local ok, x, y = pcall(gm.DecodeLoc, gm, coord)
		if ok and type(x) == "number" and type(y) == "number" and x >= 0 and x <= 1 and y >= 0 and y <= 1 then return x, y end
	end
	local x = math.floor(coord / 1000000) / 10000
	local y = math.floor((coord % 1000000) / 100) / 10000
	if x >= 0 and x <= 1 and y >= 0 and y <= 1 then return x, y end
	return nil
end

local function SpellIcon(spellID)
	if C_Spell and C_Spell.GetSpellTexture then return C_Spell.GetSpellTexture(spellID) end
	return GetSpellTexture and GetSpellTexture(spellID)
end

local function GatherKindOn(kind)
	if not DB then return false end
	if kind == "herb" then return DB.gatherHerbs and true or false end
	if kind == "ore" then return DB.gatherOre and true or false end
	return false
end

-- What one kind of GatherMate2 node looks like: its own name and picture where it has them, else the Find Herbs /
-- Find Minerals icon.
Ext.gmLooks = {}
function Ext.GMLook(gm, kind, nodeID)
	local key = kind .. ":" .. tostring(nodeID)
	local look = Ext.gmLooks[key]
	if look then return look end
	local info = Ext.GM_TYPES[kind]
	local name
	if type(gm.GetNameForNode) == "function" then
		local ok, n = pcall(gm.GetNameForNode, gm, info.nodeType, nodeID)
		if ok and type(n) == "string" and n ~= "" then name = n end
	end
	local icon
	local textures = type(gm.nodeTextures) == "table" and gm.nodeTextures[info.nodeType]
	if type(textures) == "table" then
		local t = textures[nodeID]
		if type(t) == "string" or type(t) == "number" then icon = t end
	end
	if not icon then icon = SpellIcon(Ext.GATHER_BUTTON_SPELL_IDS[kind]) or Ext.GATHER_BUTTON_FALLBACK_ICONS[kind] end
	local c = GATHER_KIND_COLOR[kind]
	look = { kind = kind, icon = icon, r = c.r, g = c.g, b = c.b, ringTexture = Ext.GM_DISC,
		title = name or (kind == "herb" and "Herb" or "Ore") }
	Ext.gmLooks[key] = look
	return look
end

-- The pictures GatherMate2 uses for herbs and ore, lower-cased: its own icons that also reach the mirror through
-- "Addon icons" are left out when GatherMate is the gather source, so a node isn't drawn twice. Nil if unknown.
function Ext.GMHerbOreTextures()
	local gm = Ext.GatherMateSource()
	local all = gm and type(gm.nodeTextures) == "table" and gm.nodeTextures
	if not all then return nil end
	local set, any = {}, false
	for _, info in pairs(Ext.GM_TYPES) do
		local textures = all[info.nodeType]
		if type(textures) == "table" then
			for _, t in pairs(textures) do
				if type(t) == "string" or type(t) == "number" then set[tostring(t):lower()] = true; any = true end
			end
		end
	end
	return any and set or nil
end

-- Glimmer's spots for a map as its flat list { id, x, y, ... } (x and y in thousandths), or nil.
local function GatherSpots(g, naowh, mapID)
	local all = naowh.GlimmerSpots
	if type(all) ~= "table" then return nil end
	local places = type(naowh.Shared) == "table" and naowh.Shared.Places
	local same = type(places) == "table" and type(places.SameMap) == "function" and places.SameMap or nil
	return all[same and same(mapID) or mapID]
end

-- What one kind of node looks like; built once per object ID for a refresh.
local function GatherLook(g, id, cache, icons)
	local look = cache[id]
	if look ~= nil then return look or nil end
	local node = g.NODES[id]
	if not (node and GatherKindOn(node[1])) then
		cache[id] = false
		return nil
	end
	local kind = node[1]
	local tier = g.Spots.Tier(id)
	local St = g.Style or {}
	local c = (DB.gatherSkillColors and tier and St.TIER_RGB and St.TIER_RGB[tier]) or GATHER_KIND_COLOR[kind]
	local icon = icons[kind]
	if icon == nil then
		icon = SpellIcon(g.C.ICON_SPELL and g.C.ICON_SPELL[kind]) or false
		icons[kind] = icon
	end
	look = { node = node, tier = tier, kind = kind, icon = icon or nil, r = c.r, g = c.g, b = c.b }
	cache[id] = look
	return look
end

MapMirrorGatherProviderMixin = CreateFromMixins(MapCanvasDataProviderMixin)

function MapMirrorGatherProviderMixin:OnShow()
	self:RegisterEvent("SKILL_LINES_CHANGED")     -- a new skill point changes the skill-up colours
	self:RegisterEvent("PLAYER_REGEN_ENABLED")    -- Glimmer's spots can't be unpacked in combat; draw them afterwards
end

function MapMirrorGatherProviderMixin:OnHide()
	self:UnregisterEvent("SKILL_LINES_CHANGED")
	self:UnregisterEvent("PLAYER_REGEN_ENABLED")
end

function MapMirrorGatherProviderMixin:OnEvent(event)
	if event == "PLAYER_REGEN_ENABLED" and not self.pending then return end
	self:RefreshAllData()
end

function MapMirrorGatherProviderMixin:RemoveAllData()
	local map = self:GetMap()
	if map then
		map:RemoveAllPinsByTemplate(GATHER_PIN)
	end
end

-- The GatherMate2 source: every saved herb / vein spot of the zone the mirror is showing.
function MapMirrorGatherProviderMixin:DrawGatherMate(map)
	local gm = Ext.GatherMateSource()
	local mapID = map:GetMapID()
	if not (gm and mapID) then return end
	local size = GATHER_BASE_SIZE * (DB.gatherSize or 1)
	for kind, info in pairs(Ext.GM_TYPES) do
		if GatherKindOn(kind) then
			local db = _G[info.global]
			local zone = type(db) == "table" and db[mapID]
			if type(zone) == "table" then
				for coord, nodeID in pairs(zone) do
					local x, y = Ext.GMDecode(gm, coord)
					if x then
						map:AcquirePin(GATHER_PIN, Ext.GM_SHIM, nodeID, Ext.GMLook(gm, kind, nodeID), x, y, size)
					end
				end
			end
		end
	end
end

function MapMirrorGatherProviderMixin:Draw(map)
	if not (DB and (DB.gatherHerbs or DB.gatherOre)) then return end
	if Ext.GatherBackend() == "gathermate" then return self:DrawGatherMate(map) end
	local g, naowh = GatherSource()
	if not g then return end
	local mapID = map:GetMapID()
	if not mapID then return end
	if not g.Spots.Load() then
		self.pending = true   -- still packed (we are in combat): PLAYER_REGEN_ENABLED draws them
		return
	end
	local spots = GatherSpots(g, naowh, mapID)
	if not spots then return end

	local scale = g.C.SPOT_SCALE
	local size = GATHER_BASE_SIZE * (DB.gatherSize or 1)
	local cache, icons = {}, {}
	for i = 1, #spots, 3 do
		local id = spots[i]
		local look = GatherLook(g, id, cache, icons)
		if look then
			map:AcquirePin(GATHER_PIN, g, id, look, spots[i + 1] / scale, spots[i + 2] / scale, size)
		end
	end
end

function MapMirrorGatherProviderMixin:RefreshAllData()
	local map = self:GetMap()
	if not map then return end
	map:RemoveAllPinsByTemplate(GATHER_PIN)
	-- A brand-new pin frame made in combat can trip the secure pin code, so wait until combat ends.
	if InCombatLockdown() then
		self.pending = true
		return
	end
	self.pending = nil
	local ok, err = pcall(self.Draw, self, map)
	if not ok then
		Note("gather icons FAILED: " .. tostring(err))
	end
end

-- A MapMirror gather setting changed: redraw once per frame.
local gatherDirty = false
local function MarkGatherDirty()
	if gatherDirty then return end
	gatherDirty = true
	C_Timer.After(0, function()
		gatherDirty = false
		local provider = added.gather
		local map = provider and provider:GetMap()
		if map and map:IsShown() then
			pcall(provider.RefreshAllData, provider)
		end
	end)
end

-- Settings controls register a refresher so a reset (or a button on the map) updates what the page shows.
local controlRefreshers = {}
local controlsRefreshing = false
local function RefreshControls()
	controlsRefreshing = true
	for _, refresh in ipairs(controlRefreshers) do pcall(refresh) end
	controlsRefreshing = false
end

-- Two small buttons on the mirror: one switches the herb icons, one the ore icons. They are children of the
-- map, so they follow its position and scale; where they sit and how big they are is set in the options page.
local GATHER_CORNERS = { "TOPLEFT", "TOPRIGHT", "BOTTOMLEFT", "BOTTOMRIGHT" }
local GATHER_CORNER_NAME = { TOPLEFT = "Top left", TOPRIGHT = "Top right", BOTTOMLEFT = "Bottom left", BOTTOMRIGHT = "Bottom right" }
local GATHER_BUTTON_GAP = 2
local GATHER_BUTTON_FALLBACK = { herb = "Interface\\Icons\\INV_Misc_Flower_02", ore = "Interface\\Icons\\INV_Pick_02" }
local GATHER_BUTTON_SPELL = { herb = 2383, ore = 2580 }   -- Find Herbs, Find Minerals
local GATHER_BUTTON_NAME = { herb = "Herbs", ore = "Ore" }
local gatherBar

local function GatherButtonLook(b)
	if b.kind == "follow" then
		local on = DB.followPlayer
		b.edge:SetColorTexture(on and 0.2 or 0.1, on and 0.9 or 0.1, on and 0.3 or 0.1, on and 0.95 or 0.8)
		b.icon:SetDesaturated(not on)
		b.icon:SetAlpha(on and 1 or 0.55)
		return
	end
	if b.kind == "center" then return end
	local on = GatherKindOn(b.kind)
	local c = GATHER_KIND_COLOR[b.kind]
	b.icon:SetDesaturated(not on)
	b.icon:SetAlpha(on and 1 or 0.5)
	if on then b.edge:SetColorTexture(c.r, c.g, c.b, 0.95) else b.edge:SetColorTexture(0.1, 0.1, 0.1, 0.8) end
end

local function MakeGatherButton(parent, kind)
	local b = CreateFrame("Button", nil, parent)
	b.kind = kind
	b.edge = b:CreateTexture(nil, "BACKGROUND")
	b.edge:SetAllPoints()
	b.icon = b:CreateTexture(nil, "ARTWORK")
	b.icon:SetPoint("TOPLEFT", 1, -1)
	b.icon:SetPoint("BOTTOMRIGHT", -1, 1)
	b.icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)
	b:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
	b:RegisterForClicks("LeftButtonUp")
	b:SetScript("OnClick", function(self)
		local key = self.kind == "herb" and "gatherHerbs" or "gatherOre"
		DB[key] = not DB[key]
		GatherButtonLook(self)
		MarkGatherDirty()
		RefreshControls()
		if GameTooltip:GetOwner() == self then self:GetScript("OnEnter")(self) end
	end)
	b:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
		GameTooltip:SetText(GATHER_BUTTON_NAME[self.kind] .. " on the mirror: " .. (GatherKindOn(self.kind) and "shown" or "hidden"), 1, 1, 1)
		GameTooltip:AddLine("Click to switch", 0.7, 0.7, 0.7)
		GameTooltip:Show()
	end)
	b:SetScript("OnLeave", GameTooltip_Hide)
	return b
end

local function MakeCenterButton(parent)
	local b = CreateFrame("Button", nil, parent)
	b.kind = "center"
	b.edge = b:CreateTexture(nil, "BACKGROUND")
	b.edge:SetAllPoints()
	b.edge:SetColorTexture(1, 0.82, 0, 0.95)
	b.icon = b:CreateTexture(nil, "ARTWORK")
	b.icon:SetPoint("TOPLEFT", 1, -1)
	b.icon:SetPoint("BOTTOMRIGHT", -1, 1)
	b.icon:SetTexture("Interface\\Minimap\\ROTATING-MINIMAPARROW")
	b:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
	b:RegisterForClicks("LeftButtonUp")
	b:SetScript("OnClick", CenterOnPlayer)
	b:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
		GameTooltip:SetText("Center on me", 1, 1, 1)
		GameTooltip:Show()
	end)
	b:SetScript("OnLeave", GameTooltip_Hide)
	return b
end

local function MakeFollowButton(parent)
	local b = CreateFrame("Button", nil, parent)
	b.kind = "follow"
	b.edge = b:CreateTexture(nil, "BACKGROUND")
	b.edge:SetAllPoints()
	b.icon = b:CreateTexture(nil, "ARTWORK")
	b.icon:SetPoint("TOPLEFT", 1, -1)
	b.icon:SetPoint("BOTTOMRIGHT", -1, 1)
	b.icon:SetTexture("Interface\\Minimap\\ROTATING-MINIMAPARROW")
	b.icon:SetVertexColor(0.5, 1, 0.5)
	b:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
	b:RegisterForClicks("LeftButtonUp")
	b:SetScript("OnClick", function(self)
		Ext.SetFollow(not DB.followPlayer)
		GatherButtonLook(self)
		RefreshControls()
		if GameTooltip:GetOwner() == self then self:GetScript("OnEnter")(self) end
	end)
	b:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
		GameTooltip:SetText("Keep me centered: " .. (DB.followPlayer and "on" or "off"), 1, 1, 1)
		GameTooltip:AddLine(("Pauses for %s seconds after you move the map yourself"):format(tostring(DB.followTimeout or 15)), 0.7, 0.7, 0.7)
		GameTooltip:AddLine("Click to switch", 0.7, 0.7, 0.7)
		GameTooltip:Show()
	end)
	b:SetScript("OnLeave", GameTooltip_Hide)
	return b
end

-- The settings button: a gear on the mirror, in a corner of its own (top left unless moved), that opens these options.
local settingsButton
local function ApplySettingsButton()
	local map = BattlefieldMapFrame
	if not (map and DB) then return end
	if not settingsButton then
		local b = CreateFrame("Button", "MapMirrorSettingsButton", map)
		b.edge = b:CreateTexture(nil, "BACKGROUND")
		b.edge:SetAllPoints()
		b.edge:SetColorTexture(1, 0.82, 0, 0.95)
		b.icon = b:CreateTexture(nil, "ARTWORK")
		b.icon:SetPoint("TOPLEFT", 1, -1)
		b.icon:SetPoint("BOTTOMRIGHT", -1, 1)
		b.icon:SetTexture("Interface\\Icons\\INV_Misc_Gear_01")
		b.icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)
		b:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
		b:RegisterForClicks("LeftButtonUp")
		b:SetScript("OnClick", function() pcall(MapMirror_OpenConfig) end)
		b:SetScript("OnEnter", function(self)
			GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
			GameTooltip:SetText("MapMirror settings", 1, 1, 1)
			GameTooltip:Show()
		end)
		b:SetScript("OnLeave", GameTooltip_Hide)
		settingsButton = b
	end
	if DB.settingsButton == false then settingsButton:Hide() return end
	local size = Clamp(DB.settingsButtonSize or 22, 14, 48)
	local corner = GATHER_CORNER_NAME[DB.settingsButtonCorner] and DB.settingsButtonCorner or "TOPLEFT"
	local x = (DB.settingsButtonX or 6) * (corner:find("RIGHT") and -1 or 1)
	local y = (DB.settingsButtonY or 6) * (corner:find("TOP") and -1 or 1)
	settingsButton:SetSize(size, size)
	settingsButton:SetFrameStrata(map:GetFrameStrata())
	settingsButton:SetFrameLevel(math.min(map:GetFrameLevel() + 3000, 9000))   -- above the map's pins
	settingsButton:ClearAllPoints()
	settingsButton:SetPoint(corner, map, corner, x, y)
	settingsButton:Show()
end

-- One bar, one anchor: every button hangs off the same corner / offset, in a row (herb, ore, center on me, keep me centred).
local function ApplyGatherButtons()
	local map = BattlefieldMapFrame
	if not (map and DB) then return end
	ApplySettingsButton()
	local g = GatherSource()
	local gatherOn = DB.gather and Ext.GatherBackend() ~= nil
	if not gatherBar then
		gatherBar = CreateFrame("Frame", "MapMirrorGatherBar", map)
		gatherBar.buttons = { MakeGatherButton(gatherBar, "herb"), MakeGatherButton(gatherBar, "ore"), MakeCenterButton(gatherBar), MakeFollowButton(gatherBar) }
	end
	local list = {}
	for _, b in ipairs(gatherBar.buttons) do
		local show
		if b.kind == "center" then show = DB.centerButton
		elseif b.kind == "follow" then show = DB.btnFollow ~= false
		elseif b.kind == "herb" then show = gatherOn and DB.btnHerb ~= false
		else show = gatherOn and DB.btnOre ~= false end
		if show then list[#list + 1] = b else b:Hide() end
	end
	if #list == 0 then gatherBar:Hide() return end

	local size = Clamp(DB.gatherButtonSize or 22, 14, 48)
	local corner = GATHER_CORNER_NAME[DB.gatherButtonCorner] and DB.gatherButtonCorner or "BOTTOMLEFT"
	local x = (DB.gatherButtonX or 6) * (corner:find("RIGHT") and -1 or 1)
	local y = (DB.gatherButtonY or 6) * (corner:find("TOP") and -1 or 1)
	gatherBar:SetSize(size * #list + GATHER_BUTTON_GAP * (#list - 1), size)
	gatherBar:SetFrameStrata(map:GetFrameStrata())
	gatherBar:SetFrameLevel(math.min(map:GetFrameLevel() + 3000, 9000))   -- above the map's pins
	gatherBar:ClearAllPoints()
	gatherBar:SetPoint(corner, map, corner, x, y)
	for i, b in ipairs(list) do
		if b.kind == "herb" or b.kind == "ore" then
			local spell = (g and g.C and g.C.ICON_SPELL and g.C.ICON_SPELL[b.kind]) or GATHER_BUTTON_SPELL[b.kind]
			b.icon:SetTexture(SpellIcon(spell) or GATHER_BUTTON_FALLBACK[b.kind])
		end
		b:SetSize(size, size)
		b:ClearAllPoints()
		b:SetPoint("LEFT", gatherBar, "LEFT", (i - 1) * (size + GATHER_BUTTON_GAP), 0)
		GatherButtonLook(b)
		b:Show()
	end
	gatherBar:Show()
end

local EXTERNAL = {
	dim = {
		label = "Dim unexplored areas (built-in)",
		available = function()
			return C_MapExplorationInfo ~= nil and type(MapMirrorFogProviderMixin) == "table"
		end,
		create = function()
			return CreateFromMixins(MapMirrorFogProviderMixin)
		end,
	},
	playerMarker = {
		label = "Position marker (instances)",
		available = function()
			return C_Map ~= nil and type(MapMirrorPlayerProviderMixin) == "table"
		end,
		create = function()
			return CreateFromMixins(MapMirrorPlayerProviderMixin)
		end,
	},
	addonIcons = {
		label = "Addon icons (Questie, GatherMate...)",
		available = function()
			return #HBDSources() > 0
		end,
		create = function()
			HookHBD()
			return CreateFromMixins(MapMirrorHBDProviderMixin)
		end,
	},
	handyNotes = {
		label = "HandyNotes",
		available = function()
			return type(_G.HandyNotes) == "table" and type(HandyNotes.WorldMapDataProvider) == "table"
		end,
		create = function()
			HookHandyNotes()
			return Ext.FilterHandyNotes(CloneProvider(HandyNotes.WorldMapDataProvider))
		end,
	},
	tomTom = {
		label = "TomTom",
		available = function()
			return type(_G.TomTom) == "table" and type(TomTom.AddWaypoint) == "function"
		end,
		create = function()
			HookTomTom()
			return CreateFromMixins(MapMirrorTomTomProviderMixin)
		end,
	},
	route = {
		label = "Route line (Naowh Forever)",
		available = function()
			return RouteSource() ~= nil
		end,
		create = function()
			HookRoute()
			return CreateFromMixins(MapMirrorRouteProviderMixin)
		end,
	},
	gather = {
		label = "Gather icons (Naowh Forever / GatherMate2)",
		available = function()
			return Ext.GatherBackend() ~= nil
		end,
		create = function()
			return CreateFromMixins(MapMirrorGatherProviderMixin)
		end,
	},
	landmarks = {
		label = "OneForAll landmarks",
		available = function()
			return type(_G.MapMirrorLandmarkData) == "table" and type(MapMirrorLandmarkProviderMixin) == "table"
		end,
		create = function()
			return CreateFromMixins(MapMirrorLandmarkProviderMixin)
		end,
	},
	entrances = {
		label = "Dungeon and raid entrances",
		available = function()
			return type(MapMirrorEntranceProviderMixin) == "table" and type(MapMirrorEntrancePinMixin) == "table"
		end,
		create = function()
			return CreateFromMixins(MapMirrorEntranceProviderMixin)
		end,
	},
	-- OpenMap (OpenMapLink.lua)
	openMapPeople = {
		label = "OpenMap friends and guild",
		available = function()
			return type(_G.MapMirrorOpenMap) == "table" and _G.MapMirrorOpenMap.HasPeople()
		end,
		create = function()
			return CreateFromMixins(MapMirrorOpenMapPeopleProviderMixin)
		end,
	},
	openMapFog = {
		label = "OpenMap unexplored areas",
		available = function()
			return type(_G.MapMirrorOpenMap) == "table" and _G.MapMirrorOpenMap.HasReveal()
		end,
		create = function()
			return CreateFromMixins(MapMirrorOpenMapFogProviderMixin)
		end,
	},
	openMapDungeons = {
		label = "Dungeon maps (OpenMap / Dungeon Journal)",
		available = function()
			return type(_G.MapMirrorOpenMap) == "table" and _G.MapMirrorOpenMap.HasDungeons()
		end,
		create = function()
			return CreateFromMixins(MapMirrorOpenMapDungeonProviderMixin)
		end,
	},
}

local function SyncExternal(map, key, wanted)
	local ext = EXTERNAL[key]
	local existing = added[key]

	if wanted and not existing then
		if not ext.available() then
			Note("skipped (not loaded): " .. ext.label)
			return
		end
		local ok, err = pcall(function()
			local provider = secure(ext.create)
			secure(map.AddDataProvider, map, provider)
			added[key] = provider
		end)
		Note(ok and ("added: " .. ext.label) or ("FAILED: " .. ext.label .. " -> " .. tostring(err)))

	elseif not wanted and existing then
		pcall(secure, map.RemoveDataProvider, map, existing)
		added[key] = nil
		Note("removed: " .. ext.label)
	end
end

----------------------------------------------------------------------
-- points of interest (Blizzard's own POI layers)
----------------------------------------------------------------------

-- Blizzard's secondary map already carries most of these; we find those instances so
-- they can be switched off and on, and add any that it is missing (e.g. Delve entrances).
local POI_MIXINS = {
	"AreaPOIDataProviderMixin",          -- town and zone POIs (inn, mailbox, services, ...)
	"AreaPOIEventDataProviderMixin",     -- event POIs
	"GossipDataProviderMixin",
	"FlightPointDataProviderMixin",
	"PetTamerDataProviderMixin",
	"DungeonEntranceDataProviderMixin",
	"DelveEntranceDataProviderMixin",
	"DigSiteDataProviderMixin",
}

-- The real world map carries more providers than Blizzard's secondary map. Anything it has
-- that the mirror lacks (and that makes sense on a small map) is added and joins the POI
-- toggle. Providers are recognised by comparing function objects with each global mixin.
local PARITY_SKIP = {
	AreaLabelDataProviderMixin = true,            -- only sets the zone name text
	ZoneLabelDataProviderMixin = true,
	WorldMap_DebugDataProviderMixin = true,
	SuperTrackWaypointDataProviderMixin = true,   -- world-map-only waypoint arrow handling
	WoWLabsAreaDataProviderMixin = true,
	PlunderstormCircleDataProviderMixin = true,
	WorldMap_EventOverlayDataProviderMixin = true,
	NeighborhoodMapDataProviderMixin = true,
	EncounterJournalDataProviderMixin = true,
	ClickToZoomDataProviderMixin = true,
	QuestSessionDataProviderMixin = true,
}

local function MixinCandidates()
	local list = {}
	local base = MapCanvasDataProviderMixin.RefreshAllData
	for name, value in pairs(_G) do
		if type(name) == "string" and name:find("DataProvider", 1, true)
			and type(value) == "table"
			and type(rawget(value, "RefreshAllData")) == "function"
			and value.RefreshAllData ~= base then
			list[#list + 1] = { name = name, mixin = value }
		end
	end
	return list
end

-- Which global mixin built this provider instance? (best match of shared function objects)
local function IdentifyProvider(provider, candidates)
	local best, bestScore
	for _, candidate in ipairs(candidates) do
		local mixin = candidate.mixin
		if provider.RefreshAllData == mixin.RefreshAllData then
			local score = 0
			for key, value in pairs(mixin) do
				if type(value) == "function" and provider[key] == value then
					score = score + 1
				end
			end
			if not bestScore or score > bestScore then
				best, bestScore = candidate.name, score
			end
		end
	end
	return best
end

local poiProviders      -- provider instances in the POI group, built once
local poiOnMap = {}     -- provider -> true while attached to the map
Ext.poiNames = {}       -- provider -> name of the mixin it was made from
-- the mixins that have a row (tick, size, opacity) on the Blizzard icons page; any other POI provider follows the master switch only
Ext.BZ_BY_MIXIN = {
	AreaPOIDataProviderMixin = "area", AreaPOIEventDataProviderMixin = "event", GossipDataProviderMixin = "gossip",
	FlightPointDataProviderMixin = "flight", PetTamerDataProviderMixin = "tamer", DungeonEntranceDataProviderMixin = "dungeon",
	DelveEntranceDataProviderMixin = "delve", DigSiteDataProviderMixin = "dig",
}

-- does Entrances.lua leave the game's own entrance list to Blizzard's layer?
function MapMirrorBlizzardDrawsEntrances()
	return (DB and DB.poi and not (DB.hiddenBlizz and DB.hiddenBlizz.dungeon) and type(_G.DungeonEntranceDataProviderMixin) == "table") and true or false
end

function Ext.ProviderWanted(provider, master)
	if not master then return false end
	local kind = Ext.BZ_BY_MIXIN[Ext.poiNames[provider] or ""]
	return not (kind and DB and DB.hiddenBlizz and DB.hiddenBlizz[kind])
end

-- Blizzard builds providers with CreateFromMixins, so an instance carries the mixin's
-- own function objects; matching RefreshAllData tells us which mixin it came from.
local function FindProviders(map, mixin)
	local found = {}
	local fn = mixin.RefreshAllData
	if type(fn) ~= "function" or fn == MapCanvasDataProviderMixin.RefreshAllData then
		return found
	end
	if type(map.dataProviders) == "table" then
		for provider in pairs(map.dataProviders) do
			if provider.RefreshAllData == fn then
				found[#found + 1] = provider
			end
		end
	end
	return found
end

local function AddParityProviders(map, seen)
	local main = _G.WorldMapFrame
	if not (main and type(main.dataProviders) == "table" and type(map.dataProviders) == "table") then
		Note("parity: the main world map isn't available to compare with")
		return
	end

	local handled = {}   -- mixins another group already manages
	for _, group in pairs(GROUPS) do
		for _, name in ipairs(group) do handled[name] = true end
	end
	for _, name in ipairs(POI_MIXINS) do handled[name] = true end

	local candidates = MixinCandidates()
	for provider in pairs(main.dataProviders) do
		local name = IdentifyProvider(provider, candidates)
		if name and not handled[name] and not PARITY_SKIP[name] then
			handled[name] = true
			local mixin = _G[name]
			if #FindProviders(map, mixin) == 0 then
				local ok, err = pcall(function()
					local added = secure(CreateFromMixins, mixin)
					secure(map.AddDataProvider, map, added)
					seen[added] = true
					poiOnMap[added] = true
					Ext.poiNames[added] = name
					poiProviders[#poiProviders + 1] = added
				end)
				Note(ok and ("poi parity with main map, added: " .. name)
					or ("poi parity FAILED: " .. name .. " -> " .. tostring(err)))
			end
		end
	end
end

local function CollectPOI(map)
	poiProviders = {}
	local seen = {}

	for _, name in ipairs(POI_MIXINS) do
		local mixin = _G[name]
		if type(mixin) ~= "table" then
			Note("poi skipped (not on this client): " .. name)
		else
			local existing = FindProviders(map, mixin)
			if #existing > 0 then
				for _, provider in ipairs(existing) do
					if not seen[provider] then
						seen[provider] = true
						poiOnMap[provider] = true
						Ext.poiNames[provider] = name
						poiProviders[#poiProviders + 1] = provider
					end
				end
				Note("poi on Blizzard's map: " .. name)
			else
				local ok, err = pcall(function()
					local provider = secure(CreateFromMixins, mixin)
					secure(map.AddDataProvider, map, provider)
					seen[provider] = true
					poiOnMap[provider] = true
					Ext.poiNames[provider] = name
					poiProviders[#poiProviders + 1] = provider
				end)
				Note(ok and ("poi added: " .. name) or ("poi FAILED: " .. name .. " -> " .. tostring(err)))
			end
		end
	end

	AddParityProviders(map, seen)
end

local function SyncPOI(map, wanted)
	if not poiProviders then
		CollectPOI(map)
	end
	for _, provider in ipairs(poiProviders) do
		local want = Ext.ProviderWanted(provider, wanted)
		if want and not poiOnMap[provider] then
			pcall(secure, map.AddDataProvider, map, provider)
			poiOnMap[provider] = true
		elseif not want and poiOnMap[provider] then
			pcall(secure, map.RemoveDataProvider, map, provider)
			poiOnMap[provider] = nil
		end
	end
	-- whether the game's own entrance layer is drawing decides what Entrances.lua draws
	if MapMirrorEntrancesReset then MapMirrorEntrancesReset() end
	Ext.RefreshSoon("entrances")
end

-- OpenMap's three extras. Called again when OpenMap loads after us.
local function SyncOpenMap(map)
	SyncExternal(map, "openMapPeople", DB.openMapFriends or DB.openMapGuild)
	SyncExternal(map, "openMapFog", DB.fogSource == "openmap")
	SyncExternal(map, "openMapDungeons", DB.openMapDungeons)
end

local function SyncAll(map)
	SyncPOI(map, DB.poi)
	SyncGroup(map, "quests", DB.quests)
	SyncGroup(map, "worldQuests", DB.worldQuests)
	SyncExternal(map, "dim", DB.dim)
	SyncExternal(map, "playerMarker", DB.playerMarker)
	SyncExternal(map, "addonIcons", DB.addonIcons)
	SyncExternal(map, "handyNotes", DB.handyNotes)
	SyncExternal(map, "tomTom", DB.tomTom)
	SyncExternal(map, "route", DB.route)
	SyncExternal(map, "gather", DB.gather)
	SyncExternal(map, "landmarks", DB.landmarks)
	SyncExternal(map, "entrances", DB.entrances)
	SyncOpenMap(map)
end

----------------------------------------------------------------------
-- setup / toggle
----------------------------------------------------------------------

-- Runs once, the first time the map is available.
local function Setup()
	if ready then
		return BattlefieldMapFrame
	end
	if not DB then
		return nil
	end

	local map = GetMap()
	if not map then
		return nil
	end
	if not map.GetPinFrameLevelsManager or not map.AddDataProvider then
		Note("BattlefieldMapFrame is missing MapCanvas methods; layers not added")
		return nil
	end

	ready = true
	log = {}

	local ok, err = pcall(AddPinLevels, map)
	if not ok then Note("pin levels FAILED: " .. tostring(err)) end

	SyncAll(map)

	-- Blizzard's own opacity menu calls RefreshAlpha; make sure our value always wins.
	if map.RefreshAlpha then
		hooksecurefunc(map, "RefreshAlpha", ApplyAlpha)
	end
	if map.RefreshAllDataProviders then
		hooksecurefunc(map, "RefreshAllDataProviders", function() pcall(Ext.ScaleFlightPins); Ext.PrecedenceSoon() end)
	end
	if map.AcquirePin then   -- a flight master pin acquired on its own (a provider refreshing itself) is sized too
		hooksecurefunc(map, "AcquirePin", function(_, template)
			if Ext.IsFlightTemplate(template) or Ext.BlizzKindOfTemplate(template) then pcall(Ext.ScaleFlightPins) end
			Ext.PrecedenceSoon()
		end)
		map:HookScript("OnShow", function() C_Timer.After(1, function() pcall(Ext.ScaleFlightPins) end) end)
	end

	InstallTabHandling()
	map:HookScript("OnShow", KeepOnScreenSoon)   -- re-check the position whenever the map is shown
	map:HookScript("OnShow", StartTicker)
	map:HookScript("OnShow", function() C_Timer.After(0, FollowPlayer) end)
	map:HookScript("OnHide", StopTicker)

	ApplyGroupMembers()
	ApplyFog()
	ApplyScale()
	ApplyZoom()
	Ext.ApplyMargin()
	Ext.ApplyMarginBg()
	ApplyAlpha()
	ApplyClickThrough()
	ApplyGatherButtons()
	RefreshProviders(map)
	if map:IsShown() then StartTicker() end

	return map
end

-- master switch, shared by the options page and the slash command
local function SetGatherMaster(value)
	DB.gather = value and true or false
	local map = Setup()
	if map then SyncExternal(map, "gather", DB.gather); RefreshProviders(map) end
	ApplyGatherButtons()
end

function MapMirror_Toggle()
	local map = Setup()
	if not map then
		Print("this client doesn't have Blizzard's secondary map frame (BattlefieldMapFrame). Run /mapmirror debug.")
		return
	end
	if map.Toggle then
		map:Toggle()
	else
		map:SetShown(not map:IsShown())
	end
end


-- Veilmap re-anchors the main world map to the screen centre (its saved position defaults to CENTER,
-- and the Forever client never loads saved variables, so it is always CENTER) on every open and
-- resize. It calls MapFrame.ApplyPosition through its own table, so replacing that one function
-- stops it without touching anything else (scale, fade and dragging still work).
local vmOrigApplyPosition
local function ApplyMainMapFree()
	local vm = _G.Veilmap
	local mf = type(vm) == "table" and vm.MapFrame
	if type(mf) ~= "table" or type(mf.ApplyPosition) ~= "function" then return false end
	if DB and DB.keepMainMap then
		if not vmOrigApplyPosition then vmOrigApplyPosition = mf.ApplyPosition end
		mf.ApplyPosition = function() end
	elseif vmOrigApplyPosition then
		mf.ApplyPosition = vmOrigApplyPosition
	end
	return true
end

-- Fog of war sources. veilmap, openmap and dim are wired up: Veilmap's code is open and exposes a switch
-- for the Battlefield Map; "openmap" draws OpenMap's own pictures of the unexplored pieces (OpenMapLink.lua);
-- "dim" is MapMirror's own approximation. Naowh Forever is closed source and
-- Questie has no unexplored-area drawing that I could find, so those are listed when installed but
-- have no hook yet - /mapmirror fogprobe prints what they expose so one can be written.
local function AddonOn(name)
	return C_AddOns and C_AddOns.IsAddOnLoaded and C_AddOns.IsAddOnLoaded(name) and true or false
end

local FOG_SOURCES = {
	{ key = "veilmap", label = "Veilmap",          wired = true,
		detect = function() return type(_G.Veilmap) == "table" end },
	{ key = "openmap", label = "OpenMap / OpenMapPlus", wired = true,
		detect = function() return type(_G.MapMirrorOpenMap) == "table" and _G.MapMirrorOpenMap.HasReveal() end },
	{ key = "naowh",   label = "Naowh Forever",    wired = false,
		detect = function() return AddonOn("NaowhForever") or _G.NaowhForever ~= nil end },
	{ key = "questie", label = "Questie",          wired = false,
		detect = function() return type(_G.QuestieLoader) == "table" or AddonOn("Questie") end },
	{ key = "dim",     label = "Built-in dimming", wired = true,
		detect = function() return true end },
	{ key = "none",    label = "Off",              wired = true,
		detect = function() return true end },
}

local function FogSourceInfo(key)
	for _, src in ipairs(FOG_SOURCES) do
		if src.key == key then return src end
	end
end

local function AvailableFogSources()
	local list = {}
	for _, src in ipairs(FOG_SOURCES) do
		if src.detect() or src.key == DB.fogSource then list[#list + 1] = src end
	end
	return list
end

local function SetFogSource(key)
	local src = FogSourceInfo(key)
	if not src then return end
	DB.fogSource = key
	DB.fog = (key == "veilmap")
	DB.dim = (key == "dim")
	ApplyFog()
	local map = Setup()
	if map then
		SyncExternal(map, "dim", DB.dim)
		SyncExternal(map, "openMapFog", key == "openmap")
		RefreshProviders(map)
	end
	if key == "veilmap" and not VeilmapFog() then
		Print("Veilmap isn't loaded; the choice is saved for when it is")
	elseif key == "openmap" and not src.detect() then
		Print("OpenMap / OpenMapPlus isn't loaded; the choice is saved for when it is")
	elseif not src.wired then
		Print(src.label .. "'s own unexplored-area drawing isn't hooked into the mirror yet (its code isn't open). Run /mapmirror fogprobe and send me the output.")
	end
end

-- /mapmirror fogprobe: list what Naowh Forever / Questie / the maps expose that looks fog-related.
local function PrintFogProbe()
	local pat = "unexplor|fog|reveal|explor|overlay"
	local function hit(k)
		k = tostring(k):lower()
		for word in pat:gmatch("[^|]+") do
			if k:find(word, 1, true) then return true end
		end
	end
	local seen, count = {}, 0
	local function scan(t, path, depth)
		if type(t) ~= "table" or seen[t] or depth > 3 or count > 60 then return end
		seen[t] = true
		local n = 0
		for k, v in pairs(t) do
			n = n + 1
			if n > 600 then break end
			local key = tostring(k)
			if hit(key) and count <= 60 then
				count = count + 1
				local vt = type(v)
				Print(("  %s.%s = %s"):format(path, key, (vt == "boolean" or vt == "number" or vt == "string") and tostring(v) or vt))
			end
			if type(v) == "table" and key ~= "_G" then scan(v, path .. "." .. key, depth + 1) end
		end
	end
	local found = false
	for name, v in pairs(_G) do
		local l = type(name) == "string" and name:lower() or ""
		if type(v) == "table" and (l:find("naowh", 1, true) or l:find("questie", 1, true)) and name ~= "QuestieLoader" then
			found = true
			Print("global " .. name)
			scan(v, name, 1)
		end
	end
	if not found then Print("no Naowh Forever / Questie globals found") end
	for _, frame in ipairs({ WorldMapFrame, BattlefieldMapFrame }) do
		if frame and frame.dataProviders then
			Print((frame == WorldMapFrame and "main map" or "mirror") .. " data providers:")
			for provider in pairs(frame.dataProviders) do
				local tmpl = provider.GetPinTemplate and select(2, pcall(provider.GetPinTemplate, provider))
				local names = {}
				for k, v in pairs(provider) do
					if type(v) == "string" and hit(v) then names[#names + 1] = k .. "=" .. v end
				end
				if hit(tostring(tmpl)) or #names > 0 then
					Print(("  %s %s"):format(tostring(tmpl), table.concat(names, ", ")))
				end
			end
		end
	end
	Print("done - paste this output when asking for a Naowh/Questie fog hook")
end

----------------------------------------------------------------------
-- settings panel
----------------------------------------------------------------------


-- withInput: a number box in place of the value text, so an exact value can be typed (the slider only
-- offers its steps). The box is not capped at maxV (only at minV); the slider just shows its end.
local function MakeSlider(parent, y, label, minV, maxV, step, fmt, get, set, withInput)
	local title = parent:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	title:SetPoint("TOPLEFT", 16, y)
	title:SetText(label)

	local value, box
	if withInput then
		box = CreateFrame("EditBox", nil, parent, "InputBoxTemplate")
		box:SetSize(54, 18)
		box:SetPoint("TOPRIGHT", -16, y + 4)
		box:SetAutoFocus(false)
		box:SetMaxLetters(8)
		box:SetJustifyH("CENTER")
	else
		value = parent:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
		value:SetPoint("TOPRIGHT", -16, y)
	end

	local function showValue(v)
		local text = string.format(fmt, v)
		if box then
			if not box:HasFocus() then box:SetText(text) end
		else
			value:SetText(text)
		end
	end

	local slider = CreateFrame("Slider", nil, parent)
	slider:SetOrientation("HORIZONTAL")
	slider:SetPoint("TOPLEFT", 16, y - 18)
	slider:SetPoint("TOPRIGHT", -16, y - 18)
	slider:SetHeight(16)
	slider:SetMinMaxValues(minV, maxV)
	slider:SetValueStep(step)
	if slider.SetObeyStepOnDrag then slider:SetObeyStepOnDrag(true) end
	slider:SetThumbTexture("Interface\\Buttons\\UI-SliderBar-Button-Horizontal")

	local track = slider:CreateTexture(nil, "BACKGROUND")
	track:SetColorTexture(1, 1, 1, 0.15)
	track:SetHeight(4)
	track:SetPoint("LEFT")
	track:SetPoint("RIGHT")

	local typing = false   -- the slider is being moved to follow a typed value: don't set it again from here
	slider:SetValue(get())
	showValue(get())
	slider:SetScript("OnValueChanged", function(_, v)
		if typing then return end
		showValue(v)
		if controlsRefreshing then return end
		set(v)
	end)

	if box then
		local function commit()
			local n = tonumber((box:GetText() or ""):gsub(",", "."):match("^%s*(.-)%s*$"))
			if n then
				n = math.max(n, minV)
				typing = true
				slider:SetValue(n)
				typing = false
				set(n)
			end
			box:SetText(string.format(fmt, get()))
		end
		box:SetScript("OnEnterPressed", function(self) commit(); self:ClearFocus() end)
		box:SetScript("OnEditFocusLost", function() commit() end)
		box:SetScript("OnEscapePressed", function(self) self:SetText(string.format(fmt, get())); self:ClearFocus() end)
	end

	controlRefreshers[#controlRefreshers + 1] = function()
		typing = true
		slider:SetValue(get())
		typing = false
		showValue(get())
	end
	return slider
end

local function MakeCheck(parent, y, label, get, set)
	local check = CreateFrame("CheckButton", nil, parent)
	check:SetSize(24, 24)
	check:SetPoint("TOPLEFT", 12, y)
	check:SetNormalTexture("Interface\\Buttons\\UI-CheckBox-Up")
	check:SetPushedTexture("Interface\\Buttons\\UI-CheckBox-Down")
	check:SetHighlightTexture("Interface\\Buttons\\UI-CheckBox-Highlight", "ADD")
	check:SetCheckedTexture("Interface\\Buttons\\UI-CheckBox-Check")

	local text = check:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	text:SetPoint("LEFT", check, "RIGHT", 4, 0)
	text:SetText(label)

	check:SetChecked(get())
	check:SetScript("OnClick", function(self)
		set(self:GetChecked() and true or false)
	end)
	controlRefreshers[#controlRefreshers + 1] = function() check:SetChecked(get()) end
	return check
end

-- The options live under Options > AddOns > MapMirror: a general page, with a sub-page for each addon whose
-- options are specific to it (Naowh Forever, OpenMap, other addons). Each page is built the first time it is
-- shown (so the labels know which addons are loaded by then) and sits in a scroll frame.

-- A top-down layout: each call places one control under the last and moves the cursor down.
local PAGE_WIDTH = 600

local function NewPage(canvas, scrollName)
	local scroll = CreateFrame("ScrollFrame", scrollName, canvas, "UIPanelScrollFrameTemplate")
	scroll:SetPoint("TOPLEFT", 4, -4)
	scroll:SetPoint("BOTTOMRIGHT", -28, 4)
	local p = CreateFrame("Frame", nil, scroll)
	p:SetSize(PAGE_WIDTH, 100)
	scroll:SetScrollChild(p)

	local page = { frame = p, y = -8 }

	-- Each group of options sits in its own card: a faint filled box with a thin gold border, with a gap between cards.
	-- The card's top is set when its heading is placed and its bottom when the next heading (or the end) comes.
	local function CloseCard(self)
		local c = self.card
		if not c then return end
		self.card = nil
		local bottom = self.y - 2
		c.fill:SetPoint("BOTTOMRIGHT", p, "TOPRIGHT", -6, bottom)
		c.bottomLine:SetPoint("TOPLEFT", p, "TOPLEFT", 6, bottom)
		c.bottomLine:SetPoint("TOPRIGHT", p, "TOPRIGHT", -6, bottom)
		c.left:SetPoint("BOTTOMLEFT", p, "TOPLEFT", 6, bottom)
		c.right:SetPoint("BOTTOMRIGHT", p, "TOPRIGHT", -6, bottom)
		self.y = bottom - 14
	end
	local function OpenCard(self)
		local top = self.y
		local function tex(sub, r, g, b, a)
			local t = p:CreateTexture(nil, "BACKGROUND", nil, sub)
			t:SetColorTexture(r, g, b, a)
			return t
		end
		local c = {
			fill = tex(-2, 1, 1, 1, 0.045),
			topLine = tex(-1, 1, 0.82, 0, 0.3),
			bottomLine = tex(-1, 1, 0.82, 0, 0.3),
			left = tex(-1, 1, 0.82, 0, 0.3),
			right = tex(-1, 1, 0.82, 0, 0.3),
		}
		c.top = top
		c.fill:SetPoint("TOPLEFT", p, "TOPLEFT", 6, top)
		c.topLine:SetHeight(1)
		c.topLine:SetPoint("TOPLEFT", p, "TOPLEFT", 6, top)
		c.topLine:SetPoint("TOPRIGHT", p, "TOPRIGHT", -6, top)
		c.bottomLine:SetHeight(1)
		c.left:SetWidth(1)
		c.left:SetPoint("TOPLEFT", p, "TOPLEFT", 6, top)
		c.right:SetWidth(1)
		c.right:SetPoint("TOPRIGHT", p, "TOPRIGHT", -6, top)
		self.card = c
	end

	-- a big gold heading with a line under it: a group of options, in a card of its own
	function page:Header(text)
		CloseCard(self)
		if self.y < -8 then self.y = self.y - 2 end
		OpenCard(self)
		self.y = self.y - 10
		local fs = p:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
		fs:SetPoint("TOPLEFT", 16, self.y)
		fs:SetText(text)
		local line = p:CreateTexture(nil, "ARTWORK")
		line:SetColorTexture(1, 0.82, 0, 0.35)
		line:SetHeight(1)
		line:SetPoint("TOPLEFT", 16, self.y - 22)
		line:SetPoint("TOPRIGHT", -16, self.y - 22)
		self.y = self.y - 38
	end

	-- a smaller white heading: a sub-group inside a group
	function page:Sub(text)
		self.y = self.y - 10
		local fs = p:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
		fs:SetPoint("TOPLEFT", 16, self.y)
		fs:SetText(text)
		self.y = self.y - 24
	end

	-- grey explanatory text
	function page:Note(text)
		local fs = p:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
		fs:SetPoint("TOPLEFT", 16, self.y)
		fs:SetWidth(PAGE_WIDTH - 40)
		fs:SetJustifyH("LEFT")
		fs:SetText(text)
		self.y = self.y - fs:GetStringHeight() - 14
	end

	function page:Check(label, get, set)
		local c = MakeCheck(p, self.y, label, get, set)
		self.y = self.y - 30
		return c
	end

	-- a widget of your own: build(parent, y) draws it from y downwards and it takes `height` pixels
	function page:Raw(height, build)
		build(p, self.y)
		self.y = self.y - height
	end

	function page:Slider(label, minV, maxV, step, fmt, get, set, withInput)
		local sl = MakeSlider(p, self.y, label, minV, maxV, step, fmt, get, set, withInput ~= false)   -- every number has a box
		self.y = self.y - 52
		return sl
	end

	function page:Button(text, onClick)
		local btn = CreateFrame("Button", nil, p, "UIPanelButtonTemplate")
		btn:SetSize(222, 22)
		btn:SetPoint("TOPLEFT", 14, self.y)
		btn:SetText(text)
		btn:SetScript("OnClick", onClick)
		self.y = self.y - 36
		return btn
	end

	-- A drop-down list. choices() returns { { key = ..., text = ... }, ... }; get() the current key; set(key) is called
	-- when one is picked. The button reads prefix .. the current choice's text .. suffix(key) (suffix is optional).
	-- Falls back to a click-to-cycle button where the client has no drop-down template.
	function page:Dropdown(prefix, choices, get, set, suffix)
		local widget
		local function caption()
			local key = get()
			local name
			for _, c in ipairs(choices()) do
				if c.key == key then name = c.text end
			end
			return prefix .. (name or tostring(key)) .. (suffix and suffix(key) or "")
		end
		local function refreshCaption()
			if not widget then return end
			if widget.OverrideText then widget:OverrideText(caption()) else widget:SetText(caption()) end
		end
		local function pick(key)
			set(key)
			refreshCaption()
		end

		local ok, dd = pcall(CreateFrame, "DropdownButton", nil, p, "WowStyle1DropdownTemplate")
		if ok and dd and dd.SetupMenu then
			dd:SetWidth(300)
			dd:SetPoint("TOPLEFT", 14, self.y)
			dd:SetupMenu(function(_, root)
				for _, c in ipairs(choices()) do
					root:CreateRadio(c.text, function(k) return get() == k end, function(k) pick(k) end, c.key)
				end
			end)
			widget = dd
		else
			local btn = CreateFrame("Button", nil, p, "UIPanelButtonTemplate")
			btn:SetSize(300, 22)
			btn:SetPoint("TOPLEFT", 14, self.y)
			btn:SetScript("OnClick", function()
				local list, at = choices(), 1
				for i, c in ipairs(list) do
					if c.key == get() then at = i end
				end
				pick(list[at % #list + 1].key)
			end)
			widget = btn
		end
		refreshCaption()
		controlRefreshers[#controlRefreshers + 1] = refreshCaption
		self.y = self.y - 36
		return widget
	end

	-- a colour swatch with a label: click it to open the colour picker. get() returns r, g, b; set(r, g, b) is called
	-- with each change.
	function page:Color(label, get, set)
		local btn = CreateFrame("Button", nil, p)
		btn:SetSize(22, 22)
		btn:SetPoint("TOPLEFT", 16, self.y)
		local border = btn:CreateTexture(nil, "BACKGROUND")
		border:SetAllPoints()
		border:SetColorTexture(1, 1, 1, 0.8)
		local fill = btn:CreateTexture(nil, "ARTWORK")
		fill:SetPoint("TOPLEFT", 2, -2)
		fill:SetPoint("BOTTOMRIGHT", -2, 2)
		local text = btn:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
		text:SetPoint("LEFT", btn, "RIGHT", 8, 0)
		text:SetText(label)
		local function paint()
			local r, g, b = get()
			fill:SetColorTexture(r or 0, g or 0, b or 0, 1)
		end
		paint()
		btn:SetScript("OnClick", function()
			local r, g, b = get()
			Ext.PickColor({ r or 0, g or 0, b or 0 }, function(nr, ng, nb)
				set(nr, ng, nb)
				paint()
			end)
		end)
		controlRefreshers[#controlRefreshers + 1] = paint
		self.y = self.y - 32
		return btn
	end

	function page:Done()
		CloseCard(self)
		p:SetHeight(-self.y + 16)
		if self.afterDone then self.afterDone() end
	end

	-- A list of icons, each row with a tick (shown or not), a size slider and an opacity slider, in a card of its own.
	-- fill(api) is called every time the page is shown or the list is refreshed (kinds of addon icons only exist once the
	-- mirror has drawn them), and says what is in the list:
	--   api.Head(text)      a heading inside the list
	--   api.Note(text)      a line of grey text
	--   api.Row(entry)      one icon: { key = style key, label, atlas / tex (its picture), on(), setOn(v),
	--                         size = { min, max, get(), set(v) } (omit: the kind's own size multiplier, 0.2 - 4),
	--                         flight = the seen kind (adds the flight master tick), flightKey, refresh = provider name }
	--   api.Kinds(filter)   a row for each kind of addon icon the mirror has drawn, filter(owner) -> true to list it
	--   api.Plugins()       a row for each HandyNotes plugin
	-- It must be the last thing on a page: the card and the page grow or shrink with the list.
	-- opts.flightReset: add the "Reset flight master ticks" button.
	function page:PinList(title, fill, opts)
		opts = opts or {}
		self:Header(title)
		local card = self.card
		local ROW_W = PAGE_WIDTH - 40
		local rebuild
		local current = {}   -- the entries of the rows now shown

		-- three small buttons side by side
		local function SmallButton(x, text, onClick)
			local btn = CreateFrame("Button", nil, p, "UIPanelButtonTemplate")
			btn:SetSize(176, 22)
			btn:SetPoint("TOPLEFT", x, self.y)
			btn:SetText(text)
			btn:SetScript("OnClick", onClick)
			return btn
		end
		SmallButton(14, "Show all", function()
			for _, e in ipairs(current) do
				if not e.on() then e.setOn(true) end
			end
			rebuild()
		end)
		SmallButton(196, "Reset size and opacity", function()
			for _, e in ipairs(current) do
				DB.pinStyle[e.key] = nil
				if e.size and e.size.reset then e.size.reset() end
			end
			Ext.RestyleSoon()
			rebuild()
		end)
		SmallButton(378, "Refresh list", function() rebuild() end)
		self.y = self.y - 30
		if opts.flightReset then
			self:Button("Reset flight master ticks", function()
				wipe(DB.flightTypes)
				Ext.RefreshSoon("addonIcons")
				rebuild()
			end)
		end

		local topY = self.y
		local holder = CreateFrame("Frame", nil, p)
		holder:SetPoint("TOPLEFT", p, "TOPLEFT", 16, topY)
		holder:SetSize(ROW_W, 10)

		-- column heads
		local sizeHead = holder:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
		sizeHead:SetPoint("TOPLEFT", holder, "TOPLEFT", 238, 0)
		sizeHead:SetText("Size (x)")
		local alphaHead = holder:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
		alphaHead:SetPoint("TOPLEFT", holder, "TOPLEFT", 380, 0)
		alphaHead:SetText("Opacity (%)")
		local showHead = holder:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
		showHead:SetPoint("TOPLEFT", holder, "TOPLEFT", 0, 0)
		showHead:SetText("Show")
		local HEAD_H = 18

		local rows, heads = {}, {}

		-- one small slider with a number box beside it; which is "size" or "alpha" (the row's entry has sizeGet / sizeSet /
		-- sizeMin / sizeMax and the same for alpha, all in the units the slider shows)
		local function MiniSlider(r, which, x, width, step, fmt)
			local sl = CreateFrame("Slider", nil, r)
			sl:SetOrientation("HORIZONTAL")
			sl:SetPoint("LEFT", r, "LEFT", x, 0)
			sl:SetSize(width, 14)
			sl:SetValueStep(step)
			if sl.SetObeyStepOnDrag then sl:SetObeyStepOnDrag(true) end
			sl:SetThumbTexture("Interface\\Buttons\\UI-SliderBar-Button-Horizontal")
			local track = sl:CreateTexture(nil, "BACKGROUND")
			track:SetColorTexture(1, 1, 1, 0.15)
			track:SetHeight(4)
			track:SetPoint("LEFT")
			track:SetPoint("RIGHT")

			local box = CreateFrame("EditBox", nil, r, "InputBoxTemplate")
			box:SetSize(38, 18)
			box:SetPoint("LEFT", sl, "RIGHT", 8, 0)
			box:SetAutoFocus(false)
			box:SetMaxLetters(7)
			box:SetJustifyH("CENTER")

			local function show()
				local e = r.entry
				if e and not box:HasFocus() then box:SetText(string.format(fmt, e[which .. "Get"]())) end
			end
			sl:SetScript("OnValueChanged", function(_, v)
				local e = r.entry
				if r.loading or not e then return end
				e[which .. "Set"](v)
				if not box:HasFocus() then box:SetText(string.format(fmt, v)) end
			end)
			local function commit()
				local e = r.entry
				if not e then return end
				local n = tonumber((box:GetText() or ""):gsub(",", "."):match("^%s*(.-)%s*$"))
				if n then
					n = math.max(n, e[which .. "Min"])
					if which == "alpha" then n = math.min(n, 100) end   -- (size may go past the slider's end; opacity can't)
					r.loading = true
					sl:SetValue(n)
					r.loading = false
					e[which .. "Set"](n)
				end
				box:SetText(string.format(fmt, e[which .. "Get"]()))
			end
			box:SetScript("OnEnterPressed", function(self) commit(); self:ClearFocus() end)
			box:SetScript("OnEditFocusLost", function() commit() end)
			box:SetScript("OnEscapePressed", function(self) show(); self:ClearFocus() end)
			sl.box, sl.fmt = box, fmt
			return sl
		end

		local function Row(i)
			local r = rows[i]
			if r then return r end
			r = CreateFrame("Frame", nil, holder)
			r:SetSize(ROW_W, 22)
			r.cb = CreateFrame("CheckButton", nil, r)
			r.cb:SetSize(22, 22)
			r.cb:SetPoint("LEFT", 0, 0)
			r.cb:SetNormalTexture("Interface\\Buttons\\UI-CheckBox-Up")
			r.cb:SetPushedTexture("Interface\\Buttons\\UI-CheckBox-Down")
			r.cb:SetHighlightTexture("Interface\\Buttons\\UI-CheckBox-Highlight", "ADD")
			r.cb:SetCheckedTexture("Interface\\Buttons\\UI-CheckBox-Check")
			r.icon = r:CreateTexture(nil, "ARTWORK")
			r.icon:SetSize(16, 16)
			r.icon:SetPoint("LEFT", r.cb, "RIGHT", 4, 0)
			r.text = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
			r.text:SetPoint("LEFT", r.icon, "RIGHT", 6, 0)
			r.text:SetWidth(176)
			r.text:SetJustifyH("LEFT")
			r.text:SetWordWrap(false)
			r.sizeSl = MiniSlider(r, "size", 238, 92, 0.05, "%.2f")
			r.alphaSl = MiniSlider(r, "alpha", 380, 92, 1, "%d")
			-- the flight master tick (kinds of addon icons only)
			r.fm = CreateFrame("CheckButton", nil, r)
			r.fm:SetSize(22, 22)
			r.fm:SetPoint("RIGHT", r, "RIGHT", -2, 0)
			r.fm:SetNormalTexture("Interface\\Buttons\\UI-CheckBox-Up")
			r.fm:SetPushedTexture("Interface\\Buttons\\UI-CheckBox-Down")
			r.fm:SetHighlightTexture("Interface\\Buttons\\UI-CheckBox-Highlight", "ADD")
			r.fm:SetCheckedTexture("Interface\\Buttons\\UI-CheckBox-Check")
			r.fm:SetScript("OnEnter", function(self)
				GameTooltip:SetOwner(self, "ANCHOR_LEFT")
				GameTooltip:SetText("Flight master size", 1, 1, 1)
				GameTooltip:AddLine("Size this kind with the flight master size slider on the General page.", 0.8, 0.8, 0.8, true)
				GameTooltip:Show()
			end)
			r.fm:SetScript("OnLeave", function() GameTooltip:Hide() end)
			rows[i] = r
			return r
		end
		local function Head(i)
			local h = heads[i]
			if h then return h end
			h = holder:CreateFontString(nil, "OVERLAY", "GameFontNormal")
			heads[i] = h
			return h
		end

		-- the default size / opacity accessors of an entry: the kind's own style under its key
		local function Complete(e)
			local key = e.key
			if e.size then
				e.sizeGet, e.sizeSet, e.sizeMin, e.sizeMax = e.size.get, e.size.set, e.size.min or 0.2, e.size.max or 4
			else
				e.sizeGet = function() return (MapMirrorPinStyle(key)) end
				e.sizeSet = function(v)
					Ext.PinStyleSet(key, "size", math.max(0.05, v))
					Ext.RestyleSoon(key)
				end
				e.sizeMin, e.sizeMax = 0.2, 4
			end
			e.alphaGet = function() return math.floor(select(2, MapMirrorPinStyle(key)) * 100 + 0.5) end
			e.alphaSet = function(v)
				Ext.PinStyleSet(key, "alpha", math.max(0, math.min(100, v)) / 100)
				Ext.RestyleSoon(key)
			end
			e.alphaMin, e.alphaMax = 0, 100
			return e
		end

		rebuild = function()
			for _, r in ipairs(rows) do r:Hide(); r.entry = nil end
			for _, h in ipairs(heads) do h:Hide() end
			wipe(current)
			local y, ri, hi = -HEAD_H - 4, 0, 0

			local api = {}
			function api.Head(text)
				hi = hi + 1
				local h = Head(hi)
				h:ClearAllPoints()
				h:SetPoint("TOPLEFT", holder, "TOPLEFT", 2, y - 6)
				h:SetText(text)
				h:Show()
				y = y - 28
			end
			function api.Note(text)
				ri = ri + 1
				local r = Row(ri)
				r:ClearAllPoints()
				r:SetPoint("TOPLEFT", holder, "TOPLEFT", 0, y)
				r.entry = nil
				r.cb:Hide(); r.fm:Hide(); r.icon:SetTexture(nil)
				r.sizeSl:Hide(); r.sizeSl.box:Hide(); r.alphaSl:Hide(); r.alphaSl.box:Hide()
				r.text:SetWidth(ROW_W)
				r.text:SetText(text)
				r:Show()
				y = y - 22
			end
			function api.Row(entry)
				local e = Complete(entry)
				current[#current + 1] = e
				ri = ri + 1
				local r = Row(ri)
				r:ClearAllPoints()
				r:SetPoint("TOPLEFT", holder, "TOPLEFT", 0, y)
				r.entry = e
				r.text:SetWidth(176)
				r.text:SetText(e.label)
				r.icon:SetTexCoord(0, 1, 0, 1)
				r.icon:SetTexture(nil)
				if e.atlas then pcall(r.icon.SetAtlas, r.icon, e.atlas)
				elseif e.tex ~= nil then pcall(r.icon.SetTexture, r.icon, e.tex) end

				r.cb:Show()
				r.cb:SetChecked(e.on())
				r.cb:SetScript("OnClick", function(self)
					e.setOn(self:GetChecked() and true or false)
					local dim = self:GetChecked() and 1 or 0.45
					r.sizeSl:SetAlpha(dim); r.alphaSl:SetAlpha(dim)
				end)
				local dim = e.on() and 1 or 0.45
				r.sizeSl:SetAlpha(dim); r.alphaSl:SetAlpha(dim)

				r.loading = true
				r.sizeSl:Show(); r.sizeSl.box:Show()
				r.sizeSl:SetMinMaxValues(e.sizeMin, e.sizeMax)
				r.sizeSl:SetValue(e.sizeGet())
				r.sizeSl.box:SetText(string.format(r.sizeSl.fmt, e.sizeGet()))
				r.alphaSl:Show(); r.alphaSl.box:Show()
				r.alphaSl:SetMinMaxValues(e.alphaMin, e.alphaMax)
				r.alphaSl:SetValue(e.alphaGet())
				r.alphaSl.box:SetText(string.format(r.alphaSl.fmt, e.alphaGet()))
				r.loading = false

				if e.flight then
					r.fm:Show()
					r.fm:SetChecked(Ext.IsFlightKind(e.flightKey, e.flight))
					r.fm:SetScript("OnClick", function(self)
						DB.flightTypes[e.flightKey] = self:GetChecked() and true or false
						Ext.RefreshSoon("addonIcons")
					end)
				else
					r.fm:Hide()
				end
				r:Show()
				y = y - 24
			end
			function api.Kinds(filter, emptyText)
				local owners, byOwner = {}, {}
				for key, t in pairs(Ext.seenTypes) do
					if not filter or filter(tostring(t.owner)) then
						if not byOwner[t.owner] then byOwner[t.owner] = {}; owners[#owners + 1] = t.owner end
						table.insert(byOwner[t.owner], { key = key, t = t })
					end
				end
				table.sort(owners)
				local count = 0
				for _, o in ipairs(owners) do
					api.Head(o)
					local list = byOwner[o]
					table.sort(list, function(a, b) return Ext.TypeLabel(a.t) < Ext.TypeLabel(b.t) end)
					for _, item in ipairs(list) do
						count = count + 1
						local key, t = item.key, item.t
						api.Row({
							key = key, label = ("%s  (%d)"):format(Ext.TypeLabel(t), t.here or 0),
							atlas = t.atlas, tex = t.tex, flight = t, flightKey = key,
							on = function() return not DB.hiddenTypes[key] end,
							setOn = function(v) DB.hiddenTypes[key] = (not v) or nil; Ext.RefreshSoon("addonIcons") end,
						})
					end
				end
				if count == 0 then
					api.Note(emptyText or "Nothing seen yet: open the mirror on a zone with icons, then press Refresh list.")
				end
			end
			function api.Plugins()
				local count = 0
				for _, name in ipairs(Ext.HandyNotesPluginNames()) do
					count = count + 1
					api.Row({
						key = "hn:" .. name, label = name,
						on = function() return not DB.hiddenPlugins[name] end,
						setOn = function(v) DB.hiddenPlugins[name] = (not v) or nil; Ext.RefreshSoon("handyNotes") end,
					})
				end
				if count == 0 then api.Note("No HandyNotes plugins found (is HandyNotes loaded?).") end
			end

			fill(api)

			holder:SetHeight(math.max(10, -y))
			-- the card and the page follow the list
			local bottom = topY + y - 8
			if card and card.top then
				card.fill:ClearAllPoints()
				card.fill:SetPoint("TOPLEFT", p, "TOPLEFT", 6, card.top)
				card.fill:SetPoint("BOTTOMRIGHT", p, "TOPRIGHT", -6, bottom)
				card.bottomLine:ClearAllPoints()
				card.bottomLine:SetPoint("TOPLEFT", p, "TOPLEFT", 6, bottom)
				card.bottomLine:SetPoint("TOPRIGHT", p, "TOPRIGHT", -6, bottom)
				card.left:ClearAllPoints()
				card.left:SetPoint("TOPLEFT", p, "TOPLEFT", 6, card.top)
				card.left:SetPoint("BOTTOMLEFT", p, "TOPLEFT", 6, bottom)
				card.right:ClearAllPoints()
				card.right:SetPoint("TOPRIGHT", p, "TOPRIGHT", -6, card.top)
				card.right:SetPoint("BOTTOMRIGHT", p, "TOPRIGHT", -6, bottom)
			end
			p:SetHeight(-(bottom - 14) + 16)
		end
		self.y = topY - 40          -- (the real size comes from rebuild, after Done)
		self.afterDone = rebuild
		p:HookScript("OnShow", rebuild)
		controlRefreshers[#controlRefreshers + 1] = rebuild
	end

	return page
end

local function ExternalLabel(key, text)
	local ext = EXTERNAL[key]
	return (text or ext.label) .. (ext.available() and "" or " (not loaded)")
end

local function SyncKey(key, value)
	local map = Setup()
	if map then SyncExternal(map, key, value); RefreshProviders(map) end
end

-- Cards that sit on the General page, one function each (they were on the Naowh Forever page / Misc).
local function AddRouteOptions(pg)
	pg:Header("Route line")
	pg:Note("The dotted path to your waypoint (Journeys).")
	pg:Check(ExternalLabel("route", "Show the route line"),
		function() return DB.route end,
		function(v) DB.route = v; SyncKey("route", v) end)
	pg:Slider("Dot size", 0.5, 3.0, 0.1, "%.1fx",
		function() return DB.routeSize end,
		function(v) DB.routeSize = v; Ext.RefreshRoute() end, true)
	pg:Slider("Spacing", 0.2, 3.0, 0.05, "%.2fx",
		function() return DB.routeSpacing end,
		function(v) DB.routeSpacing = v; Ext.RefreshRoute() end, true)
	pg:Color("Walking colour (automatic until you pick one)",
		function()
			local c = DB.routeWalkColor or MapMirrorRoutePinMixin.DefaultWalkColor()
			return c[1], c[2], c[3]
		end,
		function(r, g, b) DB.routeWalkColor = { r, g, b }; Ext.RefreshRoute() end)
	pg:Color("Flights, ships, portals (automatic until you pick one)",
		function()
			local c = DB.routeLegColor or { 1, 1, 1 }
			return c[1], c[2], c[3]
		end,
		function(r, g, b) DB.routeLegColor = { r, g, b }; Ext.RefreshRoute() end)
	pg:Button("Reset route look", function()
		DB.routeSize, DB.routeSpacing = DEFAULTS.routeSize, DEFAULTS.routeSpacing
		DB.routeWalkColor, DB.routeLegColor = false, false
		Ext.RefreshRoute()
		RefreshControls()
	end)
end

local function AddGatherOptions(pg)
	pg:Header("Gather icons")
	pg:Note("Herb and vein icons from Naowh's Glimmer (the ones it puts on the minimap) or from GatherMate2's saved nodes. Only the data is used; these switches are MapMirror's own.")
	pg:Check(ExternalLabel("gather", "Show gather icons"),
		function() return DB.gather end,
		function(v) SetGatherMaster(v) end)
	pg:Sub("Show")
	pg:Check("Herbs",
		function() return DB.gatherHerbs end,
		function(v) DB.gatherHerbs = v; MarkGatherDirty(); ApplyGatherButtons() end)
	pg:Check("Ore",
		function() return DB.gatherOre end,
		function(v) DB.gatherOre = v; MarkGatherDirty(); ApplyGatherButtons() end)
	pg:Sub("Look")
	pg:Slider("Icon size", 0.3, 3.0, 0.05, "%.2f",
		function() return DB.gatherSize end,
		function(v) DB.gatherSize = v; MarkGatherDirty() end)
end

local function AddButtonOptions(pg)
	pg:Header("Buttons")
	pg:Note("A row of small buttons on the mirror, all hung from one anchor: herb and ore (switch those icons on and off), center on me, and keep me centered (follows you; it waits the number of seconds below after you drag or zoom the map yourself). Each can be switched off here. Size and position below apply to all of them.")
	pg:Check("Herb button",
		function() return DB.btnHerb ~= false end,
		function(v) DB.btnHerb = v; ApplyGatherButtons() end)
	pg:Check("Ore button",
		function() return DB.btnOre ~= false end,
		function(v) DB.btnOre = v; ApplyGatherButtons() end)
	pg:Check("Center on me button",
		function() return DB.centerButton end,
		function(v) DB.centerButton = v; ApplyGatherButtons() end)
	pg:Check("Keep me centered button",
		function() return DB.btnFollow ~= false end,
		function(v) DB.btnFollow = v; ApplyGatherButtons() end)
	pg:Check("Dungeon floor arrows",
		function() return DB.btnFloors ~= false end,
		function(v)
			DB.btnFloors = v
			local OM = _G.MapMirrorOpenMap
			if OM and OM.StepFloor then OM.StepFloor(0) end
		end)
	pg:Check("Keep me centered (on / off)",
		function() return DB.followPlayer end,
		function(v) Ext.SetFollow(v); ApplyGatherButtons() end)
	pg:Slider("Keep centered: wait after I move the map (seconds)", 3, 120, 1, "%d",
		function() return DB.followTimeout end,
		function(v) DB.followTimeout = math.max(0, v) end)
	pg:Slider("Button size", 14, 48, 1, "%d",
		function() return DB.gatherButtonSize end,
		function(v) DB.gatherButtonSize = v; ApplyGatherButtons() end)
	pg:Sub("Anchor")
	pg:Dropdown("Corner: ",
		function()
			local list = {}
			for _, corner in ipairs(GATHER_CORNERS) do list[#list + 1] = { key = corner, text = GATHER_CORNER_NAME[corner] } end
			return list
		end,
		function() return DB.gatherButtonCorner end,
		function(key)
			DB.gatherButtonCorner = key
			ApplyGatherButtons()
		end)
	pg:Slider("In from the side", -100, 400, 1, "%d",
		function() return DB.gatherButtonX end,
		function(v) DB.gatherButtonX = v; ApplyGatherButtons() end)
	pg:Slider("In from the top / bottom", -100, 400, 1, "%d",
		function() return DB.gatherButtonY end,
		function(v) DB.gatherButtonY = v; ApplyGatherButtons() end)

	pg:Header("Settings button")
	pg:Note("A gear on the mirror that opens these settings. It has its own corner, so it doesn't sit on the row of buttons above.")
	pg:Check("Show the settings button",
		function() return DB.settingsButton ~= false end,
		function(v) DB.settingsButton = v; ApplySettingsButton() end)
	pg:Slider("Settings button size", 14, 48, 1, "%d",
		function() return DB.settingsButtonSize end,
		function(v) DB.settingsButtonSize = v; ApplySettingsButton() end)
	pg:Dropdown("Corner: ",
		function()
			local list = {}
			for _, corner in ipairs(GATHER_CORNERS) do list[#list + 1] = { key = corner, text = GATHER_CORNER_NAME[corner] } end
			return list
		end,
		function() return DB.settingsButtonCorner end,
		function(key) DB.settingsButtonCorner = key; ApplySettingsButton() end)
	pg:Slider("Settings button: in from the side", -100, 400, 1, "%d",
		function() return DB.settingsButtonX end,
		function(v) DB.settingsButtonX = v; ApplySettingsButton() end)
	pg:Slider("Settings button: in from the top / bottom", -100, 400, 1, "%d",
		function() return DB.settingsButtonY end,
		function(v) DB.settingsButtonY = v; ApplySettingsButton() end)
end

local function AddBagBarOptions(pg)
	pg:Header("Bag bar")
	pg:Slider("Size (times the Edit Mode size)", 0.5, 2.5, 0.05, "%.2f",
		function() return DB.bagBarScale end,
		function(v) DB.bagBarScale = math.max(0.1, v); ApplyBagBar() end, true)
	pg:Note("Multiplies the bag bar's Edit Mode size (its Size slider there keeps working; this goes on top, so the two together give the real size). 1 leaves it as Edit Mode has it. The box takes any value, even outside the slider.")
end

-- General: everything that doesn't belong to another addon.
local function BuildGeneralPage(canvas)
	local pg = NewPage(canvas, "MapMirrorOptionsScrollGeneral")

	pg:Header("Window")
	pg:Slider("Scale", 0.3, 3.0, 0.05, "%.2f",
		function() return DB.scale end,
		function(v) DB.scale = v; ApplyScale() end)
	pg:Slider("Maximum zoom (times the game's own limit)", ZOOM_MIN, ZOOM_MAX, 0.25, "%.2f",
		function() return DB.maxZoom end,
		function(v) DB.maxZoom = v; ApplyZoom() end, true)
	pg:Note("1 is the zoom the game allows. Higher lets the mouse wheel zoom further in. The box takes any value, even above the slider's end.")
	pg:Check("Prepare the main map once after login",
		function() return DB.primeMainMap end,
		function(v) DB.primeMainMap = v end)
	pg:Note("Pins on the mirror (quest markers, other addons' icons) can have no hover text until the main world map has been opened once. This opens it unseen for a moment a few seconds after login, out of combat, and closes it again. It can play the map-open sound once and, with heavy map addons, give a one-time 'script ran too long' warning. /mapmirror prime does it now.")
	pg:Slider("Margin around the map (% of the map)", 0, 100, 1, "%d",
		function() return DB.mapMargin end,
		function(v) DB.mapMargin = math.max(0, v); Ext.ApplyMargin() end)
	pg:Note("How far past each edge of the map you can move it, so the edge can be brought away from the border of the window. 0 turns it off. The box takes any number. Keep me centered (and the center button) widen it to at least 50% so you can be centered even at the map's edge.")
	pg:Check("Background behind the margin",
		function() return DB.marginBg ~= false end,
		function(v) DB.marginBg = v; Ext.ApplyMarginBg() end)
	pg:Color("Background colour",
		function() return DB.marginBgR, DB.marginBgG, DB.marginBgB end,
		function(r, g, b) DB.marginBgR, DB.marginBgG, DB.marginBgB = r, g, b; Ext.ApplyMarginBg() end)
	pg:Slider("Background opacity", 0, 1, 0.05, "%.2f",
		function() return DB.marginBgAlpha end,
		function(v) DB.marginBgAlpha = math.max(0, math.min(1, v)); Ext.ApplyMarginBg() end)
	pg:Note("The colour of the empty space past the map's edge. 0 opacity shows the game behind it. It fades along with the mirror's Opacity below. /mapmirror bg on|off|<percent>|#rrggbb")
	pg:Slider("Opacity", 0.1, 1.0, 0.05, "%.2f",
		function() return DB.alpha end,
		function(v) DB.alpha = v; ApplyAlpha() end)
	pg:Check("Click-through (mouse passes to the game)",
		function() return DB.clickThrough end,
		function(v) DB.clickThrough = v; ApplyClickThrough() end)
	pg:Check("Keep on screen",
		function() return DB.clamp end,
		function(v) DB.clamp = v; ApplyClamp(); KeepOnScreen() end)

	pg:Header("On the map")
	pg:Sub("Blizzard's own layers")
	pg:Check("Show party / raid members",
		function() return DB.showGroup end,
		function(v) DB.showGroup = v; if Setup() then ApplyGroupMembers() end end)
	pg:Check("Party dots and OpenMap friend dots on top of everything",
		function() return DB.groupOnTop end,
		function(v) DB.groupOnTop = v; if Setup() then ApplyGroupMembers() end end)
	pg:Check("In dungeons, hide my arrow and party dots unless their position is real",
		function() return DB.hideFakePositions end,
		function(v) DB.hideFakePositions = v; UpdatePositionTrust(); if Setup() then ApplyGroupMembers() end end)
	pg:Note("Dungeons often have no real map for the game to place you on, so the arrow and dots just sit still. A position counts as real once it has been seen to move as you do; standing still right after zoning shows nothing until you take a step.")
	pg:Check("Work out my position inside dungeons (flight-master trick)",
		function() return DB.dungeonPos end,
		function(v)
			DB.dungeonPos = v
			if not v and _G.MapMirrorLocator then _G.MapMirrorLocator.Stop() end
			UpdatePositionTrust()
		end)
	pg:Note("Inside dungeons the game hides where you are. This points the game's waypoint arrow at faraway flight masters in turn and works your place out from them, so your arrow moves on the mirror. It can read either the distance to them (the way OneForAll's dungeon map does) or where their markers sit on your screen; by default it uses whichever one works (/mapmirror locator method auto | screen | distance). While it runs it borrows the game's waypoint arrow, so a tracked quest or waypoint arrow is paused inside dungeons.")
	pg:Check("Points of interest",
		function() return DB.poi end,
		function(v)
			DB.poi = v
			local map = Setup()
			if map then SyncPOI(map, v); RefreshProviders(map) end
		end)
	pg:Check("Quest markers",
		function() return DB.quests end,
		function(v)
			DB.quests = v
			local map = Setup()
			if map then SyncGroup(map, "quests", v); RefreshProviders(map) end
		end)
	pg:Check("World quests",
		function() return DB.worldQuests end,
		function(v)
			DB.worldQuests = v
			local map = Setup()
			if map then SyncGroup(map, "worldQuests", v); RefreshProviders(map) end
		end)

	pg:Sub("Added by MapMirror")
	pg:Check(ExternalLabel("playerMarker"),
		function() return DB.playerMarker end,
		function(v) DB.playerMarker = v; SyncKey("playerMarker", v) end)
	pg:Check("Dungeon maps (instances)",
		function() return DB.instanceMaps end,
		function(v) DB.instanceMaps = v; FollowPlayer() end)
	pg:Check("Caves and mines: show the place's own map when I'm inside",
		function() return DB.caveMaps end,
		function(v) DB.caveMaps = v; wipe(Ext.caveCache); FollowPlayer() end)

	pg:Header("Flight masters")
	pg:Slider("Flight master icon size", 0.3, 4, 0.05, "%.2f",
		function() return DB.lmFlightSize end,
		function(v) DB.lmFlightSize = math.max(0.1, v); Ext.ApplyFlightSize() end, true)
	pg:Note("Sizes every flight master icon on the mirror, whoever draws it: the game's own, OneForAll's landmarks and the icons other addons (Questie, HandyNotes ...) put there. Switching OneForAll's landmarks on or off is on the OneForAll page.")

	AddRouteOptions(pg)
	AddGatherOptions(pg)
	AddButtonOptions(pg)
	AddBagBarOptions(pg)

	pg:Done()
end

-- Sources: every "who supplies this?" choice in one place.
local function BuildSourcesPage(canvas)
	local pg = NewPage(canvas, "MapMirrorOptionsScrollSources")
	pg:Header("Addons MapMirror found")
	pg:Note("The addons MapMirror knows how to work with. Each one that is loaded has its own page here with a tick for using its icons.")
	local found, missing = {}, {}
	for _, a in ipairs(Ext.SUPPORTED) do
		if a.detect() then found[#found + 1] = a else missing[#missing + 1] = a.name end
	end
	pg:Raw(math.max(1, #found + 1) * 16 + 6, function(parent, y)
		local line = 0
		local function put(text, template)
			local fs = parent:CreateFontString(nil, "OVERLAY", template or "GameFontHighlightSmall")
			fs:SetPoint("TOPLEFT", 20, y - line * 16)
			fs:SetWidth(PAGE_WIDTH - 50)
			fs:SetJustifyH("LEFT")
			fs:SetText(text)
			line = line + 1
		end
		put("|cff40ff40Blizzard's own map icons|r  (always there)")
		for _, a in ipairs(found) do put("|cff40ff40" .. a.name .. "|r  (" .. a.what .. ")") end
	end)
	if #missing > 0 then pg:Note("Not loaded: " .. table.concat(missing, ", ") .. ". OneForAll's landmarks need no addon (their data is built in).") end

	pg:Header("Order of precedence")
	pg:Note("When two sources draw the same icon at the same place (a flight master, a dungeon or raid entrance, an herb or ore node) the source higher in this list keeps its icon and the lower one's is hidden. Icons from the same source never hide each other, and icons nobody else draws are never hidden. Use Up and Down to move a source.")
	pg:Raw(#Ext.PREC_DEFAULT * 26 + 6, function(parent, y)
		local rows = {}
		local function loadedOf(id)
			if id == "blizzard" or id == "oneforall" or id == "other" then return true end
			local want = ({ naowh = "Naowh Forever", questie = "Questie", handynotes = "HandyNotes", gathermate = "GatherMate2" })[id]
			for _, a in ipairs(Ext.SUPPORTED) do if a.name == want then return a.detect() end end
			return false
		end
		local function refresh()
			local list = Ext.PrecedenceList()
			for i, id in ipairs(list) do
				local r = rows[i]
				r.id = id
				r.text:SetText(i .. ".  " .. Ext.SOURCE_LABEL[id] .. (loadedOf(id) and "" or "   |cff808080(not loaded)|r"))
				r.up:SetEnabled(i > 1)
				r.down:SetEnabled(i < #list)
			end
		end
		local function move(i, delta)
			local list = Ext.PrecedenceList()
			local j = i + delta
			if j < 1 or j > #list then return end
			list[i], list[j] = list[j], list[i]
			DB.precedence = list
			refresh()
			Ext.PrecedenceSoon()
		end
		for i = 1, #Ext.PREC_DEFAULT do
			local r = {}
			r.text = parent:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
			r.text:SetPoint("TOPLEFT", 20, y - (i - 1) * 26 - 4)
			r.up = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
			r.up:SetSize(52, 22); r.up:SetPoint("TOPLEFT", 380, y - (i - 1) * 26); r.up:SetText("Up")
			r.up:SetScript("OnClick", function() move(i, -1) end)
			r.down = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
			r.down:SetSize(52, 22); r.down:SetPoint("TOPLEFT", 436, y - (i - 1) * 26); r.down:SetText("Down")
			r.down:SetScript("OnClick", function() move(i, 1) end)
			rows[i] = r
		end
		refresh()
		controlRefreshers[#controlRefreshers + 1] = refresh
	end)
	pg:Button("Reset to the default order", function()
		DB.precedence = {}
		for _, f in ipairs(controlRefreshers) do pcall(f) end
		Ext.PrecedenceSoon()
	end)

	pg:Header("Where the pictures come from")
	pg:Note("Where each kind of picture or icon comes from. Automatic picks the best one that is loaded; the current pick is shown in brackets.")

	pg:Header("Unexplored areas")
	pg:Dropdown("Drawn by: ",
		function()
			local list = {}
			for _, src in ipairs(AvailableFogSources()) do list[#list + 1] = { key = src.key, text = src.label } end
			return list
		end,
		function() return DB.fogSource end,
		function(key) SetFogSource(key) end)
	pg:Note("What can draw the unexplored areas: Veilmap, OpenMap, Naowh Forever, Questie, MapMirror's own dimming, or nothing.")

	pg:Header("Gather icons")
	pg:Note("Herb and vein icons from Naowh's Glimmer (the ones it puts on the minimap) or from GatherMate2's saved nodes. Only the data is used; the switches for them are on the General page.")
	local SOURCE_NAME = { auto = "Automatic", naowh = "Naowh Forever", gathermate = "GatherMate2" }
	pg:Dropdown("Source: ",
		function()
			return { { key = "auto", text = SOURCE_NAME.auto }, { key = "naowh", text = SOURCE_NAME.naowh },
				{ key = "gathermate", text = SOURCE_NAME.gathermate } }
		end,
		function() return DB.gatherSource or "auto" end,
		function(key)
			DB.gatherSource = key
			MarkGatherDirty(); ApplyGatherButtons(); MarkHBDDirty()
		end,
		function(key)
			local b = Ext.GatherBackend()
			return (b and key == "auto") and (" (" .. SOURCE_NAME[b] .. ")") or ""
		end)

	pg:Header("OpenMap / OpenMapPlus")
	pg:Note("Which addon supplies the unexplored-area pictures, the dungeon floors and the boss places. Automatic takes OpenMapPlus when it is loaded and OpenMap otherwise.")
	pg:Dropdown("Use: ",
		function()
			return { { key = "auto", text = "Automatic" }, { key = "openmapplus", text = "OpenMapPlus" }, { key = "openmap", text = "OpenMap" } }
		end,
		function() return DB.openMapSource or "auto" end,
		function(key)
			local OM = _G.MapMirrorOpenMap
			if OM and OM.SetSource then OM.SetSource(key) else DB.openMapSource = key end
			local map = Setup()
			if map then SyncOpenMap(map); RefreshProviders(map) end
		end,
		function(key)
			local OM = _G.MapMirrorOpenMap
			local using = OM and OM.SourceLabel and OM.SourceLabel()
			return (using and key == "auto") and (" (" .. using .. ")") or ""
		end)

	pg:Header("Dungeon maps")
	pg:Note("Where the dungeon pictures come from. Automatic uses the best one there is: OpenMap / OpenMapPlus, then Dungeon Journal where those have no bosses, then the game's own map. The others use only the one you pick; if it has nothing for a dungeon, the game's own map shows. \"Game's own map\" draws nothing over it.")
	pg:Dropdown("Dungeon maps from: ",
		function()
			return { { key = "auto", text = "Automatic" }, { key = "openmapplus", text = "OpenMapPlus" }, { key = "openmap", text = "OpenMap" },
				{ key = "dj", text = "Dungeon Journal" }, { key = "client", text = "Game's own map" } }
		end,
		function()
			local OM = _G.MapMirrorOpenMap
			return OM and OM.DungeonSourceMode and OM.DungeonSourceMode() or DB.dungeonMapSource or "auto"
		end,
		function(key)
			local OM = _G.MapMirrorOpenMap
			if not (OM and OM.SetDungeonSource) then return end
			OM.SetDungeonSource(key)
			local map = Setup()
			if map then SyncOpenMap(map); RefreshProviders(map) end
		end,
		function(key)
			local OM = _G.MapMirrorOpenMap
			if key ~= "auto" or not (OM and OM.shown and OM.shown.source) then return "" end
			local now = OM.shown.source == "dj" and "Dungeon Journal" or (OM.SourceLabel and OM.SourceLabel()) or "OpenMap"
			return " (now " .. now .. ")"
		end)

	pg:Done()
end

-- Herb and ore rows of a pin list; `source` is "naowh" or "gathermate" (they have a style of their own each: the source that
-- draws the icons decides which one is used). The two switches are the ones on the General page.
function Ext.GatherRows(api, source, heading)
	api.Head(heading)
	for _, kind in ipairs({ "herb", "ore" }) do
		api.Row({
			key = "gather:" .. source .. ":" .. kind,
			label = kind == "herb" and "Herbs" or "Ore veins",
			tex = SpellIcon(Ext.GATHER_BUTTON_SPELL_IDS[kind]) or Ext.GATHER_BUTTON_FALLBACK_ICONS[kind],
			on = function() return (kind == "herb" and DB.gatherHerbs or kind == "ore" and DB.gatherOre) and true or false end,
			setOn = function(v)
				if kind == "herb" then DB.gatherHerbs = v else DB.gatherOre = v end
				MarkGatherDirty(); ApplyGatherButtons()
			end,
		})
	end
end

-- Naowh Forever: what is specific to it.
local function BuildNaowhPage(canvas)
	local pg = NewPage(canvas, "MapMirrorOptionsScrollNaowh")
	if not (RouteSource() or GatherSource()) then
		pg:Note("Naowh Forever isn't loaded, so nothing on this page does anything yet.")
	end
	pg:Header("Naowh Forever")
	pg:Note("MapMirror can draw Naowh's Journeys route and the herb and vein icons from its Glimmer. Below, every icon has its own tick, size and opacity. The master switches for the route line and the gather icons, and the buttons on the mirror, are on the General page; where the gather data comes from is on the Sources page.")
	pg:Check("Use Naowh Forever's icons (route line, herbs, ore, anything else of Naowh's)",
		function() return not DB.hiddenOwners._naowh end,
		function(v)
			DB.hiddenOwners._naowh = (not v) or nil
			DB.route = v
			SyncKey("route", v)
			SetGatherMaster(v)
			Ext.RefreshSoon("addonIcons")
		end)
	pg:Check("Colour gather icons by skill-up chance",
		function() return DB.gatherSkillColors end,
		function(v) DB.gatherSkillColors = v; MarkGatherDirty() end)
	pg:PinList("Naowh Forever pins", function(api)
		Ext.GatherRows(api, "naowh", "Gather icons (Glimmer)")
		api.Head("Route line (Journeys)")
		api.Row({
			key = "naowh:route", label = "Dotted route to your waypoint", tex = "Interface\\Icons\\INV_Misc_Map_01",
			on = function() return DB.route and true or false end,
			setOn = function(v) DB.route = v; SyncKey("route", v) end,
			size = { min = 0.5, max = 3, get = function() return DB.routeSize end,
				set = function(v) DB.routeSize = math.max(0.1, v); Ext.RefreshRoute() end,
				reset = function() DB.routeSize = DEFAULTS.routeSize; Ext.RefreshRoute() end },
		})
		api.Kinds(function(owner) return owner:lower():find("naowh", 1, true) ~= nil end,
			"Naowh Forever has drawn no other icons on the map yet. (Its gather icons and route line are above.)")
	end)
	pg:Done()
end

-- Questie: its icons, each kind with its own tick, size and opacity.
function Ext.BuildQuestiePage(canvas)
	local pg = NewPage(canvas, "MapMirrorOptionsScrollQuestie")
	if not (type(_G.QuestieLoader) == "table" or AddonOn("Questie")) then
		pg:Note("Questie isn't loaded, so nothing on this page does anything yet.")
	end
	pg:Header("Questie")
	pg:Note("Questie draws its quest givers, turn-ins, objectives and town services (mailbox, inn, flight masters ...) through HereBeDragons, and MapMirror copies each one onto the mirror. Kinds appear below once the mirror has drawn them: open it on a zone with Questie icons, then press Refresh list. The switch for copying other addons' icons at all (\"Addon icons\") is on the Other addons page.")
	pg:Check("Use Questie's icons (also its dungeon and raid doors)",
		function() return not DB.hiddenOwners.Questie end,
		function(v)
			DB.hiddenOwners.Questie = (not v) or nil
			if MapMirrorEntrancesReset then MapMirrorEntrancesReset() end
			Ext.RefreshSoon("addonIcons"); Ext.RefreshSoon("entrances")
		end)
	pg:PinList("Questie icons", function(api)
		api.Kinds(function(owner) return owner:lower():find("questie", 1, true) ~= nil end)
	end, { flightReset = true })
	pg:Done()
end

-- Blizzard's own icons (the Points of interest layers) and the entrances MapMirror adds: each kind with its own tick, size and opacity.
Ext.BZ_KINDS = {
	{ key = "area",    label = "Town and zone icons (inn, mailbox ...)", tex = "Interface\\Minimap\\Tracking\\Innkeeper" },
	{ key = "event",   label = "Event icons",             tex = "Interface\\Icons\\INV_Misc_Map_01" },
	{ key = "gossip",  label = "Gossip icons",            tex = "Interface\\GossipFrame\\GossipGossipIcon" },
	{ key = "flight",  label = "Flight points",           tex = "Interface\\Minimap\\Tracking\\FlightMaster" },
	{ key = "tamer",   label = "Pet tamers",              tex = "Interface\\Icons\\INV_Pet_BattlePetTraining" },
	{ key = "dungeon", label = "Dungeon / raid entrances (the game's)", atlas = "Dungeon", tex = "Interface\\AddOns\\MapMirror\\Art\\entrance_dungeon" },
	{ key = "delve",   label = "Delve entrances",         atlas = "delves-regular", tex = "Interface\\Icons\\INV_Misc_Map_01" },
	{ key = "dig",     label = "Dig sites",               tex = "Interface\\Icons\\INV_Misc_Shovel_01" },
}

function Ext.BuildBlizzardPage(canvas)
	local pg = NewPage(canvas, "MapMirrorOptionsScrollBlizzard")
	pg:Header("Blizzard icons")
	pg:Note("The icons the game itself puts on its map (inns, mailboxes, flight points, gossip, pet tamers, dungeon and Delve entrances, dig sites ...) and the dungeon / raid entrances MapMirror adds when the game has none. Every kind has its own tick, size and opacity. Size and opacity reach the game's pins from outside, so a pin the game redraws resets for a moment before MapMirror applies them again.")
	pg:Check("Use Blizzard's icons (all the game's icons below)",
		function() return DB.poi end,
		function(v)
			DB.poi = v
			local map = Setup()
			if map then SyncPOI(map, v); RefreshProviders(map) end
		end)
	pg:Check(ExternalLabel("entrances", "Dungeon and raid entrances from MapMirror"),
		function() return DB.entrances end,
		function(v) DB.entrances = v; SyncKey("entrances", v) end)
	pg:Note("Entrances come from the game's own list when it has one (then Blizzard's entrance layer below draws them), else from Questie's database, else from EntranceData.lua. /mapmirror entrances says which has what for the map on the mirror.")
	local function Look(k)
		if k.atlas and C_Texture and C_Texture.GetAtlasInfo and C_Texture.GetAtlasInfo(k.atlas) then return k.atlas, nil end
		return nil, k.tex
	end
	pg:PinList("Blizzard and entrance icons", function(api)
		api.Head("Added by MapMirror")
		for _, e in ipairs({
			{ style = "dungeon", label = "Dungeon entrances", tex = "Interface\\AddOns\\MapMirror\\Art\\entrance_dungeon", atlas = "Dungeon" },
			{ style = "raid",    label = "Raid entrances",    tex = "Interface\\AddOns\\MapMirror\\Art\\entrance_raid",    atlas = "Raid" },
		}) do
			local atlas, tex = Look(e)
			api.Row({
				key = "ent:" .. e.style, label = e.label, atlas = atlas, tex = tex,
				on = function() return not DB.hiddenEntrances[e.style] end,
				setOn = function(v) DB.hiddenEntrances[e.style] = (not v) or nil; Ext.RefreshSoon("entrances") end,
			})
		end
		api.Head("The game's own")
		for _, k in ipairs(Ext.BZ_KINDS) do
			local atlas, tex = Look(k)
			api.Row({
				key = "bz:" .. k.key, label = k.label, atlas = atlas, tex = tex,
				on = function() return not DB.hiddenBlizz[k.key] end,
				setOn = function(v)
					DB.hiddenBlizz[k.key] = (not v) or nil
					local map = Setup()
					if map then SyncPOI(map, DB.poi); RefreshProviders(map) end
				end,
			})
		end
		api.Note("Other layers the main map has (beyond these eight) follow the Points of interest switch only.")
	end)
	pg:Done()
end

-- OpenMap: friends and guild dots, its dungeon floors.
local function BuildOpenMapPage(canvas)
	local pg = NewPage(canvas, "MapMirrorOptionsScrollOpenMap")

	if not (AddonOn("OpenMap") or AddonOn("OpenMapPlus")) then
		pg:Note("Neither OpenMap nor OpenMapPlus is loaded, so nothing on this page does anything yet.")
	end

	pg:Note("Friends and guild members who share their place through OpenMap (they need its sharing on) and the boss markers on dungeon floors each have a tick, a size and an opacity of their own at the bottom of this page. OpenMapPlus doesn't share places, so the people dots only show players who use the original OpenMap, whichever source is chosen on the Sources page.")

	pg:Header("Dungeons")
	pg:Check(ExternalLabel("openMapDungeons", "OpenMap / OpenMapPlus dungeon floors"),
		function() return DB.openMapDungeons end,
		function(v) DB.openMapDungeons = v; SyncKey("openMapDungeons", v) end)
	pg:Check("Dungeon Journal's map and bosses where OpenMap / OpenMapPlus has no bosses",
		function() return DB.djDungeons end,
		function(v) DB.djDungeons = v; SyncKey("openMapDungeons", DB.openMapDungeons) end)

	pg:Note("Which addon supplies the pictures, and where dungeon maps come from, is on the Sources page.")

	pg:PinList("OpenMap pins", function(api)
		api.Head("People")
		api.Row({
			key = "om:friends", label = "Friends", atlas = "WhiteCircle-RaidBlips",
			on = function() return DB.openMapFriends and true or false end,
			setOn = function(v) DB.openMapFriends = v; SyncKey("openMapPeople", DB.openMapFriends or DB.openMapGuild) end,
		})
		api.Row({
			key = "om:guild", label = "Guild members", atlas = "WhiteCircle-RaidBlips",
			on = function() return DB.openMapGuild and true or false end,
			setOn = function(v) DB.openMapGuild = v; SyncKey("openMapPeople", DB.openMapFriends or DB.openMapGuild) end,
		})
		api.Head("Dungeons")
		api.Row({
			key = "om:boss", label = "Boss markers on dungeon floors", atlas = "DungeonSkull",
			on = function() return DB.openMapBosses and true or false end,
			setOn = function(v) DB.openMapBosses = v; SyncKey("openMapDungeons", DB.openMapDungeons) end,
			size = { min = 0.3, max = 4, get = function() return DB.bossSize end,
				set = function(v) DB.bossSize = math.max(0.1, v); Ext.RestyleSoon("om:boss") end,
				reset = function() DB.bossSize = DEFAULTS.bossSize; Ext.RestyleSoon("om:boss") end },
		})
	end)
	pg:Done()
end

-- OneForAll: its landmarks.
local function BuildOneForAllPage(canvas)
	local pg = NewPage(canvas, "MapMirrorOptionsScrollOneForAll")
	pg:Header("OneForAll landmarks")
	pg:Check(ExternalLabel("landmarks", "Use OneForAll's icons (its landmarks)"),
		function() return DB.landmarks end,
		function(v) DB.landmarks = v; SyncKey("landmarks", v) end)
	pg:Note("Flight masters, ships and zeppelins, the Deeprun Tram and zone crossings, from OneForAll's data (OneForAll draws them on the main map itself, where no other addon can read them). Works without OneForAll installed.")
	pg:Note("Each kind below has its own tick, size and opacity. Flight masters also follow the flight master size on the General page.")
	local ART = "Interface\\AddOns\\MapMirror\\Art\\"
	local LANDMARKS = {
		{ "flight",     "Flight masters",          "Interface\\Minimap\\Tracking\\FlightMaster" },
		{ "zeppelin",   "Zeppelins",               ART .. "landmark_zeppelin" },
		{ "ship",       "Ships",                   ART .. "landmark_ship" },
		{ "tram",       "Deeprun Tram",            ART .. "landmark_tram" },
		{ "transition", "Zone crossings",          ART .. "landmark_transition" },
	}
	pg:PinList("OneForAll pins", function(api)
		for _, item in ipairs(LANDMARKS) do
			local style = item[1]
			api.Row({
				key = "lm:" .. style, label = item[2], tex = item[3],
				on = function() return not DB.hiddenLandmarks[style] end,
				setOn = function(v) DB.hiddenLandmarks[style] = (not v) or nil; Ext.RefreshSoon("landmarks") end,
			})
		end
	end)
	pg:Done()
end

-- Veilmap.
local function BuildVeilmapPage(canvas)
	local pg = NewPage(canvas, "MapMirrorOptionsScrollVeilmap")
	if type(_G.Veilmap) ~= "table" then
		pg:Note("Veilmap isn't loaded, so nothing on this page does anything yet.")
	end
	pg:Header("Main map (Veilmap)")
	pg:Check("Stop it re-centering the main map",
		function() return DB.keepMainMap end,
		function(v)
			DB.keepMainMap = v
			if not ApplyMainMapFree() and v then Print("Veilmap isn't loaded; nothing to stop") end
		end)
	pg:Note("Using Veilmap to draw the unexplored areas on the mirror is chosen on the Sources page.")
	pg:Done()
end

-- GatherMate2.
local function BuildGatherMatePage(canvas)
	local pg = NewPage(canvas, "MapMirrorOptionsScrollGatherMate")
	if not Ext.GatherMateSource() then
		pg:Note("GatherMate2 isn't loaded, so nothing on this page does anything yet.")
	end
	pg:Header("GatherMate2")
	pg:Note("Its saved herb and vein nodes can feed the gather icons: pick GatherMate2 (or Automatic, when Naowh isn't loaded) on the Sources page. Each kind of icon below has its own tick, size and opacity. The herb and ore ticks are the same two switches as on the Naowh Forever page and the General page.")
	pg:Check("Use GatherMate2's icons",
		function() return not DB.hiddenOwners.GatherMate2 end,
		function(v) DB.hiddenOwners.GatherMate2 = (not v) or nil; Ext.RefreshSoon("addonIcons") end)
	pg:PinList("GatherMate2 pins", function(api)
		Ext.GatherRows(api, "gathermate", "Herbs and ore (saved nodes, when GatherMate2 is the gather source)")
		api.Kinds(function(owner) return owner:lower():find("gathermate", 1, true) ~= nil end,
			"No other GatherMate2 icons seen yet (fishing, gas, treasure ...). Open the mirror on a zone that has some, then press Refresh list.")
	end, { flightReset = false })
	pg:Done()
end

local function BuildOtherPage(canvas)
	local pg = NewPage(canvas, "MapMirrorOptionsScrollOther")

	pg:Header("TomTom")
	pg:Check(ExternalLabel("tomTom", "Use TomTom's icons (waypoints)"),
		function() return DB.tomTom end,
		function(v) DB.tomTom = v; SyncKey("tomTom", v) end)

	pg:Header("Icons from other addons")
	pg:Note("Copies of the icons addons draw through HereBeDragons (Routes ...). Clicking a copy does nothing; use the main map for that. Questie, GatherMate2 and Naowh Forever have a page of their own with a tick for using their icons; every other addon that has drawn icons on the mirror gets a tick here. They appear once the mirror has drawn them: open it on a zone, then reopen this page. Below, each kind of icon has its own tick, size and opacity. Tick the box at the right of a kind to size it with the flight master slider on General (kinds named flight or taxi are ticked for you).")
	local owners, n = {}, 0
	for _, t in pairs(Ext.seenTypes) do
		if Ext.OwnerSource(t.owner) == "other" and not owners[t.owner] then owners[t.owner] = true; n = n + 1 end
	end
	local names = {}
	for o in pairs(owners) do names[#names + 1] = o end
	table.sort(names)
	for _, o in ipairs(names) do
		pg:Check("Use " .. o .. "'s icons",
			function() return not DB.hiddenOwners[o] end,
			function(v) DB.hiddenOwners[o] = (not v) or nil; Ext.RefreshSoon("addonIcons") end)
	end
	if n == 0 then pg:Note("No other addon has drawn icons on the mirror yet.") end

	pg:PinList("Icon kinds", function(api)
		api.Kinds(function(owner)
			local o = owner:lower()
			return not (o:find("questie", 1, true) or o:find("gathermate", 1, true) or o:find("naowh", 1, true))
		end)
	end, { flightReset = true })
	pg:Done()
end

-- HandyNotes: the switch and its plugins.
local function BuildHandyNotesPage(canvas)
	local pg = NewPage(canvas, "MapMirrorOptionsScrollHandyNotes")
	if not (type(_G.HandyNotes) == "table") then
		pg:Note("HandyNotes isn't loaded, so nothing on this page does anything yet.")
	end
	pg:Header("HandyNotes")
	pg:Check(ExternalLabel("handyNotes", "Use HandyNotes' icons"),
		function() return DB.handyNotes end,
		function(v) DB.handyNotes = v; SyncKey("handyNotes", v) end)
	pg:Note("Every HandyNotes plugin has a tick, a size and an opacity of its own. They are applied to the plugin's pins on the mirror only; the main map is left as it is. A pin's size and opacity are multiplied by what the plugin itself sets.")
	pg:PinList("Plugins", function(api) api.Plugins() end)
	pg:Done()
end

-- Opens the colour picker on `current` (r, g, b) and reports every change to onChange(r, g, b).
local function PickColor(current, onChange)
	local r, g, b = current[1], current[2], current[3]
	local function changed()
		onChange(ColorPickerFrame:GetColorRGB())
	end
	local function cancelled()
		onChange(r, g, b)
	end
	if ColorPickerFrame.SetupColorPickerAndShow then
		ColorPickerFrame:SetupColorPickerAndShow({
			r = r, g = g, b = b, hasOpacity = false,
			swatchFunc = changed, cancelFunc = cancelled,
		})
	else
		ColorPickerFrame.func, ColorPickerFrame.cancelFunc = changed, cancelled
		ColorPickerFrame.hasOpacity = false
		ColorPickerFrame.previousValues = { r, g, b }
		ColorPickerFrame:SetColorRGB(r, g, b)
		ColorPickerFrame:Show()
	end
end

Ext.PickColor = PickColor   -- (the options pages are built above this, so they reach it through Ext)

-- The top page: where to find what.
local function BuildHomePage(canvas)
	local pg = NewPage(canvas, "MapMirrorOptionsScrollHome")
	local version = (C_AddOns and C_AddOns.GetAddOnMetadata or GetAddOnMetadata)("MapMirror", "Version") or "?"
	pg:Header("MapMirror " .. version)
	pg:Note("A second, scalable, fade-able copy of the world map. Pick a page:")
	local rows = {
		{ "General", "general", "Window, zoom, party dots, route line, gather icons, buttons, flight masters, bag bar." },
		{ "Sources", "sources", "Who supplies the fog, gather icons, OpenMap pictures and dungeon maps." },
		{ "Naowh Forever", "naowh", "Its gather icons, route line and icons: each with a tick, size and opacity." },
		{ "Questie", "questie", "Every kind of Questie icon: a tick, a size and an opacity each." },
		{ "OpenMap / OpenMapPlus", "openmap", "Friends, guild and boss markers (tick, size, opacity); dungeon floors." },
		{ "OneForAll", "oneforall", "Its landmarks (flight masters, ships, zeppelins, tram, crossings): tick, size, opacity each." },
		{ "Veilmap", "veilmap", "The main-map re-centering switch." },
		{ "GatherMate2", "gathermate", "Its herb / ore nodes and other icon kinds: tick, size, opacity each." },
		{ "HandyNotes", "handynotes", "Its icons; every plugin with a tick, a size and an opacity." },
		{ "Other addons", "addons", "Other addons' icons (tick, size, opacity each), TomTom." },
		{ "Change log", "changelog", "What changed in each version." },
	}
	for _, row in ipairs(rows) do
		pg:Button(row[1], function() MapMirror_OpenConfig(row[2]) end)
		pg:Note(row[3])
	end
	pg:Done()
end

-- Change log: newest first.
local CHANGELOG = {
	{ "0.31.1", {
		"Fix: Questie icons on the mirror could come out huge and stay huge. Questie sizes its icons from the main map's zoom and MapMirror copied that size; copies are now kept between 14 and 18 pixels at 1.00, and the size slider works from there.",
	}},
	{ "0.31.0", {
		"Dungeon and raid doors: every source is read and merged now. Before, when the game listed even one door for a zone it hid all the others (Hyjal has a dungeon and a raid and only one showed). Doors two sources both draw are sorted out by the order of precedence.",
		"Sources page: new \"Addons MapMirror found\" list and an \"Order of precedence\" list (Up / Down). When two sources draw the same flight master, door or herb / ore node at the same place, the higher one keeps its icon. Blizzard is above Naowh Forever by default.",
		"The single \"Icons from other addons\" switch is gone. Every addon's page has its own \"Use ...'s icons\" tick (Blizzard, Naowh Forever, Questie, HandyNotes, GatherMate2, OneForAll, TomTom, each other addon on the Other addons page). Some icons may now exist twice; that is allowed and the order of precedence hides the copy.",
		"Blizzard flight points: if the game's own flight layer is on and ticked but draws nothing while the game's taxi list has points for the map, MapMirror draws them itself (same tick, size, opacity). /mapmirror entrances says what the game lists.",
	} },
	{ "0.30.0", {
		"New Blizzard icons page: the game's own icons (inns and mailboxes, event icons, gossip, flight points, pet tamers, dungeon and Delve entrances, dig sites) each have a tick, a size and an opacity, like the other pin lists.",
		"Dungeon and raid entrances: where the game has none for the zone, MapMirror draws them from Questie's zone database (read at run time) or from EntranceData.lua. Icons: the game's Dungeon / Raid pictures where the client has them, else two of MapMirror's own. /mapmirror entrances says which source has what.",
		"Caves and mines: when the sub-zone you stand in has a map of its own (a dungeon-type or micro map belonging to the zone), the mirror shows that map. Options > General, or /mapmirror caves (it also reports why a cave is or isn't found).",
	} },
	{ "0.29.1", {
		"Fix: Questie 12.21 keeps its icon list private (it only offers EnumerateRegisteredWorldMapIcons()), so MapMirror found no Questie icons at all, flight masters and town services included. MapMirror reads them through that function now; older Questie / HereBeDragons copies work as before.",
	} },
	{ "0.29.0", {
		"Pin lists: every icon on the Questie, Naowh Forever, OpenMap, OneForAll, GatherMate2, HandyNotes and Other addons pages now has a tick (shown or not), a size slider and an opacity slider of its own, each with a number box. Changes show at once on the open mirror. \"Reset size and opacity\" and \"Show all\" are above each list.",
		"New Questie page: its icon kinds with plain names (Quest available, Quest turn-in, Kill objective ...) and a switch for all of Questie's icons.",
		"OneForAll: flight masters, zeppelins, ships, the tram and zone crossings are separate kinds now (they were three groups). Your old group switches and the shared landmark size are carried over once.",
		"OpenMap: friends, guild and boss markers moved into the list; Naowh Forever: herbs, ore and the route line are in its list (the route also has an opacity now).",
		"The old Icon kinds list on Other addons only lists addons that have no page of their own.",
	} },
	{ "0.28.0", {
		"Flight master size now reaches the addon icons (Questie's and others'): the game gives pictures as file numbers, so each kind on the Icon kinds list has a Flight master size tick of its own (named flight / taxi ones are ticked for you; Reset flight master ticks clears your choices).",
		"The Icon kinds list shows file names instead of numbers where the game can give them.",
	} },
	{ "0.27.1", {
		"Centering: the arrow could sit off center because the view can't pan past the map's edge by more than the margin (10% by default). Keep me centered, and the center button, now allow at least 50% so you are centered wherever you are on the map.",
	} },
	{ "0.27.0", {
		"The icon types list is inline now (no pop-up): Icon kinds on Other addons, GatherMate2's kinds on the GatherMate2 page, plugins on the new HandyNotes page. /mapmirror types opens Other addons.",
		"HandyNotes has a page of its own (its switch and its plugins).",
		"Flight master size: any pin on the mirror whose template or picture says flight / taxi is sized now (HandyNotes plugins' icons included). /mapmirror flight lists every kind of pin on the mirror, with its picture, to find what is drawing a flight master.",
	} },
	{ "0.26.0", {
		"The route line's settings (dot size, spacing, colours, reset) are now on the General page; the pop-up window is gone.",
		"New settings button: a gear on the mirror, top left by default, that opens these settings. Its corner, offsets and size are under General > Settings button.",
	} },
	{ "0.25.0", {
		"Options re-sorted again. General now holds the route line, the gather icons and the buttons on the mirror (they were on the Naowh Forever page).",
		"New Sources page, right after General: every drop-down that picks who supplies something (unexplored areas, gather icons, OpenMap pictures, dungeon maps).",
		"New pages: OneForAll (its landmarks), Veilmap and GatherMate2. Naowh Forever keeps only what is specific to it.",
		"The flight master size now also catches game pins acquired on their own, and /mapmirror flight says what is sizing which icons.",
	} },
	{ "0.24.2", {
		"The options window is wider.",
		"Options re-sorted: General is now its own page, first under MapMirror; Misc (bag bar, Veilmap) moved into it. The MapMirror page itself is a short index.",
		"Change log page added.",
		"The flight master icon size now applies to every flight master icon on the mirror: the game's own, OneForAll's landmarks and addon icons (Questie ...). It moved to General.",
	} },
	{ "0.24.1", {
		"Every option that cycled through choices when clicked is now a drop-down: Unexplored areas, Gather source, Button corner, OpenMap source, Dungeon maps.",
	} },
	{ "0.24.0", {
		"New: Dungeon maps from (OpenMap page): Automatic, OpenMapPlus, OpenMap, Dungeon Journal or the game's own map. /mapmirror openmap maps auto|openmapplus|openmap|dj|client.",
		"New: a flight master icon size of its own, apart from the ship / zeppelin / tram / crossing size.",
	} },
	{ "0.20", {
		"GatherMate2 as a source for the gather icons, a list of icon types to switch on and off (/mapmirror types), and single HandyNotes plugins.",
	} },
	{ "0.18.0", {
		"Boss markers are children of the dungeon floor picture, so they can't hide under it; Dungeon Journal is asked for the current dungeon directly.",
		"Maximum zoom slider (/mapmirror zoom).",
		"A 'center on me' button joins the herb and ore buttons; all hang from one anchor (corner, offsets, size).",
		"Party and raid dots on top of every other pin; OpenMap friend / guild dots just under them.",
		"Bag bar size multiplier (/mapmirror bagscale); the 'stop Veilmap re-centering' switch moved to Misc.",
		"Fake positions are hidden in dungeons where the game has no real map until the position is seen to move with you.",
		"Fixed ADDON_ACTION_BLOCKED (SetPassThroughButtons) from pins acquired in combat, and an error every tick from the position check.",
	} },
}

local function BuildChangeLogPage(canvas)
	local pg = NewPage(canvas, "MapMirrorOptionsScrollChangeLog")
	for _, entry in ipairs(CHANGELOG) do
		pg:Header("Version " .. entry[1])
		for _, line in ipairs(entry[2]) do pg:Note("- " .. line) end
	end
	pg:Note("Older versions: see the README.")
	pg:Done()
end

local OPTION_PAGES = {
	{ key = "home",      name = "MapMirror", build = BuildHomePage },
	{ key = "general",   name = "General", build = BuildGeneralPage, sub = true },
	{ key = "sources",   name = "Sources", build = BuildSourcesPage, sub = true },
	{ key = "naowh",     name = "Naowh Forever", build = BuildNaowhPage, sub = true },
	{ key = "questie",   name = "Questie", build = Ext.BuildQuestiePage, sub = true },
	{ key = "blizzard",  name = "Blizzard icons", build = Ext.BuildBlizzardPage, sub = true },
	{ key = "openmap",   name = "OpenMap / OpenMapPlus", build = BuildOpenMapPage, sub = true },
	{ key = "oneforall", name = "OneForAll", build = BuildOneForAllPage, sub = true },
	{ key = "veilmap",   name = "Veilmap", build = BuildVeilmapPage, sub = true },
	{ key = "gathermate", name = "GatherMate2", build = BuildGatherMatePage, sub = true },
	{ key = "handynotes", name = "HandyNotes", build = BuildHandyNotesPage, sub = true },
	{ key = "addons",    name = "Other addons", build = BuildOtherPage, sub = true },
	{ key = "changelog", name = "Change log", build = BuildChangeLogPage, sub = true },
}
local optionsCanvases, optionsCategories = {}, {}

-- Registers the pages under Options > AddOns: "MapMirror", and the addon pages nested beneath it. Falls back to the
-- old Interface Options (which nests by .parent) on clients without the Settings API.
local function RegisterOptions()
	if optionsCanvases.home then return end
	local useSettings = Settings and Settings.RegisterCanvasLayoutCategory and Settings.RegisterAddOnCategory
	for _, page in ipairs(OPTION_PAGES) do
		local canvas = CreateFrame("Frame", "MapMirrorOptions" .. page.key, UIParent)
		canvas.name = page.name
		canvas:Hide()
		local built = false
		canvas:SetScript("OnShow", function(self)
			if built or not DB then return end
			built = true
			page.build(self)
		end)
		-- the Settings window calls these on a page if it has them; nothing is saved by a button, so nothing to do
		canvas.OnCommit, canvas.OnDefault, canvas.OnRefresh = function() end, function() end, function() end
		canvas.okay, canvas.cancel, canvas.default, canvas.refresh = canvas.OnCommit, canvas.OnCommit, canvas.OnDefault, canvas.OnRefresh
		optionsCanvases[page.key] = canvas

		if useSettings then
			if page.sub and optionsCategories.home and Settings.RegisterCanvasLayoutSubcategory then
				optionsCategories[page.key] = Settings.RegisterCanvasLayoutSubcategory(optionsCategories.home, canvas, page.name)
			else
				optionsCategories[page.key] = Settings.RegisterCanvasLayoutCategory(canvas, page.name)
				if not page.sub then Settings.RegisterAddOnCategory(optionsCategories[page.key]) end
			end
		elseif InterfaceOptions_AddCategory then
			if page.sub then canvas.parent = "MapMirror" end
			InterfaceOptions_AddCategory(canvas)
		end
	end
end

-- page: nil / "general", "naowh", "openmap", "addons", "changelog" or "home"
function MapMirror_OpenConfig(page)
	if not DB then return end
	RegisterOptions()
	if page == "misc" then page = "general" elseif page == "log" or page == "changes" then page = "changelog" end   -- Misc lives on General now
	local key = optionsCanvases[page or ""] and page or "general"
	local category = optionsCategories[key]
	if category and Settings and Settings.OpenToCategory then
		local id = category.GetID and category:GetID() or category.ID
		Settings.OpenToCategory(id)
	elseif InterfaceOptionsFrame_OpenToCategory then
		InterfaceOptionsFrame_OpenToCategory(optionsCanvases[key])   -- the first call only opens the window on some clients
		InterfaceOptionsFrame_OpenToCategory(optionsCanvases[key])
	else
		Print("couldn't find the options window; settings are in /mapmirror (see /mapmirror help)")
	end
end

----------------------------------------------------------------------
-- slash commands
----------------------------------------------------------------------

-- active pins per template, from the canvas's pin pools
local function CountPins(canvas)
	local counts = {}
	if canvas and type(canvas.pinPools) == "table" then
		for template, pool in pairs(canvas.pinPools) do
			local n = pool.GetNumActive and pool:GetNumActive() or 0
			if n > 0 then counts[template] = n end
		end
	end
	return counts
end

local function SortedCounts(counts, skipIn)
	local names = {}
	for template in pairs(counts) do
		if not (skipIn and skipIn[template]) then names[#names + 1] = template end
	end
	table.sort(names)
	local parts = {}
	for _, template in ipairs(names) do
		parts[#parts + 1] = template:gsub("Template$", "") .. " x" .. counts[template]
	end
	return parts
end

-- /mapmirror pins: refresh every provider on its own (so an error is reported instead of
-- swallowed) and compare what the mirror is drawing with the real world map.
local function PrintPins()
	local map = BattlefieldMapFrame
	if not map then
		return Print("the mirror hasn't been opened yet - toggle it once first")
	end

	local candidates = MixinCandidates()
	local errors = 0
	if type(map.dataProviders) == "table" then
		for provider in pairs(map.dataProviders) do
			local refresh = provider.RefreshAllData
			local ok, err = true, nil
			if type(refresh) == "function" then
				ok, err = pcall(refresh, provider)
			end
			if not ok then
				errors = errors + 1
				Print("  ERROR refreshing " .. (IdentifyProvider(provider, candidates) or "a provider") .. ": " .. tostring(err))
			end
		end
	end
	if errors == 0 then
		Print("every provider on the mirror refreshed without an error")
	end

	local mirror = CountPins(map)
	local mapID = map.GetMapID and map:GetMapID()
	Print(("mirror (map %s) is drawing: %s"):format(tostring(mapID), table.concat(SortedCounts(mirror), ", ")))

	local main = _G.WorldMapFrame
	if main and type(main.pinPools) == "table" then
		local mainCounts = CountPins(main)
		local mainOnly = SortedCounts(mainCounts, mirror)
		Print(("main world map (map %s) is drawing %d kinds of pin; %d of them are not on the mirror%s"):format(
			tostring(main.GetMapID and main:GetMapID()), #SortedCounts(mainCounts), #mainOnly,
			#mainOnly > 0 and (": " .. table.concat(mainOnly, ", ")) or ""))
		if not main:IsShown() then
			Print("  (the main map is closed; open it on the same zone first, then run this again)")
		end
	else
		Print("the main world map isn't available to compare with")
	end
end

-- /mapmirror status: is the mirror really where and what we think it is?
local function PrintStatus()
	local map, tab = BattlefieldMapFrame, BattlefieldMapTab
	Print(("setup: %s | the map's own setting (showBattlefieldMinimap): %s"):format(
		ready and "done" or "not yet", tostring(GetCVar and GetCVar("showBattlefieldMinimap"))))
	if not map then
		return Print("Blizzard's secondary map frame isn't loaded yet")
	end
	Print(("map: shown %s, visible %s, alpha %.2f, scale %.2f, size %.0fx%.0f, showing map %s"):format(
		tostring(map:IsShown()), tostring(map.IsVisible and map:IsVisible()), map:GetEffectiveAlpha(), map:GetScale(),
		map:GetWidth(), map:GetHeight(), tostring(map.GetMapID and map:GetMapID())))
	if tab then
		Print(("tab: shown %s, left %s, bottom %s | screen %.0fx%.0f | strata %s"):format(
			tostring(tab:IsShown()), tostring(tab:GetLeft() and math.floor(tab:GetLeft())),
			tostring(tab:GetBottom() and math.floor(tab:GetBottom())), UIParent:GetWidth(), UIParent:GetHeight(),
			tostring(map.GetFrameStrata and map:GetFrameStrata())))
	end
	Print("fog: " .. FogInfo())
	do
		local g, naowh = GatherSource()
		local mapID = map.GetMapID and map:GetMapID()
		local spots = "n/a"
		if g and mapID and not InCombatLockdown() then
			local ok, loaded = pcall(g.Spots.Load)
			if ok and loaded then
				local list = GatherSpots(g, naowh, mapID)
				spots = tostring(list and #list / 3 or 0)
			end
		end
		Print(("gather icons: %s (herbs %s, ore %s), size x%.2f, Naowh data %s, spots on this map: %s"):format(
			DB and DB.gather and "on" or "off", DB and DB.gatherHerbs and "on" or "off", DB and DB.gatherOre and "on" or "off",
			DB and DB.gatherSize or 1, g and "found" or "not loaded", spots))
	end
	if type(_G.MapMirrorOpenMap) == "table" then
		for _, line in ipairs(_G.MapMirrorOpenMap.StatusLines()) do
			Print(line)
		end
	end
	do
		local mapID = map.GetMapID and map:GetMapID()
		Print(("built-in dimming: %s, strength %d%%, explored overlays on this map: %s"):format(
			DB and DB.dim and "on" or "off", (DB and DB.dimStrength or 0.45) * 100 + 0.5,
			tostring(mapID and HasExploredOverlays(mapID))))
	end
	if next(badMaps) then
		local ids = {}
		for id in pairs(badMaps) do ids[#ids + 1] = tostring(id) end
		table.sort(ids)
		Print("maps the client refused to show: " .. table.concat(ids, ", "))
	end
	for _, text in ipairs(lastErrors) do
		Print("  " .. text)
	end
end

-- /mapmirror where: why the mirror shows what it shows in a dungeon / instance
local function PrintWhere()
	local function try(fn, ...)
		local ok, a, b, c, d = pcall(fn, ...)
		if ok then return a, b, c, d end
		return "error: " .. tostring(a)
	end
	local inInstance, instanceType = try(IsInInstance)
	Print(("in instance: %s (%s)"):format(tostring(inInstance), tostring(instanceType)))

	local best = C_Map and try(C_Map.GetBestMapForUnit, "player")
	local displayable = MapUtil and MapUtil.GetDisplayableMapForPlayer and try(MapUtil.GetDisplayableMapForPlayer)
	local mirrorID = BattlefieldMapFrame and BattlefieldMapFrame.GetMapID and BattlefieldMapFrame:GetMapID()
	Print(("best map for you: %s | displayable (has art): %s | the mirror is showing: %s"):format(
		tostring(best), tostring(displayable), tostring(mirrorID)))

	if C_Map and type(best) == "number" then
		local info = try(C_Map.GetMapInfo, best)
		if type(info) == "table" then
			Print(("  map %d is \"%s\", type %s, parent %s, has art: %s"):format(
				best, tostring(info.name), tostring(info.mapType), tostring(info.parentMapID),
				tostring(try(C_Map.MapHasArt, best))))
		end
	end

	if GetInstanceInfo then
		local instanceName, _, _, _, _, _, _, instanceID = GetInstanceInfo()
		if instanceID then
			local found = FindInstanceMap(instanceID, instanceName)
			if found then
				local info = C_Map and try(C_Map.GetMapInfo, found)
				Print(("instance %s (%s) -> dungeon map %s (%s), found by %s; %s"):format(tostring(instanceID),
					tostring(instanceName), tostring(found),
					type(info) == "table" and tostring(info.name) or "?",
					tostring(instanceMapSource[instanceID]),
					DB and DB.instanceMaps and "used when the client has no map for you" or "switched off"))
			else
				Print(("instance %s (%s) -> no dungeon map found for it in the game's map data"):format(
					tostring(instanceID), tostring(instanceName)))
			end
		end
	end

	local target = mirrorID or displayable
	if C_Map and target then
		local pos = try(C_Map.GetPlayerMapPosition, "player", target)
		if type(pos) == "table" then
			local px, py = pos.x, pos.y
			if pos.GetXY then px, py = pos:GetXY() end
			Print(("position the map API gives for map %s: %.1f, %.1f (Blizzard's arrow should show)"):format(
				tostring(target), (px or 0) * 100, (py or 0) * 100))
		else
			Print(("position the map API gives for map %s: none (Blizzard's arrow can't show)"):format(tostring(target)))
			local a, b, _, instanceID = try(UnitPosition, "player")
			Print(("  world position: %s, %s in instance %s"):format(tostring(a), tostring(b), tostring(instanceID)))
			local fx, fy = FallbackPlayerPosition(target)
			if fx then
				Print(("  worked out on this map: %.1f, %.1f (MapMirror's own arrow %s)"):format(
					fx * 100, fy * 100, DB and DB.playerMarker and "is showing" or "is switched off"))
			else
				Print("  couldn't work out a position on this map, so no arrow can be drawn here")
			end
		end
	end
end

-- /mapmirror icons: follow the icons other addons registered through the pipeline to see where
-- they drop out (wrong map, nothing to draw, outside the map, too small, ...).
local function PrintIcons()
	local map = BattlefieldMapFrame
	if not map then
		return Print("the mirror hasn't been opened yet - toggle it once first")
	end
	local mapID = map:GetMapID()
	local sources = HBDSources()
	local pool = map.pinPools and map.pinPools[HBD_PIN]
	Print(("mirror is on map %s; %d icon source(s); copies drawn right now: %d; addon icons setting: %s; provider on the map: %s"):format(
		tostring(mapID), #sources, pool and pool.GetNumActive and pool:GetNumActive() or 0,
		tostring(DB and DB.addonIcons), tostring(added.addonIcons ~= nil)))
	local seen = {}
	if LibStub and LibStub.libs then
		for name, lib in pairs(LibStub.libs) do
			if type(name) == "string" and (name:find("HereBeDragons", 1, true) or LooksLikePinsLib(lib)) then
				seen[#seen + 1] = name .. (LooksLikePinsLib(lib) and " [icons]" or "")
			end
		end
	end
	if type(_G.QuestieLoader) == "table" and type(_G.QuestieLoader._modules) == "table" then
		local m = _G.QuestieLoader._modules
		seen[#seen + 1] = "Questie module HBDPins" .. (LooksLikePinsLib(m.HBDPins) and " [icons]" or " (not found)")
	end
	table.sort(seen)
	Print("  HereBeDragons-style libraries on this client: " .. (#seen > 0 and table.concat(seen, ", ") or "none"))
	if #sources == 0 then
		Print("  no HereBeDragons icon libraries are loaded, so there is nothing to copy")
		return
	end

	for _, source in ipairs(sources) do
		local total, onMap, drawable, inside, tiny = 0, 0, 0, 0, 0
		local perMap, sample = {}, nil
		for icon, data in SourceIcons(source.lib) do
			total = total + 1
			perMap[data.uiMapID or "none"] = (perMap[data.uiMapID or "none"] or 0) + 1
			if data.uiMapID == mapID then
				onMap = onMap + 1
				if MapMirrorHBDPinMixin.HasDrawableTexture(icon) then
					drawable = drawable + 1
					local x, y = source.hbd:GetZoneCoordinatesFromWorldInstance(data.x, data.y, data.instanceID, mapID)
					if type(x) == "number" and type(y) == "number" and x >= 0 and x <= 1 and y >= 0 and y <= 1 then
						inside = inside + 1
						sample = sample or icon
						local w, h = icon:GetSize()
						if (w or 0) < 8 then tiny = tiny + 1 end
					end
				end
			end
		end

		local top = {}
		for id, n in pairs(perMap) do top[#top + 1] = { id = id, n = n } end
		table.sort(top, function(a, b) return a.n > b.n end)
		local topText = {}
		for i = 1, math.min(4, #top) do topText[#topText + 1] = tostring(top[i].id) .. ": " .. top[i].n end

		Print(("  %s: %d icons registered (most on maps %s)"):format(source.name, total, table.concat(topText, ", ")))
		Print(("    on this map: %d | with something to draw: %d | inside the map: %d | smaller than 8px at the moment: %d"):format(
			onMap, drawable, inside, tiny))
		if sample then
			local w, h = sample:GetSize()
			Print(("    example icon: %.0fx%.0f, scale %.2f, textures: %d"):format(
				w or 0, h or 0, sample.GetScale and sample:GetScale() or 1, select("#", sample:GetRegions())))
		end
	end
end

local function PrintDebug()
	local version, build, _, toc = GetBuildInfo()
	Print(("client %s (build %s), TOC %s"):format(tostring(version), tostring(build), tostring(toc)))
	Print("BattlefieldMapFrame:", BattlefieldMapFrame and "present" or "MISSING",
		"| setup:", ready and "done" or "not yet")
	if DB then
		Print(("scale %.2f, opacity %.2f, click-through %s, group %s, keep on screen %s, POI %s, quests %s, world quests %s, dungeon maps %s, position marker %s, addon icons %s, HandyNotes %s, TomTom %s, route line %s"):format(
			DB.scale, DB.alpha, tostring(DB.clickThrough), tostring(DB.showGroup), tostring(DB.clamp), tostring(DB.poi), tostring(DB.quests), tostring(DB.worldQuests),
			tostring(DB.instanceMaps), tostring(DB.playerMarker), tostring(DB.addonIcons), tostring(DB.handyNotes), tostring(DB.tomTom), tostring(DB.route)))
	end
	local map = BattlefieldMapFrame
	if map and map.groupMembersDataProvider and map.groupMembersDataProvider.GetUnitPinSizesTable then
		local sizes = map.groupMembersDataProvider:GetUnitPinSizesTable()
		Print(("group members: showPlayers=%s, pin sizes player %s / party %s / raid %s, in group: %s"):format(
			tostring(BattlefieldMapOptions and BattlefieldMapOptions.showPlayers),
			tostring(sizes.player), tostring(sizes.party), tostring(sizes.raid), tostring(IsInGroup and IsInGroup())))
	end
	for _, line in ipairs(log) do
		Print("  " .. line)
	end
end

local function PrintHelp()
	Print("/mapmirror (or /mm)     toggle the map (same as the keybind)")
	Print("/mapmirror config       open the settings (Options > AddOns > MapMirror); config naowh|openmap|addons opens that page")
	Print("/mapmirror scale 0.8    set scale (0.3 - 3.0)")
	Print("/mapmirror people        who OpenMap friends / guild dots have been heard from, and why each is or isn't drawn")
	Print("/mapmirror position      are your arrow and the party dots being shown in a dungeon, and why")
	Print("/mapmirror bagscale 1.5  bag bar size (1 = as the game has it)")
	Print("/mapmirror center       pan the mirror to center on you")
	Print("/mapmirror zoom 3       how far past the game's own limit the map can zoom in (1 or more)")
	Print("/mapmirror opacity 60   set opacity in percent (10 - 100)")
	Print("/mapmirror click on|off click-through")
	Print("/mapmirror poi on|off   points of interest (inns, mailboxes, flight points, ...); each kind has a tick, size and opacity on the Blizzard icons page")
	Print("/mapmirror entrances [on|off]   dungeon and raid entrances on the mirror; says where they came from for this map")
	Print("/mapmirror caves [on|off]   the own map of a cave or mine you stand in; says what it found for your sub-zone")
	Print("/mapmirror clamp on|off keep the map on screen")
	Print("/mapmirror reset        restore defaults")
	Print("/mapmirror group on|off party / raid member dots")
	Print("/mapmirror status       is the mirror shown, where, and did anything fail (include in bug reports)")
	Print("/mapmirror bosses       why bosses are or aren't on the dungeon map (include in bug reports)")
	Print("/mapmirror where        why the mirror shows what it does in a dungeon (include in bug reports)")
	Print("/mapmirror dim on|off|40 built-in dimming of unexplored areas, no addon needed (approximate)")
	Print("/mapmirror fog veilmap|openmap|naowh|questie|dim|off   who draws unexplored areas on the mirror")
	Print("/mapmirror openmap friends|guild|dungeon|bosses|dj on|off   OpenMap's friends/guild dots, dungeon floors and bosses, Dungeon Journal's bosses as a fallback")
	Print("/mapmirror openmap fog on|off   OpenMap's pictures of the unexplored areas (same as /mapmirror fog openmap)")
	Print("/mapmirror openmap source auto|openmap|openmapplus   which map addon supplies fog, dungeon floors and bosses")
	Print("/mapmirror openmap          what OpenMap offers here (for bug reports)")
	Print("/mapmirror fogprobe        what Naowh Forever / Questie expose about unexplored areas (for bug reports)")
	Print("/mapmirror mainmap on|off  stop Veilmap re-centering the main (M) map")
	Print("/mapmirror dungeon on|off the dungeon's own map when the client has none for you")
	Print("/mapmirror marker on|off our own position arrow for maps where Blizzard's has none")
	Print("/mapmirror route on|off the dotted route line to your waypoint (Naowh Forever Journeys)")
	Print("/mapmirror route config dot size, spacing and colours of the route line")
	Print("/mapmirror gather on|off Naowh Forever's herb and vein icons (the minimap ones); gather herbs|ore on|off, gather colours on|off, gather buttons on|off, gather size 1.2")
	Print("/mapmirror types        choose which kinds of addon icons and which HandyNotes plugins the mirror shows")
	Print("/mapmirror flight       what is sizing the flight master icons (for bug reports)")
	Print("/mapmirror landmarks on|off  OneForAll's landmarks (flight masters, ships, zeppelins, tram, zone crossings)")
	Print("/mapmirror gathermate    what the GatherMate2 source sees (for bug reports); the source itself is set under Options > Naowh Forever")
	Print("/mapmirror prime         open and close the main map unseen (what makes pin tooltips work on the mirror); done automatically after login")
	Print("/mapmirror follow on|off|<seconds>  keep the map centered on you; a number sets the wait after you move the map")
	Print("/mapmirror followinfo  say why keep-me-centered did or didn't move the map on its last check")
	Print("/mapmirror margin <percent>  how far past the map's edges you can pan (also prints what the game's pan limits are)")
	Print("/mapmirror bg on|off|<percent>|#rrggbb  the background behind the margin: switch, opacity (percent) or colour")
	Print("/mapmirror boss <size>   size of the dungeon boss markers")
	Print("/mapmirror locator    what the dungeon-position locator sees (on / off switches it; method auto|screen|distance)")
	Print("/mapmirror icons        why Questie / addon icons are or aren't on the mirror (for bug reports)")
	Print("/mapmirror pins         compare what the mirror draws with the main map (for bug reports)")
	Print("/mapmirror debug        show what was added/skipped (include this in bug reports)")
end

SLASH_MAPMIRROR1 = "/mapmirror"
SLASH_MAPMIRROR2 = "/mmap"
SLASH_MAPMIRROR3 = "/mm"
SlashCmdList["MAPMIRROR"] = function(msg)
	if not DB then return end
	local cmd, rest = (msg or ""):match("^%s*(%S*)%s*(.-)%s*$")
	cmd = cmd:lower()

	if cmd == "" or cmd == "toggle" then
		MapMirror_Toggle()

	elseif cmd == "config" or cmd == "options" then
		MapMirror_OpenConfig((rest ~= "" and rest:lower()) or nil)

	elseif cmd == "scale" then
		local v = tonumber(rest)
		if not v then return Print("usage: /mapmirror scale 0.8") end
		DB.scale = Clamp(v, 0.3, 3.0)
		ApplyScale()
		Print(("scale %.2f"):format(DB.scale))

	elseif cmd == "people" then
		local om = _G.MapMirrorOpenMap
		if not om then return Print("OpenMap link not loaded") end
		for _, line in ipairs(om.PeopleLines()) do Print(line) end

	elseif cmd == "position" then
		local real, why = MapMirrorPositionStatus()
		Print(("positions on the map: %s (%s)"):format(real and "shown" or "hidden", why))

	elseif cmd == "types" then
		MapMirror_OpenConfig("addons")

	elseif cmd == "flight" then
		local map = BattlefieldMapFrame
		Print(("flight master size: %s (General page)"):format(tostring(DB.lmFlightSize)))
		pcall(Ext.ScaleFlightPins)
		if map and type(map.pinPools) == "table" then
			local lines = {}
			for template, pool in pairs(map.pinPools) do
				if pool.EnumerateActive then
					local n, flagged, first = 0, 0, nil
					for pin in pool:EnumerateActive() do
						n = n + 1
						if pin.mmFlight or pin.mmFlightMult then flagged = flagged + 1 end
						first = first or (Ext.PinPictures(pin)[1])
					end
					if n > 0 then lines[#lines + 1] = ("%s: %d shown, %d sized as flight masters, first picture %s"):format(tostring(template), n, flagged, tostring(first)) end
				end
			end
			table.sort(lines)
			for _, line in ipairs(lines) do Print(line) end
		end
		Print("OneForAll landmarks: " .. (DB.landmarks and "on" or "off (Options > OneForAll)") .. ", flight masters " .. (not DB.hiddenLandmarks.flight and "on" or "off"))
	elseif cmd == "landmarks" then
		rest = rest:lower()
		if rest == "on" then DB.landmarks = true
		elseif rest == "off" then DB.landmarks = false
		else DB.landmarks = not DB.landmarks end
		local map = Setup()
		if map then SyncExternal(map, "landmarks", DB.landmarks); RefreshProviders(map) end
		Print("OneForAll landmarks " .. (DB.landmarks and "on" or "off"))

	elseif cmd == "gathermate" then
		-- what the GatherMate2 source sees (English only, for reports)
		local gm = Ext.GatherMateSource()
		Print(("GatherMate2 found: %s; gather source setting '%s', in use: %s"):format(tostring(gm ~= nil), tostring(DB.gatherSource), tostring(Ext.GatherBackend())))
		if gm then
			Print(("DecodeLoc %s, GetNameForNode %s, nodeTextures %s"):format(type(gm.DecodeLoc), type(gm.GetNameForNode), type(gm.nodeTextures)))
			local mapID = BattlefieldMapFrame and BattlefieldMapFrame.GetMapID and BattlefieldMapFrame:GetMapID()
			for kind, info in pairs(Ext.GM_TYPES) do
				local db = _G[info.global]
				local zones, here, sample = 0, 0, nil
				if type(db) == "table" then
					for _ in pairs(db) do zones = zones + 1 end
					local zone = mapID and db[mapID]
					if type(zone) == "table" then
						for coord, id in pairs(zone) do
							here = here + 1
							if not sample then
								local x, y = Ext.GMDecode(gm, coord)
								sample = ("coord %s -> %s, %s (node %s)"):format(tostring(coord), x and ("%.3f"):format(x) or "?", y and ("%.3f"):format(y) or "?", tostring(id))
							end
						end
					end
				end
				Print(("%s: %s present, %d zones, %d on the mirror's map %s%s"):format(kind, info.global, zones, here, tostring(mapID), sample and ("; " .. sample) or ""))
			end
		end

	elseif cmd == "prime" then
		Ext.PrimeMainMap(true)
		Print("opened and closed the main map unseen; hover over a pin on the mirror to see whether its tooltip works now")

	elseif cmd == "follow" then
		rest = rest:lower()
		local n = tonumber(rest)
		if n then DB.followTimeout = math.max(0, n)
		elseif rest == "on" then Ext.SetFollow(true)
		elseif rest == "off" then Ext.SetFollow(false)
		else Ext.SetFollow(not DB.followPlayer) end
		ApplyGatherButtons(); RefreshControls()
		Print(("keep me centered %s (waits %s s after you move the map)"):format(DB.followPlayer and "on" or "off", tostring(DB.followTimeout)))

	elseif cmd == "followinfo" then
		local map = BattlefieldMapFrame
		local c = map and map.ScrollContainer
		local mapID = map and map:GetMapID()
		local x, y
		if mapID then x, y = PlayerPositionOn(mapID) end
		Print(("keep me centered: %s, mirror shown: %s, map %s"):format(tostring(DB.followPlayer), tostring(map and map:IsShown()), tostring(mapID)))
		Print(("your position on it: %s, %s (types %s/%s, hidden: %s)"):format(tostring(x), tostring(y), type(x), type(y), tostring(IsSecret(x))))
		Print(("zoom %s (smallest %s), dragging %s, last input %.0f s ago"):format(tostring(c and c:GetCanvasScale()),
			tostring(c and c.zoomLevels and c.zoomLevels[1] and c.zoomLevels[1].scale), tostring(Ext.dragging), GetTime() - (Ext.lastInput or 0)))
		Print("last follow tick: " .. tostring(Ext.followWhy))

	elseif cmd == "bg" or cmd == "background" then
		local word = rest:lower()
		local hex = word:match("^#(%x%x%x%x%x%x)$")
		local n = tonumber(word)
		if word == "on" then DB.marginBg = true
		elseif word == "off" then DB.marginBg = false
		elseif hex then
			DB.marginBgR = tonumber(hex:sub(1, 2), 16) / 255
			DB.marginBgG = tonumber(hex:sub(3, 4), 16) / 255
			DB.marginBgB = tonumber(hex:sub(5, 6), 16) / 255
			DB.marginBg = true
		elseif n then
			DB.marginBgAlpha = math.max(0, math.min(1, n / 100))
			DB.marginBg = true
		elseif word ~= "" then
			Print("usage: /mapmirror bg on|off|<percent>|#rrggbb")
		end
		Ext.ApplyMarginBg(); RefreshControls()
		Print(("margin background %s, colour #%02x%02x%02x, opacity %d%%"):format(DB.marginBg ~= false and "on" or "off",
			math.floor((DB.marginBgR or 0) * 255 + 0.5), math.floor((DB.marginBgG or 0) * 255 + 0.5), math.floor((DB.marginBgB or 0) * 255 + 0.5),
			math.floor((DB.marginBgAlpha or 0) * 100 + 0.5)))

	elseif cmd == "margin" then
		local n = tonumber(rest)
		if n then
			DB.mapMargin = math.max(0, n)
			Ext.ApplyMargin(); RefreshControls()
		end
		Print(("map margin %s%%"):format(tostring(DB.mapMargin)))
		for _, line in ipairs(Ext.MarginLines()) do Print(line) end

	elseif cmd == "boss" then
		local n = tonumber(rest)
		if n then
			DB.bossSize = math.max(0.1, n)
			local OM = _G.MapMirrorOpenMap
			if OM and OM.shown and OM.shown.pin and MapMirrorLayoutBosses then MapMirrorLayoutBosses(OM.shown.pin) end
			RefreshControls()
		end
		Print(("boss marker size %.2f"):format(DB.bossSize))

	elseif cmd == "locator" then
		rest = rest:lower()
		local wantMethod = rest:match("^method%s+(%a+)")
		if wantMethod then
			if _G.MapMirrorLocator and _G.MapMirrorLocator.SetMethod(wantMethod) then
				Print("dungeon position method: " .. wantMethod)
			else
				Print("usage: /mapmirror locator method auto | screen | distance")
			end
			rest = ""
		end
		if rest == "on" then DB.dungeonPos = true
		elseif rest == "off" then DB.dungeonPos = false
		elseif rest == "toggle" then DB.dungeonPos = not DB.dungeonPos end   -- a bare /mapmirror locator only reports
		if not DB.dungeonPos and _G.MapMirrorLocator then _G.MapMirrorLocator.Stop() end
		Print("dungeon position (flight-master trick) " .. (DB.dungeonPos and "on" or "off") .. ", method " .. tostring(DB.dungeonPosMethod or "auto"))
		if _G.MapMirrorLocator then
			for _, line in ipairs(_G.MapMirrorLocator.Status()) do Print(line) end
			local id = _G.MapMirrorLocator.InstanceID()
			local list = id and Ext.instanceCandidates[id]
			local shown = BattlefieldMapFrame and BattlefieldMapFrame.GetMapID and BattlefieldMapFrame:GetMapID()
			if list then
				local parts = {}
				for _, m in ipairs(list) do
					local mx, my = _G.MapMirrorLocator.MapPosition(m)
					parts[#parts + 1] = ("%d%s"):format(m, mx and (" (%.0f,%.0f)"):format(mx * 100, my * 100) or "")
				end
				Print(("maps of this dungeon with art: %s; the mirror shows %s"):format(#parts > 0 and table.concat(parts, ", ") or "none found", tostring(shown)))
			else
				Print(("maps of this dungeon with art: not looked up yet; the mirror shows %s"):format(tostring(shown)))
			end
			if id then
				local parts = {}
				for _, m in ipairs(Ext.WorldMapsOf(id)) do
					local info = C_Map.GetMapInfo(m)
					local mx, my = _G.MapMirrorLocator.MapPosition(m)
					parts[#parts + 1] = ("%d %s%s%s"):format(m, info and info.name and ("'" .. info.name .. "'") or "?",
						(C_Map.MapHasArt and C_Map.MapHasArt(m)) and "" or " no art", mx and (" (%.0f,%.0f)"):format(mx * 100, my * 100) or "")
				end
				Print(("maps the client has a world area for in this instance: %s"):format(#parts > 0 and table.concat(parts, "; ") or "none"))
				local OM = _G.MapMirrorOpenMap
				local floors = OM and OM.FloorsFor and OM.FloorsFor(id)
				if floors then
					local names = {}
					for i, f in ipairs(floors) do names[#names + 1] = ("%d:%s"):format(i, tostring(f.name or "?")) end
					Print(("picture floors (OpenMap / Dungeon Journal): %s"):format(table.concat(names, ", ")))
					local keys = {}
					for k, v in pairs(floors[1] or {}) do
						if type(v) ~= "table" and type(v) ~= "string" or (type(v) == "string" and #v < 40) then keys[#keys + 1] = k .. "=" .. tostring(v) end
					end
					table.sort(keys)
					Print("first floor fields: " .. table.concat(keys, ", "))
				else
					Print("picture floors: none")
				end
			end
		else
			Print("DungeonLocator.lua is not loaded")
		end

	elseif cmd == "bagscale" then
		local v = tonumber(rest)
		if not v then return Print(("usage: /mapmirror bagscale 1.5   (bag bar size, 1 = the game's; now %.2f)"):format(DB.bagBarScale)) end
		DB.bagBarScale = math.max(0.1, v)
		ApplyBagBar()
		RefreshControls()
		local _, what = BagBarTargets()
		Print(("bag bar size %.2f (%s)"):format(DB.bagBarScale, what))

	elseif cmd == "center" then
		Setup()
		CenterOnPlayer()

	elseif cmd == "zoom" then
		local v = tonumber(rest)
		if not v then return Print(("usage: /mapmirror zoom 3   (%d or more, times the game's own zoom limit; now %.2f)"):format(ZOOM_MIN, DB.maxZoom)) end
		DB.maxZoom = math.max(ZOOM_MIN, v)
		ApplyZoom()
		RefreshControls()
		Print(("maximum zoom %.2fx"):format(DB.maxZoom))

	elseif cmd == "opacity" then
		local v = tonumber(rest)
		if not v then return Print("usage: /mapmirror opacity 60") end
		DB.alpha = Clamp(v / 100, 0.1, 1.0)
		ApplyAlpha()
		Print(("opacity %d%%"):format(DB.alpha * 100 + 0.5))

	elseif cmd == "click" or cmd == "clickthrough" then
		rest = rest:lower()
		if rest == "on" then DB.clickThrough = true
		elseif rest == "off" then DB.clickThrough = false
		else DB.clickThrough = not DB.clickThrough end
		ApplyClickThrough()
		Print("click-through " .. (DB.clickThrough and "on" or "off"))

	elseif cmd == "clamp" then
		rest = rest:lower()
		if rest == "on" then DB.clamp = true
		elseif rest == "off" then DB.clamp = false
		else DB.clamp = not DB.clamp end
		ApplyClamp()
		KeepOnScreen()
		Print("keep on screen " .. (DB.clamp and "on" or "off"))

	elseif cmd == "poi" then
		rest = rest:lower()
		if rest == "on" then DB.poi = true
		elseif rest == "off" then DB.poi = false
		else DB.poi = not DB.poi end
		local map = Setup()
		if map then SyncPOI(map, DB.poi); RefreshProviders(map) end
		Print("points of interest " .. (DB.poi and "on" or "off"))

	elseif cmd == "reset" then
		for k, v in pairs(DEFAULTS) do DB[k] = (type(v) == "table") and {} or v end
		ApplyScale(); ApplyZoom(); Ext.ApplyMargin(); Ext.ApplyMarginBg(); ApplyBagBar(); ApplyAlpha(); ApplyClickThrough(); ApplyClamp(); ApplyGroupMembers(); ApplyFog(); ApplyMainMapFree()
		local map = BattlefieldMapFrame
		if ready and map then
			SyncAll(map)
			ApplyGatherButtons()
			RefreshProviders(map)
		end
		RefreshControls()
		Ext.RestyleSoon()
		Print("settings reset")

	elseif cmd == "debug" then
		PrintDebug()

	elseif cmd == "pins" then
		PrintPins()

	elseif cmd == "icons" then
		PrintIcons()

	elseif cmd == "where" then
		PrintWhere()

	elseif cmd == "status" then
		PrintStatus()

	elseif cmd == "dim" then
		local percent = tonumber(rest)
		if percent then
			DB.dimStrength = Clamp(percent / 100, 0.1, 0.9)
			SetFogSource("dim")
		else
			rest = rest:lower()
			if rest == "off" then SetFogSource("none")
			elseif rest == "on" or DB.fogSource ~= "dim" then SetFogSource("dim")
			else SetFogSource("none") end
		end
		Print(("unexplored areas: %s (dim strength %d%%)"):format(DB.fogSource, DB.dimStrength * 100 + 0.5))

	elseif cmd == "fog" then
		rest = rest:lower()
		local key = rest
		if rest == "on" then key = "veilmap"
		elseif rest == "off" then key = "none"
		elseif rest == "" then key = (DB.fogSource == "none") and "veilmap" or "none" end
		if not FogSourceInfo(key) then
			return Print("usage: /mapmirror fog veilmap|openmap|naowh|questie|dim|off")
		end
		SetFogSource(key)
		Print("unexplored areas: " .. key .. " - " .. FogInfo())

	elseif cmd == "fogprobe" then
		PrintFogProbe()

	elseif cmd == "mainmap" then
		rest = rest:lower()
		if rest == "on" then DB.keepMainMap = true
		elseif rest == "off" then DB.keepMainMap = false
		else DB.keepMainMap = not DB.keepMainMap end
		Print("stop Veilmap re-centering the main map: " .. (DB.keepMainMap and "on" or "off") ..
			(ApplyMainMapFree() and "" or " (Veilmap isn't loaded)"))

	elseif cmd == "bosses" or cmd == "dj" then
		-- what is drawn for the dungeon you're in, and what Dungeon Journal's data looks like (for bug reports)
		local om = _G.MapMirrorOpenMap
		if not om then return Print("OpenMap link not loaded") end
		for _, line in ipairs(om.StatusLines()) do Print(line) end
		for _, line in ipairs(om.DJLines()) do Print(line) end

	elseif cmd == "dungeon" then
		rest = rest:lower()
		if rest == "on" then DB.instanceMaps = true
		elseif rest == "off" then DB.instanceMaps = false
		else DB.instanceMaps = not DB.instanceMaps end
		FollowPlayer()
		Print("dungeon maps " .. (DB.instanceMaps and "on" or "off"))

	elseif cmd == "caves" then
		rest = rest:lower()
		if rest == "on" then DB.caveMaps = true
		elseif rest == "off" then DB.caveMaps = false
		elseif rest == "" or rest == "status" then
			-- (report only)
		else DB.caveMaps = not DB.caveMaps end
		if rest == "on" or rest == "off" then wipe(Ext.caveCache); FollowPlayer() end
		Print("cave maps " .. (DB.caveMaps and "on" or "off"))
		local base = MapUtil and MapUtil.GetDisplayableMapForPlayer and MapUtil.GetDisplayableMapForPlayer()
		local binfo = base and C_Map.GetMapInfo(base)
		Print(("world map for you: %s (%s, type %s); sub-zone '%s', minimap text '%s'; indoors: %s; in an instance: %s"):format(
			tostring(base), binfo and binfo.name or "?", binfo and tostring(binfo.mapType) or "?",
			GetSubZoneText and GetSubZoneText() or "", GetMinimapZoneText and GetMinimapZoneText() or "",
			tostring(IsIndoors and IsIndoors()), tostring(IsInInstance and (IsInInstance()))))
		local idx = Ext.CaveIndex()
		for _, name in ipairs({ GetSubZoneText and GetSubZoneText() or "", GetMinimapZoneText and GetMinimapZoneText() or "" }) do
			local list = idx[NormalizeName(name)]
			if name ~= "" then
				if list then
					for _, e in ipairs(list) do
						local i2 = C_Map.GetMapInfo(e.id)
						Print(("  '%s' -> map %d (%s, type %d, parent %s): art %s, belongs to your map %s"):format(name, e.id, i2 and i2.name or "?", e.mapType,
							tostring(e.parent), tostring(C_Map.MapHasArt and C_Map.MapHasArt(e.id)), tostring(base and Ext.CaveBelongsTo(e, base))))
					end
				else
					Print(("  '%s': no dungeon or micro map of that name"):format(name))
				end
			end
		end
		local chosen, by = nil, nil
		if base then chosen, by = Ext.CaveMapForPlayer(base) end
		Print(chosen and ("showing map %d for '%s'"):format(chosen, tostring(by)) or "no cave map in use here")

	elseif cmd == "entrances" then
		rest = rest:lower()
		if rest == "on" then DB.entrances = true
		elseif rest == "off" then DB.entrances = false
		elseif rest ~= "" and rest ~= "status" then DB.entrances = not DB.entrances end
		if rest == "on" or rest == "off" then
			local map = Setup()
			if map then SyncExternal(map, "entrances", DB.entrances); RefreshProviders(map) end
		end
		local map = BattlefieldMapFrame
		local mapID = map and map.GetMapID and map:GetMapID()
		if mapID and MapMirrorEntranceReport then
			for _, line in ipairs(MapMirrorEntranceReport(mapID)) do Print(line) end
		else
			Print("entrances " .. (DB.entrances and "on" or "off") .. " (open the mirror to see what it has for the map)")
		end

	elseif cmd == "marker" then
		rest = rest:lower()
		if rest == "on" then DB.playerMarker = true
		elseif rest == "off" then DB.playerMarker = false
		else DB.playerMarker = not DB.playerMarker end
		local map = Setup()
		if map then SyncExternal(map, "playerMarker", DB.playerMarker); RefreshProviders(map) end
		Print("position marker " .. (DB.playerMarker and "on" or "off"))

	elseif cmd == "route" and (rest:lower() == "config" or rest:lower() == "options") then
		MapMirror_OpenConfig("general")

	elseif cmd == "route" then
		rest = rest:lower()
		if rest == "on" then DB.route = true
		elseif rest == "off" then DB.route = false
		else DB.route = not DB.route end
		local map = Setup()
		if map then SyncExternal(map, "route", DB.route); RefreshProviders(map) end
		Print("route line " .. (DB.route and "on" or "off") .. (RouteSource() and "" or " (Naowh Forever's Journeys isn't loaded)"))

	elseif cmd == "gather" then
		local word, number = rest:lower():match("^(%S*)%s*(%S*)$")
		if word == "size" then
			local v = tonumber(number)
			if not v then return Print("usage: /mapmirror gather size 1.2   (0.3 - 3.0)") end
			DB.gatherSize = Clamp(v, 0.3, 3.0)
			MarkGatherDirty()
			RefreshControls()
			return Print(("gather icon size %.2f"):format(DB.gatherSize))
		end
		if word == "herbs" or word == "herb" or word == "ore" or word == "ores" then
			local key = (word == "herbs" or word == "herb") and "gatherHerbs" or "gatherOre"
			if number == "on" then DB[key] = true
			elseif number == "off" then DB[key] = false
			else DB[key] = not DB[key] end
			MarkGatherDirty()
			if gatherBar then for _, b in ipairs(gatherBar.buttons) do GatherButtonLook(b) end end
			RefreshControls()
			return Print((key == "gatherHerbs" and "gather herbs " or "gather ore ") .. (DB[key] and "on" or "off"))
		end
		if word == "colors" or word == "colours" then
			if number == "on" then DB.gatherSkillColors = true
			elseif number == "off" then DB.gatherSkillColors = false
			else DB.gatherSkillColors = not DB.gatherSkillColors end
			MarkGatherDirty()
			return Print("gather skill colours " .. (DB.gatherSkillColors and "on" or "off"))
		end
		if word == "buttons" or word == "button" then
			if number == "on" then DB.gatherButtons = true
			elseif number == "off" then DB.gatherButtons = false
			else DB.gatherButtons = not DB.gatherButtons end
			Setup()
			ApplyGatherButtons()
			RefreshControls()
			return Print("gather buttons " .. (DB.gatherButtons and "on" or "off"))
		end
		if word == "on" then DB.gather = true
		elseif word == "off" then DB.gather = false
		else DB.gather = not DB.gather end
		SetGatherMaster(DB.gather)
		RefreshControls()
		Print("gather icons " .. (DB.gather and "on" or "off") .. (GatherSource() and "" or " (Naowh Forever: Quality of Life isn't loaded)"))

	elseif cmd == "openmap" then
		local what, value = rest:lower():match("^(%S*)%s*(%S*)$")
		local keys = { friends = "openMapFriends", friend = "openMapFriends", guild = "openMapGuild",
			dungeon = "openMapDungeons", dungeons = "openMapDungeons", bosses = "openMapBosses", boss = "openMapBosses",
			dj = "djDungeons", journal = "djDungeons" }
		local function flip(key)
			if value == "on" then DB[key] = true
			elseif value == "off" then DB[key] = false
			else DB[key] = not DB[key] end
			return DB[key]
		end
		if what == "source" then
			local wanted = ({ auto = "auto", openmap = "openmap", openmapplus = "openmapplus", plus = "openmapplus", omp = "openmapplus" })[value]
			local OM = _G.MapMirrorOpenMap
			if wanted and OM then
				OM.SetSource(wanted)
				local map = Setup()
				if map then SyncOpenMap(map); RefreshProviders(map) end
				RefreshControls()
			end
			Print("OpenMap source: " .. tostring(DB.openMapSource) .. " (using " .. tostring(OM and OM.SourceLabel and OM.SourceLabel() or "none") .. ")")
		elseif what == "maps" or what == "map" then
			local wanted = ({ auto = "auto", openmap = "openmap", openmapplus = "openmapplus", plus = "openmapplus", omp = "openmapplus",
				dj = "dj", journal = "dj", client = "client", game = "client", blizzard = "client" })[value]
			local OM = _G.MapMirrorOpenMap
			if wanted and OM and OM.SetDungeonSource then
				OM.SetDungeonSource(wanted)
				local map = Setup()
				if map then SyncOpenMap(map); RefreshProviders(map) end
				RefreshControls()
			end
			Print("dungeon maps from: " .. tostring(DB.dungeonMapSource or "auto"))
		elseif what == "fog" then
			local on = value == "on" or (value ~= "off" and DB.fogSource ~= "openmap")
			SetFogSource(on and "openmap" or "none")
			Print("unexplored areas: " .. DB.fogSource .. " - " .. FogInfo())
		elseif keys[what] then
			local key = keys[what]
			local on = flip(key)
			local map = Setup()
			if map then
				if key == "openMapFriends" or key == "openMapGuild" then
					SyncExternal(map, "openMapPeople", DB.openMapFriends or DB.openMapGuild)
				elseif key == "openMapDungeons" or key == "djDungeons" then
					SyncExternal(map, "openMapDungeons", DB.openMapDungeons)
				end
				RefreshProviders(map)
			end
			Print("OpenMap " .. what .. " " .. (on and "on" or "off"))
		else
			if type(_G.MapMirrorOpenMap) == "table" then
				for _, line in ipairs(_G.MapMirrorOpenMap.StatusLines()) do Print(line) end
			end
			Print("usage: /mapmirror openmap friends|guild|dungeon|bosses|dj on|off, /mapmirror openmap fog on|off, /mapmirror openmap source auto|openmap|openmapplus, /mapmirror openmap maps auto|openmapplus|openmap|dj|client")
		end

	elseif cmd == "group" then
		rest = rest:lower()
		if rest == "on" then DB.showGroup = true
		elseif rest == "off" then DB.showGroup = false
		else DB.showGroup = not DB.showGroup end
		if Setup() then ApplyGroupMembers() end
		Print("party / raid members " .. (DB.showGroup and "on" or "off"))

	else
		PrintHelp()
	end
end

----------------------------------------------------------------------
-- events
----------------------------------------------------------------------

local events = CreateFrame("Frame")
events:RegisterEvent("ADDON_LOADED")
events:RegisterEvent("PLAYER_LOGIN")
events:RegisterEvent("DISPLAY_SIZE_CHANGED")
events:RegisterEvent("ZONE_CHANGED_INDOORS")
events:RegisterEvent("ZONE_CHANGED")
events:RegisterEvent("ZONE_CHANGED_NEW_AREA")
events:RegisterEvent("NEW_WMO_CHUNK")
events:RegisterEvent("PLAYER_ENTERING_WORLD")
events:RegisterEvent("UI_SCALE_CHANGED")
events:RegisterEvent("PLAYER_REGEN_ENABLED")          -- a bag bar size asked for in combat
pcall(events.RegisterEvent, events, "EDIT_MODE_LAYOUTS_UPDATED")   -- the game re-sizes the bag bar on a layout change
events:SetScript("OnEvent", function(_, event, arg1)
	if event == "ADDON_LOADED" then
		if arg1 == ADDON_NAME then
			MapMirrorDB = MapMirrorDB or {}
			DB = MapMirrorDB
			if DB.fogSource == nil then   -- settings from before the source selector
				DB.fogSource = DB.dim and "dim" or (DB.fog == false and "none" or "veilmap")
			end
			for k, v in pairs(DEFAULTS) do
				if DB[k] == nil then DB[k] = (type(v) == "table") and {} or v end
				if k == "mapMargin" and DB.btnMigrated == nil then   -- once: the old single herb/ore button switch becomes two
					if DB.gatherButtons == false then DB.btnHerb, DB.btnOre = false, false end
					DB.btnMigrated = true
				end
			end
			-- once: the three landmark group switches and the shared ship / zeppelin / tram / crossing size become
			-- per-kind settings (OneForAll page)
			if not DB.pinStyleMigrated then
				DB.pinStyleMigrated = true
				if DB.lmFlight == false then DB.hiddenLandmarks.flight = true end
				if DB.lmTransport == false then
					DB.hiddenLandmarks.zeppelin, DB.hiddenLandmarks.ship, DB.hiddenLandmarks.tram = true, true, true
				end
				if DB.lmTransitions == false then DB.hiddenLandmarks.transition = true end
				local old = tonumber(DB.landmarkSize)
				if old and math.abs(old - 1) > 0.001 then
					for _, kind in ipairs({ "zeppelin", "ship", "tram", "transition" }) do
						Ext.PinStyleSet("lm:" .. kind, "size", old)
					end
				end
				DB.lmFlight, DB.lmTransport, DB.lmTransitions, DB.landmarkSize = true, true, true, 1.0
			end
			-- 0.31: the one switch for every other addon's icons is gone; each addon has its own tick
			if not DB.addonIconsMigrated then
				DB.addonIconsMigrated = true
				if DB.addonIcons == false then DB.hiddenOwners.Questie, DB.hiddenOwners.GatherMate2 = true, true end
			end
			DB.addonIcons = true
			ApplyMainMapFree()
			RegisterOptions()
		elseif arg1 == "Veilmap" and DB then
			ApplyMainMapFree()
		elseif (arg1 == "OpenMap" or arg1 == "OpenMapPlus" or arg1 == "ForeverDungeonJournal") and DB then
			-- OpenMap, OpenMapPlus (or Dungeon Journal) came after us: its fog, dungeon floors and (if chosen) fog source are available now
			C_Timer.After(0, function()
				local map = ready and BattlefieldMapFrame
				if map then
					SyncOpenMap(map)
					RefreshProviders(map)
				end
			end)
		elseif DB and type(arg1) == "string" and arg1:find("^NaowhForever") then
			-- Naowh Forever (its Utilities part holds Journeys, its Quality of Life part Glimmer) came after us:
			-- pick the route and the gather icons up
			C_Timer.After(0, function()
				local map = ready and BattlefieldMapFrame
				if map and not (added.route and added.gather) then
					SyncExternal(map, "route", DB.route)
					SyncExternal(map, "gather", DB.gather)
					ApplyGatherButtons()
					RefreshProviders(map)
				end
			end)
		elseif arg1 == BLIZZ_ADDON and DB then
			-- Blizzard loaded its map on its own (e.g. you left it open last session).
			C_Timer.After(0, Setup)
		end
	elseif event == "PLAYER_REGEN_ENABLED" or event == "EDIT_MODE_LAYOUTS_UPDATED" then
		ApplyBagBar()
	elseif event == "PLAYER_LOGIN" then
		if DB then ApplyMainMapFree() end
		C_Timer.After(1, ApplyBagBar)
		if BattlefieldMapFrame then
			Setup()
		end
	elseif event == "ZONE_CHANGED_INDOORS" or event == "ZONE_CHANGED" or event == "ZONE_CHANGED_NEW_AREA"
		or event == "NEW_WMO_CHUNK" or event == "PLAYER_ENTERING_WORLD" then
		if event == "PLAYER_ENTERING_WORLD" then
			if DB and DB.primeMainMap and not Ext.primed then C_Timer.After(6, Ext.PrimeMainMap) end
			MapMirrorResetPositionTrust()
			C_Timer.After(1, ApplyBagBar)
			for id, map in pairs(instanceMaps) do
				if map == false then instanceMaps[id] = nil end   -- retry instances we couldn't find a map for
			end
		end
		if ready then
			C_Timer.After(0.2, FollowPlayer)   -- the client updates the player's map just after the event
			if event ~= "ZONE_CHANGED" and event ~= "ZONE_CHANGED_INDOORS" then
				C_Timer.After(1, EnsureShown)
			end
		end
	elseif event == "DISPLAY_SIZE_CHANGED" or event == "UI_SCALE_CHANGED" then
		if ready then
			ApplyClamp()
			KeepOnScreenSoon()
		end
	end
end)
