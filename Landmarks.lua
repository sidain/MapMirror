-- MapMirror - a second, scalable copy of the world map.
-- Copyright (C) 2026 Robert
-- SPDX-License-Identifier: GPL-3.0-or-later
-- This program is free software: you can redistribute it and/or modify it under the terms of the GNU General Public
-- License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later
-- version. It is distributed WITHOUT ANY WARRANTY. See LICENSE.

-- OneForAll's map landmarks on the mirror: flight masters, ships / zeppelins / the Deeprun Tram, and zone crossings.
-- OneForAll draws these on the main map from data in its own private namespace, which no other addon can read, so
-- the data is shipped here (LandmarkData.lua, copied from OneForAll) and drawn by a provider of the mirror's own.
-- Each kind has its own switch (Options > AddOns > MapMirror > Other addons, or /mapmirror landmarks).

local ART = "Interface\\AddOns\\MapMirror\\Art\\"
local LM_PIN = "MapMirrorLandmarkPinTemplate"

local KINDS = {
	flight     = { file = "Interface\\Minimap\\Tracking\\FlightMaster", size = 20, group = "lmFlight",      label = "Flight master" },
	zeppelin   = { file = ART .. "landmark_zeppelin",                   size = 26, group = "lmTransport",   label = "Zeppelin" },
	shipA      = { file = ART .. "landmark_ship",                       size = 24, group = "lmTransport",   label = "Ship" },
	shipH      = { file = ART .. "landmark_ship",                       size = 24, group = "lmTransport",   label = "Ship" },
	tram       = { file = ART .. "landmark_tram",                       size = 24, group = "lmTransport",   label = "Deeprun Tram" },
	transition = { file = ART .. "landmark_transition",                 size = 18, group = "lmTransitions", label = "Zone transition" },
}
local SIDE_NAME = { A = "Alliance", H = "Horde" }

local function DB() return _G.MapMirrorDB end

-- mapID -> list of { kind, x, y, name, dest, only }; built on first use (x, y in percent)
local byMap
local function add(mapID, e)
	local l = byMap[mapID]
	if not l then l = {}; byMap[mapID] = l end
	l[#l + 1] = e
end

local function BuildIndex()
	byMap = {}
	local data = _G.MapMirrorLandmarkData or {}
	local faction = UnitFactionGroup and UnitFactionGroup("player")
	local letter = faction == "Horde" and "H" or faction == "Alliance" and "A" or nil
	local function mine(sides) return not letter or sides:find(letter, 1, true) ~= nil end

	for _, f in ipairs(data.flight or {}) do
		if mine(f[4]) then add(f[1], { kind = "flight", x = f[2], y = f[3], name = f[5] }) end
	end
	for _, z in ipairs(data.zeppelin or {}) do
		add(z[1], { kind = "zeppelin", x = z[2], y = z[3], dest = { select(4, unpack(z)) }, only = letter == "A" and "Horde" or nil })
	end
	for _, s in ipairs(data.ship or {}) do
		add(s[1], { kind = s[4] == "A" and "shipA" or "shipH", x = s[2], y = s[3], dest = { select(5, unpack(s)) },
			only = not mine(s[4]) and SIDE_NAME[s[4]] or nil })
	end
	for _, s in ipairs(data.air or {}) do
		add(s[1], { kind = "zeppelin", x = s[2], y = s[3], dest = { select(5, unpack(s)) }, only = not mine(s[4]) and SIDE_NAME[s[4]] or nil })
	end
	for _, t in ipairs(data.tram or {}) do
		add(t[1], { kind = "tram", x = t[2], y = t[3], dest = { t[4] } })
	end
	for _, t in ipairs(_G.MapMirrorZoneTransitions or {}) do
		local info = C_Map and C_Map.GetMapInfo and C_Map.GetMapInfo(t[4])
		add(t[1], { kind = "transition", x = t[2], y = t[3], dest = { info and info.name or "?" } })
	end
end

-- how many landmarks the map with this ID has, per kind group (for /mapmirror landmarks)
function MapMirrorLandmarkCounts(mapID)
	if not byMap then BuildIndex() end
	local counts = {}
	for _, e in ipairs(byMap[mapID] or {}) do
		local g = KINDS[e.kind].group
		counts[g] = (counts[g] or 0) + 1
	end
	return counts
end

----------------------------------------------------------------------
-- the pin
----------------------------------------------------------------------

MapMirrorLandmarkPinMixin = CreateFromMixins(MapCanvasPinMixin)

function MapMirrorLandmarkPinMixin:OnLoad()
	self:UseFrameLevelType("PIN_FRAME_LEVEL_AREA_POI")
	self:SetScalingLimits(1, 1.0, 1.2)
	if self.SetIgnoreGlobalPinScale then
		self:SetIgnoreGlobalPinScale(true)   -- the size setting is the size on screen
	end
end

function MapMirrorLandmarkPinMixin:OnAcquired(entry, x, y, size)
	self.entry = entry
	self:SetPosition(x, y)
	self:SetSize(size, size)
	self.icon:SetTexture(KINDS[entry.kind].file)
end

function MapMirrorLandmarkPinMixin:OnReleased()
	self.entry = nil
	if MapCanvasPinMixin.OnReleased then
		MapCanvasPinMixin.OnReleased(self)
	end
end

function MapMirrorLandmarkPinMixin:OnMouseEnter()
	local e = self.entry
	if not e then return end
	local kind = KINDS[e.kind]
	GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
	local title = e.name or kind.label
	if e.only then title = title .. "  |cffff6060(" .. e.only .. " only)|r" end
	GameTooltip:AddLine(title, 1, 0.82, 0)
	if e.name then GameTooltip:AddLine(kind.label, 0.8, 0.8, 0.8) end
	for _, d in ipairs(e.dest or {}) do GameTooltip:AddLine("To " .. tostring(d), 1, 1, 1) end
	GameTooltip:AddLine("OneForAll landmark", 0.5, 0.5, 0.5)
	GameTooltip:Show()
end

function MapMirrorLandmarkPinMixin:OnMouseLeave()
	GameTooltip:Hide()
end

----------------------------------------------------------------------
-- the provider
----------------------------------------------------------------------

MapMirrorLandmarkProviderMixin = CreateFromMixins(MapCanvasDataProviderMixin)

function MapMirrorLandmarkProviderMixin:RemoveAllData()
	local map = self:GetMap()
	if map then map:RemoveAllPinsByTemplate(LM_PIN) end
end

function MapMirrorLandmarkProviderMixin:RefreshAllData()
	local map = self:GetMap()
	if not map then return end
	map:RemoveAllPinsByTemplate(LM_PIN)
	local db = DB()
	if not (db and db.landmarks) then return end
	local mapID = map:GetMapID()
	if not mapID then return end
	if not byMap then BuildIndex() end
	local list = byMap[mapID]
	if not list then return end
	local scale = db.landmarkSize or 1
	for _, e in ipairs(list) do
		local kind = KINDS[e.kind]
		if db[kind.group] ~= false then
			map:AcquirePin(LM_PIN, e, e.x / 100, e.y / 100, kind.size * scale)
		end
	end
end

function MapMirrorLandmarkProviderMixin:OnMapChanged()
	self:RefreshAllData()
end
