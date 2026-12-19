-- MapMirror - a second, scalable copy of the world map.
-- Copyright (C) 2026 Robert
-- SPDX-License-Identifier: GPL-3.0-or-later
-- This program is free software: you can redistribute it and/or modify it under the terms of the GNU General Public
-- License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later
-- version. It is distributed WITHOUT ANY WARRANTY. See LICENSE.

-- Pins for the OpenMap options (the providers that place them are in OpenMapLink.lua).
-- Loaded from Pins.xml, before the templates that reference these mixins.

-- Stacking level for the dungeon floor art. MapMirror.lua registers it with the map (AddPinLevels); a pin
-- falls back to the area-POI level if the map doesn't know it. (The boss markers are not pins of their own:
-- they are children of the floor pin, so they are always drawn on top of its art whatever the levels are.)
MAPMIRROR_DUNGEON_LEVEL = "PIN_FRAME_LEVEL_MAPMIRROR_DUNGEON"

local function UseLevel(pin, wanted, fallback)
	local map = pin:GetMap()
	local manager = map and map.GetPinFrameLevelsManager and map:GetPinFrameLevelsManager()
	if not (manager and manager.definitions and manager.definitions[wanted]) then
		wanted = fallback
	end
	pin:UseFrameLevelType(wanted)
end

local min, max, ceil, floor = math.min, math.max, math.ceil, math.floor

-- The classic world-map picture: 1002 x 668 px, held in 4 x 3 tiles of 256 px (a 1024 x 768 sheet).
local PIC_W, PIC_H, TILE = 1002, 668, 256


----------------------------------------------------------------------
-- a friend / guild member who shares where they are (OpenMap's location sharing)
----------------------------------------------------------------------

MapMirrorOpenMapPersonPinMixin = CreateFromMixins(MapCanvasPinMixin)

local DOT_ATLAS = "WhiteCircle-RaidBlips"
local DOT_FALLBACK = "Interface\\COMMON\\Indicator-Gray"

function MapMirrorOpenMapPersonPinMixin:OnLoad()
	-- above everything but the party dots, as those are (MapMirror.lua adds the level); the same setting
	local top = MapMirrorDB and MapMirrorDB.groupOnTop
	UseLevel(self, top and "PIN_FRAME_LEVEL_MAPMIRROR_PEOPLE_TOP" or "PIN_FRAME_LEVEL_AREA_POI", "PIN_FRAME_LEVEL_AREA_POI")
	self:SetScalingLimits(1, 1.0, 1.2)
end

function MapMirrorOpenMapPersonPinMixin:OnAcquired(person, x, y)
	self.person = person
	self.mmKey = person.friend and "om:friends" or "om:guild"   -- a friend who is also in the guild takes the friends' look
	self:SetPosition(x, y)

	local dot = self.dot
	if C_Texture and C_Texture.GetAtlasInfo and C_Texture.GetAtlasInfo(DOT_ATLAS) then
		dot:SetAtlas(DOT_ATLAS, false)
	else
		dot:SetTexture(DOT_FALLBACK)
	end
	local color = person.class and RAID_CLASS_COLORS and RAID_CLASS_COLORS[person.class]
	if color then
		dot:SetVertexColor(color.r, color.g, color.b)
	else
		dot:SetVertexColor(1, 1, 1)
	end
	self:ApplyStyle()
end

-- size and opacity of the dot: also run again when the friends' / guild settings change
function MapMirrorOpenMapPersonPinMixin:ApplyStyle()
	local size, alpha = MapMirrorPinStyle(self.mmKey)
	self:SetSize(12 * size, 12 * size)
	if self.dot then self.dot:SetAlpha(alpha) end
end

function MapMirrorOpenMapPersonPinMixin:OnMouseEnter()
	local p = self.person
	if not p then return end
	local color = p.class and RAID_CLASS_COLORS and RAID_CLASS_COLORS[p.class]
	GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
	if color then
		GameTooltip:SetText(p.name or "?", color.r, color.g, color.b)
	else
		GameTooltip:SetText(p.name or "?")
	end
	local className = p.class and ((LOCALIZED_CLASS_NAMES_MALE and LOCALIZED_CLASS_NAMES_MALE[p.class]) or p.class)
	if p.level or className then
		GameTooltip:AddLine(((p.level and ("Level " .. p.level .. " ")) or "") .. (className or ""), 1, 1, 1)
	end
	local info = p.map and C_Map and C_Map.GetMapInfo and C_Map.GetMapInfo(p.map)
	if info and info.name then
		GameTooltip:AddLine(info.name, 0.8, 0.8, 0.8)
	end
	local tags = {}
	if p.friend then tags[#tags + 1] = "Friend" end
	if p.guild then tags[#tags + 1] = "Guild" end
	if #tags > 0 then
		GameTooltip:AddLine(table.concat(tags, ", "), 0.6, 0.8, 1)
	end
	GameTooltip:Show()
end

function MapMirrorOpenMapPersonPinMixin:OnMouseLeave()
	GameTooltip:Hide()
end


----------------------------------------------------------------------
-- OpenMap's unexplored-area pieces, dimmed
----------------------------------------------------------------------
-- One pin the size of the whole map holding a tile texture per piece of art the player has NOT explored
-- (OpenMap ships the pictures: Data\<client>\Reveal.lua). It sits at the same level as the built-in
-- dimming, under Blizzard's explored-area layer, so what you've explored keeps its full brightness.

MapMirrorOpenMapFogPinMixin = CreateFromMixins(MapCanvasPinMixin)

function MapMirrorOpenMapFogPinMixin:OnLoad()
	self:SetAlphaLimits(1.0, 1.0, 1.0)
	if self.SetIgnoreGlobalPinScale then
		self:SetIgnoreGlobalPinScale(true)
	end
end

-- (the pin pool can reset/release a pin before OnLoad has run: the texture list is made on first use)
function MapMirrorOpenMapFogPinMixin:GetTextures()
	local list = self.textures
	if not list then
		list = {}
		self.textures = list
	end
	return list
end

local function NextPow2(n)
	local v = 16
	while v < n do v = v * 2 end
	return v
end

function MapMirrorOpenMapFogPinMixin:Layout()
	local map, pieces = self:GetMap(), self.pieces
	local textures = self:GetTextures()
	local used = 0
	if map and pieces then
		local cw, ch = map:DenormalizeHorizontalSize(1.0), map:DenormalizeVerticalSize(1.0)
		local layer = self.layer or {}
		local lw, lh = layer.layerWidth or PIC_W, layer.layerHeight or PIC_H
		local tw, th = layer.tileWidth or TILE, layer.tileHeight or TILE
		if lw <= 0 then lw = PIC_W end
		if lh <= 0 then lh = PIC_H end
		if tw <= 0 then tw = TILE end
		if th <= 0 then th = TILE end
		local sx, sy = cw / lw, ch / lh
		local shade = 1 - (self.strength or 0.45)

		for _, piece in ipairs(pieces) do
			local cols, rows = ceil(piece.w / tw), ceil(piece.h / th)
			for j = 1, rows do
				local ph = (j < rows) and th or (piece.h - (rows - 1) * th)
				local fileH = (j < rows) and th or NextPow2(ph)
				for k = 1, cols do
					local pw = (k < cols) and tw or (piece.w - (cols - 1) * tw)
					local fileW = (k < cols) and tw or NextPow2(pw)
					local id = piece.ids[(j - 1) * cols + k]
					if id then
						used = used + 1
						local tex = textures[used]
						if not tex then
							tex = self:CreateTexture(nil, "ARTWORK")
							textures[used] = tex
						end
						tex:ClearAllPoints()
						tex:SetSize(pw * sx, ph * sy)
						tex:SetPoint("TOPLEFT", self, "TOPLEFT", (piece.x + tw * (k - 1)) * sx, -(piece.y + th * (j - 1)) * sy)
						tex:SetTexCoord(0, pw / fileW, 0, ph / fileH)
						tex:SetTexture(id, nil, nil, "TRILINEAR")
						tex:SetVertexColor(shade, shade, shade, 1)
						tex:Show()
					end
				end
			end
		end
	end
	for i = used + 1, #textures do
		textures[i]:Hide()
	end
end

function MapMirrorOpenMapFogPinMixin:FitCanvas()
	local map = self:GetMap()
	if not map then return end
	local w, h = map:DenormalizeHorizontalSize(1.0), map:DenormalizeVerticalSize(1.0)
	if w == self.fitW and h == self.fitH then return end
	self.fitW, self.fitH = w, h
	self:SetSize(w, h)
	self:Layout()
end

function MapMirrorOpenMapFogPinMixin:OnAcquired(pieces, strength, layer)
	MapMirrorFogPinMixin.ChooseLevel(self)
	self.pieces, self.strength, self.layer = pieces, strength, layer
	self.fitW, self.fitH = nil, nil
	self:SetPosition(0.5, 0.5)
	self:FitCanvas()
	self:Layout()
end

function MapMirrorOpenMapFogPinMixin:OnReleased()
	self.pieces, self.layer = nil, nil
	for _, tex in ipairs(self:GetTextures()) do
		tex:Hide()
	end
	if MapCanvasPinMixin.OnReleased then
		MapCanvasPinMixin.OnReleased(self)
	end
end

function MapMirrorOpenMapFogPinMixin:OnCanvasScaleChanged()
	self:FitCanvas()
end

function MapMirrorOpenMapFogPinMixin:OnCanvasSizeChanged()
	self:FitCanvas()
end


----------------------------------------------------------------------
-- boss markers on a dungeon floor
----------------------------------------------------------------------
-- The markers are small frames parented to the floor pin, not pins of their own. A child frame is always
-- drawn above its parent's art, so a boss can't end up under the floor picture because two pins landed on
-- the same stacking level (which is what happens when the map refuses to register a new level). They are
-- counter-scaled against the map's zoom so a skull stays the same size on screen however far you zoom.

local BOSS_SIZE = 14
local SKULL_ATLAS = "DungeonSkull"
local SKULL_FALLBACK = "Interface\\TargetingFrame\\UI-TargetingFrame-Skull"

local function BossTooltip(marker)
	GameTooltip:SetOwner(marker, "ANCHOR_RIGHT")
	GameTooltip:SetText(marker.bossName or "?", 1, 0.82, 0)
	GameTooltip:Show()
end

local function GetBossMarker(pin, i)
	local list = pin.bossMarkers
	if not list then
		list = {}
		pin.bossMarkers = list
	end
	local m = list[i]
	if m then return m end

	m = CreateFrame("Frame", nil, pin)
	m:SetSize(BOSS_SIZE, BOSS_SIZE)
	m:SetFrameLevel((pin:GetFrameLevel() or 0) + 5)

	m.ring = m:CreateTexture(nil, "BACKGROUND")
	m.ring:SetPoint("CENTER")
	m.ring:SetSize(BOSS_SIZE + 6, BOSS_SIZE + 6)
	m.ring:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
	m.ring:SetVertexColor(0, 0, 0, 0.7)

	m.icon = m:CreateTexture(nil, "OVERLAY")
	m.icon:SetAllPoints()
	if C_Texture and C_Texture.GetAtlasInfo and C_Texture.GetAtlasInfo(SKULL_ATLAS) then
		m.icon:SetAtlas(SKULL_ATLAS, false)
	else
		m.icon:SetTexture(SKULL_FALLBACK)
	end

	m:EnableMouse(true)
	-- hovering shows the name; clicks still reach the map underneath (dragging, right-click to zoom out)
	if m.SetPropagateMouseClicks and not (InCombatLockdown and InCombatLockdown()) then pcall(m.SetPropagateMouseClicks, m, true) end
	m:SetScript("OnEnter", BossTooltip)
	m:SetScript("OnLeave", function() GameTooltip:Hide() end)

	list[i] = m
	return m
end

-- place the markers (also on every zoom: the canvas scale changes what a "pixel" on the pin is)
local function LayoutBosses(pin)
	local list = pin.bossMarkers
	if not list then return end
	local map = pin:GetMap()
	local w, h = pin:GetSize()
	local zoom = (map and map.GetCanvasScale and map:GetCanvasScale()) or 1
	local scale = zoom * (pin:GetScale() or 1)
	if scale <= 0 then scale = 1 end
	local db = _G.MapMirrorDB
	local size = math.max(0.1, tonumber(db and db.bossSize) or 1)   -- the boss marker size setting
	local inv = size / scale
	local _, alpha = MapMirrorPinStyle("om:boss")   -- the boss markers' opacity (their size is bossSize above)
	for _, m in ipairs(list) do
		if m.placed then
			m:SetAlpha(alpha)
			m:SetScale(inv)
			m:ClearAllPoints()
			-- (an offset is counted in the marker's own scale, so it is divided by it)
			m:SetPoint("CENTER", pin, "TOPLEFT", (m.nx * w) / inv, -(m.ny * h) / inv)
			m:Show()
		else
			m:Hide()
		end
	end
end

-- bosses: a list of { name, x, y }, x / y as 0..1 across and down the floor picture
local function SetBosses(pin, bosses)
	local used = 0
	for _, b in ipairs(bosses or {}) do
		local x, y = tonumber(b.x), tonumber(b.y)
		if x and y then
			used = used + 1
			local m = GetBossMarker(pin, used)
			m.bossName, m.nx, m.ny, m.placed = b.name, x, y, true
		end
	end
	for i = used + 1, #(pin.bossMarkers or {}) do
		pin.bossMarkers[i].placed = false
	end
	pin.bossCount = used
	LayoutBosses(pin)
end

-- (the options page asks for this when the boss size changes)
function MapMirrorLayoutBosses(pin)
	if pin then LayoutBosses(pin) end
end

local function ClearBosses(pin)
	pin.bossCount = 0
	for _, m in ipairs(pin.bossMarkers or {}) do
		m.placed = false
		m:Hide()
	end
end


----------------------------------------------------------------------
-- one floor of a dungeon, as OpenMap draws it
----------------------------------------------------------------------
-- OpenMap's dungeon pictures are the classic world-map layout: 12 tiles (4 x 3 of 256 px) of a 1002 x 668
-- picture. The pin covers the whole map with an opaque backdrop and the tiles on top, so whatever map the
-- game has under it (often just the world map, inside an instance) is hidden.

MapMirrorOpenMapFloorPinMixin = CreateFromMixins(MapCanvasPinMixin)

function MapMirrorOpenMapFloorPinMixin:OnLoad()
	self:SetAlphaLimits(1.0, 1.0, 1.0)
	if self.SetIgnoreGlobalPinScale then
		self:SetIgnoreGlobalPinScale(true)
	end
end

function MapMirrorOpenMapFloorPinMixin:GetTiles()
	local list = self.tiles
	if not list then
		list = {}
		self.tiles = list
	end
	return list
end

function MapMirrorOpenMapFloorPinMixin:Layout()
	local map, floorInfo = self:GetMap(), self.floorInfo
	local tiles = self:GetTiles()
	if not (map and floorInfo and floorInfo.tiles) then
		for _, tile in ipairs(tiles) do tile:Hide() end
		return
	end
	local cw, ch = map:DenormalizeHorizontalSize(1.0), map:DenormalizeVerticalSize(1.0)
	local sx, sy = cw / PIC_W, ch / PIC_H
	self.bg:SetColorTexture(0.04, 0.04, 0.05, 1)
	for i = 1, 12 do
		local tile = tiles[i]
		if not tile then
			tile = self:CreateTexture(nil, "ARTWORK")
			tiles[i] = tile
		end
		local col, row = (i - 1) % 4, floor((i - 1) / 4)
		local tw, th = min(TILE, PIC_W - col * TILE), min(TILE, PIC_H - row * TILE)
		tile:ClearAllPoints()
		tile:SetSize(tw * sx, th * sy)
		tile:SetPoint("TOPLEFT", self, "TOPLEFT", col * TILE * sx, -row * TILE * sy)
		tile:SetTexCoord(0, tw / TILE, 0, th / TILE)
		if floorInfo.tiles[i] then
			tile:SetTexture(floorInfo.tiles[i], nil, nil, "TRILINEAR")
			tile:Show()
		else
			tile:Hide()
		end
	end
end

function MapMirrorOpenMapFloorPinMixin:FitCanvas()
	local map = self:GetMap()
	if not map then return end
	local w, h = map:DenormalizeHorizontalSize(1.0), map:DenormalizeVerticalSize(1.0)
	if w == self.fitW and h == self.fitH then return end
	self.fitW, self.fitH = w, h
	self:SetSize(w, h)
	self:Layout()
end

function MapMirrorOpenMapFloorPinMixin:OnAcquired(floorInfo, bosses)
	UseLevel(self, MAPMIRROR_DUNGEON_LEVEL, "PIN_FRAME_LEVEL_AREA_POI")
	self.floorInfo = floorInfo
	self.fitW, self.fitH = nil, nil
	self:SetPosition(0.5, 0.5)
	self:FitCanvas()
	self:Layout()
	SetBosses(self, bosses)
end

function MapMirrorOpenMapFloorPinMixin:OnReleased()
	self.floorInfo = nil
	ClearBosses(self)
	for _, tile in ipairs(self:GetTiles()) do
		tile:Hide()
	end
	if MapCanvasPinMixin.OnReleased then
		MapCanvasPinMixin.OnReleased(self)
	end
end

function MapMirrorOpenMapFloorPinMixin:OnCanvasScaleChanged()
	self:FitCanvas()
	LayoutBosses(self)
end

function MapMirrorOpenMapFloorPinMixin:OnCanvasSizeChanged()
	self:FitCanvas()
	LayoutBosses(self)
end

-- the floor art must never take clicks from the map
function MapMirrorOpenMapFloorPinMixin:CheckMouseButtonPassthrough() end


----------------------------------------------------------------------
-- one floor of a dungeon, as Dungeon Journal draws it (a single picture)
----------------------------------------------------------------------
-- Dungeon Journal's own pictures sit in the top-left of a power-of-two sheet; floorInfo.texRight / texBottom
-- say how much of the sheet is art. Its boss positions are fractions of that art, so the art is stretched
-- over the whole map the same way OpenMap's tiles are, and a boss lands where Dungeon Journal put it.

MapMirrorDJFloorPinMixin = CreateFromMixins(MapCanvasPinMixin)

function MapMirrorDJFloorPinMixin:OnLoad()
	self:SetAlphaLimits(1.0, 1.0, 1.0)
	if self.SetIgnoreGlobalPinScale then
		self:SetIgnoreGlobalPinScale(true)
	end
end

function MapMirrorDJFloorPinMixin:Layout()
	local info = self.floorInfo
	if not (info and info.texture) then
		self.art:Hide()
		return
	end
	self.bg:SetColorTexture(0.04, 0.04, 0.05, 1)
	self.art:SetTexture(info.texture, nil, nil, "TRILINEAR")
	self.art:SetTexCoord(0, info.texRight or 1, 0, info.texBottom or 1)
	self.art:Show()
end

function MapMirrorDJFloorPinMixin:FitCanvas()
	local map = self:GetMap()
	if not map then return end
	local w, h = map:DenormalizeHorizontalSize(1.0), map:DenormalizeVerticalSize(1.0)
	if w == self.fitW and h == self.fitH then return end
	self.fitW, self.fitH = w, h
	self:SetSize(w, h)
end

function MapMirrorDJFloorPinMixin:OnAcquired(floorInfo, bosses)
	UseLevel(self, MAPMIRROR_DUNGEON_LEVEL, "PIN_FRAME_LEVEL_AREA_POI")
	self.floorInfo = floorInfo
	self.fitW, self.fitH = nil, nil
	self:SetPosition(0.5, 0.5)
	self:FitCanvas()
	self:Layout()
	SetBosses(self, bosses)
end

function MapMirrorDJFloorPinMixin:OnReleased()
	self.floorInfo = nil
	ClearBosses(self)
	if self.art then self.art:Hide() end
	if MapCanvasPinMixin.OnReleased then
		MapCanvasPinMixin.OnReleased(self)
	end
end

function MapMirrorDJFloorPinMixin:OnCanvasScaleChanged() self:FitCanvas(); LayoutBosses(self) end
function MapMirrorDJFloorPinMixin:OnCanvasSizeChanged() self:FitCanvas(); LayoutBosses(self) end

-- the floor art must never take clicks from the map
function MapMirrorDJFloorPinMixin:CheckMouseButtonPassthrough() end

----------------------------------------------------------------------
-- no protected calls in combat
----------------------------------------------------------------------
-- Every time a pin is acquired the map calls its CheckMouseButtonPassthrough, which calls the protected
-- SetPassThroughButtons. In combat that is blocked and reported as ADDON_ACTION_BLOCKED (a pcall can't hide
-- it). Pins that don't take their own care of it get a version that skips the call in combat; a pin is pooled
-- and the next acquire out of combat does it.
for _, name in ipairs({
	"MapMirrorOpenMapPersonPinMixin", "MapMirrorOpenMapFogPinMixin", "MapMirrorTomTomPinMixin", "MapMirrorHBDPinMixin",
	"MapMirrorGatherPinMixin", "MapMirrorPlayerPinMixin", "MapMirrorFogPinMixin",
}) do
	local mixin = _G[name]
	if type(mixin) == "table" and not rawget(mixin, "CheckMouseButtonPassthrough") then
		function mixin:CheckMouseButtonPassthrough(...)
			if InCombatLockdown and InCombatLockdown() then return end
			return MapCanvasPinMixin.CheckMouseButtonPassthrough(self, ...)
		end
	end
end
