-- MapMirror - a second, scalable copy of the world map.
-- Copyright (C) 2026 Robert
-- SPDX-License-Identifier: GPL-3.0-or-later
-- This program is free software: you can redistribute it and/or modify it under the terms of the GNU General Public
-- License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later
-- version. It is distributed WITHOUT ANY WARRANTY. See LICENSE.

-- Pin used to show TomTom waypoints on the mirror map.
-- Loaded from Pins.xml, before the template that references the mixin.

local ICON = "Interface\\AddOns\\TomTom\\Images\\GoldGreenDot"

----------------------------------------------------------------------
-- per-icon size and opacity
----------------------------------------------------------------------
-- Every kind of icon the options pages list (a Questie icon kind, a HandyNotes plugin, herbs, friends, ...) has a key
-- and can carry a size multiplier and an opacity of its own: MapMirrorDB.pinStyle[key] = { size = , alpha = }.
-- Nothing stored means 1 and 1. Keys: "Owner|id" (copies of other addons' icons), "hn:<plugin>", "gather:<source>:<kind>",
-- "lm:<kind>" (OneForAll landmarks), "om:friends", "om:guild", "om:boss", "naowh:route".
function MapMirrorPinStyle(key)
	local db = _G.MapMirrorDB
	local s = key and db and db.pinStyle and db.pinStyle[key]
	if type(s) ~= "table" then return 1, 1 end
	local size, alpha = tonumber(s.size) or 1, tonumber(s.alpha) or 1
	if size < 0.05 then size = 0.05 end
	if alpha < 0 then alpha = 0 elseif alpha > 1 then alpha = 1 end
	return size, alpha
end

-- For pins that belong to another addon (HandyNotes' own pins): we don't draw them, so we change the frame itself.
-- The pin's own size and opacity are remembered as the "base" the first time we touch it; if the owner sets them again
-- (it does, every time it redraws the pin) what it set becomes the new base.
local function Differs(a, b) return not a or not b or math.abs(a - b) > 0.002 end

function MapMirrorStyleForeignPin(pin, key)
	local size, alpha = MapMirrorPinStyle(key)
	if size == 1 and alpha == 1 and not pin.mmAW and not pin.mmAA then return end
	if pin.GetSize then
		local w, h = pin:GetSize()
		if w and h and w > 0 and h > 0 then
			if not pin.mmAW or Differs(w, pin.mmAW) or Differs(h, pin.mmAH) then pin.mmBW, pin.mmBH = w, h end
			local nw, nh = pin.mmBW * size, pin.mmBH * size
			if Differs(w, nw) or Differs(h, nh) then pcall(pin.SetSize, pin, nw, nh) end
			pin.mmAW, pin.mmAH = nw, nh
		end
	end
	if pin.GetAlpha then
		local a = pin:GetAlpha()
		if not pin.mmAA or Differs(a, pin.mmAA) then pin.mmBA = a end
		local na = pin.mmBA * alpha
		if Differs(a, na) then pcall(pin.SetAlpha, pin, na) end
		pin.mmAA = na
	end
end

MapMirrorTomTomPinMixin = CreateFromMixins(MapCanvasPinMixin)

function MapMirrorTomTomPinMixin:OnLoad()
	self:UseFrameLevelType("PIN_FRAME_LEVEL_WAYPOINT_LOCATION")
	self:SetScalingLimits(1, 1.0, 1.2)
end

function MapMirrorTomTomPinMixin:OnAcquired(uid, x, y)
	self.uid = uid
	self.mapX, self.mapY = x, y
	self:SetPosition(x, y)
	self:SetSize(16, 16)
	self.texture:SetTexture(ICON)

	-- we handle clicks ourselves, so stop the map from taking them. SetPassThroughButtons is protected:
	-- in combat the call is blocked (and reported as ADDON_ACTION_BLOCKED, which pcall can't hide), so it
	-- isn't made then; a pin is pooled, so it only needs doing once and the next acquire out of combat does it.
	if self.SetPassThroughButtons and not self.passThroughDone and not InCombatLockdown() then
		self.passThroughDone = true
		pcall(self.SetPassThroughButtons, self, "")
	end
end

function MapMirrorTomTomPinMixin:OnMouseEnter()
	local uid = self.uid
	GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
	GameTooltip:SetText((uid and uid.title) or "TomTom waypoint")
	if self.mapX and self.mapY then
		GameTooltip:AddLine(("%.1f, %.1f"):format(self.mapX * 100, self.mapY * 100), 1, 1, 1)
	end
	GameTooltip:AddLine("Click: point the arrow here", 0.7, 0.7, 0.7)
	GameTooltip:AddLine("Right-click: remove", 0.7, 0.7, 0.7)
	GameTooltip:Show()
end

function MapMirrorTomTomPinMixin:OnMouseLeave()
	GameTooltip:Hide()
end

function MapMirrorTomTomPinMixin:OnMouseUp(button)
	local uid = self.uid
	if not (uid and TomTom) then return end

	if button == "LeftButton" and TomTom.SetCrazyArrow then
		local profile = TomTom.profile or (TomTom.db and TomTom.db.profile)
		local arrival = profile and profile.arrow and profile.arrow.arrival or 15
		pcall(TomTom.SetCrazyArrow, TomTom, uid, arrival, uid.title or "TomTom waypoint")
	elseif button == "RightButton" and TomTom.RemoveWaypoint then
		GameTooltip:Hide()
		pcall(TomTom.RemoveWaypoint, TomTom, uid)
	end
end


----------------------------------------------------------------------
-- HereBeDragons icon copy
----------------------------------------------------------------------
-- Addons such as Questie hand HereBeDragons one icon *frame* per marker, and a frame can only
-- sit on one map. So the mirror doesn't take the frame: it draws a copy of the frame's
-- textures, and forwards hovering to the original so its tooltip still works.

MapMirrorHBDPinMixin = CreateFromMixins(MapCanvasPinMixin)

-- The pin pool can reset/release a brand-new pin before OnLoad has run, so never assume
-- OnLoad happened: the list of texture copies is created on first use.
function MapMirrorHBDPinMixin:GetCopies()
	local copies = self.copies
	if not copies then
		copies = {}
		self.copies = copies
	end
	return copies
end

function MapMirrorHBDPinMixin:OnLoad()
	self:UseFrameLevelType("PIN_FRAME_LEVEL_AREA_POI")
	self:SetScalingLimits(1, 1.0, 1.2)
	self:GetCopies()
end

local function IsDrawableTexture(region)
	if not (region.GetObjectType and region:GetObjectType() == "Texture") then return false end
	if region.IsShown and not region:IsShown() then return false end
	return (region.GetAtlas and region:GetAtlas()) or (region.GetTexture and region:GetTexture()) or false
end

function MapMirrorHBDPinMixin.HasDrawableTexture(icon)
	for _, region in ipairs({ icon:GetRegions() }) do
		if IsDrawableTexture(region) then return true end
	end
	return false
end

-- What kind of icon this is, for the icon-type list: an id (the first drawable picture's atlas or file name), the
-- atlas (or nil) and the texture as the icon holds it. Icons that look the same share an id.
function MapMirrorHBDPinMixin.TypeInfo(icon)
	for _, region in ipairs({ icon:GetRegions() }) do
		if IsDrawableTexture(region) then
			local atlas = region.GetAtlas and region:GetAtlas()
			if atlas then return "atlas:" .. tostring(atlas), atlas, nil end
			local tex = region.GetTexture and region:GetTexture()
			if tex ~= nil then
				local name = tostring(tex):lower()
				return "tex:" .. (name:match("([^\\/]+)$") or name), nil, tex
			end
		end
	end
	return "none", nil, nil
end

function MapMirrorHBDPinMixin:CopyAppearance(icon)
	local factor = (icon.GetScale and icon:GetScale()) or 1
	local w, h = icon:GetSize()
	if not w or w < 1 then w = 16 end
	if not h or h < 1 then h = w end

	-- Some addons size their icons from the *main* map's zoom (Questie does), so at the moment we
	-- look an icon can be far too small to see on the mirror. Never draw one below a readable size;
	-- everything inside the copy is scaled by the same amount so it keeps its proportions.
	local MIN_SIZE = 14
	local biggest = math.max(w, h) * factor
	if biggest < MIN_SIZE then
		factor = factor * (MIN_SIZE / biggest)
	end
	-- ...and never one above a sensible size either: Questie scales its icons with the main map's zoom, so a copy
	-- read while that map was zoomed out came out huge and stayed that way (0.31.1). 1.00 on the options pages now
	-- means the same size every time; the size slider does the rest.
	if type(self.mmKey) == "string" and self.mmKey:find("^Questie|") then
		local MAX_SIZE = 18
		biggest = math.max(w, h) * factor
		if biggest > MAX_SIZE then
			factor = factor * (MAX_SIZE / biggest)
		end
	end
	-- flight master icons (the provider says which kinds are: by name, or ticked on the Icon kinds list) take the
	-- flight master size setting
	if self.isFlight then
		local db = _G.MapMirrorDB
		local mult = (db and tonumber(db.lmFlightSize)) or 1
		factor = factor * mult
		self.mmFlightMult = mult
	else
		self.mmFlightMult = nil
	end
	-- this kind's own size and opacity (the options pages)
	local kindSize, kindAlpha = MapMirrorPinStyle(self.mmKey)
	factor = factor * kindSize
	self:SetSize(w * factor, h * factor)

	local copies = self:GetCopies()
	local used = 0
	for _, region in ipairs({ icon:GetRegions() }) do
		if IsDrawableTexture(region) then
			used = used + 1
			local copy = copies[used]
			if not copy then
				copy = self:CreateTexture(nil, "OVERLAY")
				copies[used] = copy
			end

			local layer, sublevel = region:GetDrawLayer()
			copy:SetDrawLayer(layer or "OVERLAY", sublevel or 0)

			local atlas = region.GetAtlas and region:GetAtlas()
			if atlas then
				copy:SetAtlas(atlas, false)
			else
				copy:SetTexture(region:GetTexture())
			end
			copy:SetTexCoord(region:GetTexCoord())
			copy:SetVertexColor(region:GetVertexColor())
			copy:SetBlendMode(region:GetBlendMode())
			copy:SetAlpha(region:GetAlpha() * kindAlpha)
			if region.IsDesaturated then copy:SetDesaturated(region:IsDesaturated()) end

			copy:ClearAllPoints()
			local rw, rh = region:GetSize()
			local point, _, relPoint, ox, oy = region:GetPoint(1)
			if point and region:GetNumPoints() == 1 and rw and rw > 0 and rh and rh > 0 then
				copy:SetSize(rw * factor, rh * factor)
				copy:SetPoint(point, self, relPoint or point, (ox or 0) * factor, (oy or 0) * factor)
			else
				copy:SetAllPoints(self)
			end
			copy:Show()
		end
	end

	for i = used + 1, #copies do
		copies[i]:Hide()
	end
end

function MapMirrorHBDPinMixin:OnAcquired(icon, x, y, frameLevelType, isFlight, key)
	self.icon = icon
	self.mmKey = key
	self.isFlight = isFlight and true or false
	if frameLevelType then
		pcall(self.UseFrameLevelType, self, frameLevelType)
	end
	self:SetPosition(x, y)
	self:CopyAppearance(icon)
end

-- the size / opacity of this kind changed: draw the copy again from the icon it copies
function MapMirrorHBDPinMixin:ApplyStyle()
	if self.icon then self:CopyAppearance(self.icon) end
end

function MapMirrorHBDPinMixin:OnReleased()
	self.icon = nil
	self.mmKey = nil
	for _, copy in ipairs(self:GetCopies()) do
		copy:Hide()
	end
	if MapCanvasPinMixin.OnReleased then
		MapCanvasPinMixin.OnReleased(self)
	end
end

function MapMirrorHBDPinMixin:OnMouseEnter()
	local icon = self.icon
	local onEnter = icon and icon:GetScript("OnEnter")
	if onEnter then
		pcall(onEnter, icon)
	end
end

function MapMirrorHBDPinMixin:OnMouseLeave()
	local icon = self.icon
	local onLeave = icon and icon:GetScript("OnLeave")
	if onLeave then
		pcall(onLeave, icon)
	else
		GameTooltip:Hide()
	end
end



----------------------------------------------------------------------
-- gather icons (Naowh Forever Glimmer)
----------------------------------------------------------------------
-- Glimmer puts a ring + herb/ore icon on the minimap for every spot where a herb or vein grows. The
-- mirror draws the same ones on the map: the provider (MapMirror.lua) reads Glimmer's spot list and hands each
-- pin its look (icon, ring colour, tooltip text), so all the settings stay Naowh's own.

MAPMIRROR_GATHER_LEVEL = "PIN_FRAME_LEVEL_MAPMIRROR_GATHER"

local GATHER_RING_GROW, GATHER_ICON_SHARE = 1.6, 0.7   -- the same proportions Glimmer uses on the minimap
local GATHER_RING_FALLBACK = "Interface\\AddOns\\NaowhForever_QoL\\Media\\Glimmer\\ring"
local GATHER_CROP_LOW, GATHER_CROP_HIGH = 0.07, 0.93
local GATHER_TEXT = "%s (%d)"

MapMirrorGatherPinMixin = CreateFromMixins(MapCanvasPinMixin)

-- Our stacking level is added when the map is set up; an unknown name only fails later, when the pin is
-- stacked, so check it exists and otherwise sit with the area POIs.
function MapMirrorGatherPinMixin:ChooseLevel()
	local map = self:GetMap()
	local manager = map and map.GetPinFrameLevelsManager and map:GetPinFrameLevelsManager()
	local level = MAPMIRROR_GATHER_LEVEL
	if not (manager and manager.definitions and manager.definitions[level]) then
		level = "PIN_FRAME_LEVEL_AREA_POI"
	end
	self:UseFrameLevelType(level)
end

function MapMirrorGatherPinMixin:OnLoad()
	self:SetScalingLimits(1, 1.0, 1.2)
	if self.SetIgnoreGlobalPinScale then
		self:SetIgnoreGlobalPinScale(true)   -- the size slider is the size on screen
	end
end

-- The style key of a gather icon: which source drew it and which kind it is ("gather:naowh:herb", "gather:gathermate:ore").
local function GatherStyleKey(look)
	return "gather:" .. (look.ringTexture and "gathermate" or "naowh") .. ":" .. tostring(look.kind)
end

-- g: Naowh's Glimmer table; look: { node, tier, kind, icon, r, g, b } built by the provider; size: the base size in pixels
function MapMirrorGatherPinMixin:OnAcquired(g, id, look, x, y, size)
	self.gather, self.id, self.look = g, id, look
	self.mmBase = size
	self.mmKey = GatherStyleKey(look)
	self:ChooseLevel()
	self:SetPosition(x, y)
	self:Layout()
end

-- size and opacity: also run again when this kind's settings change
function MapMirrorGatherPinMixin:Layout()
	local g, look, base = self.gather, self.look, self.mmBase
	if not (g and look and base) then return end
	local kindSize, kindAlpha = MapMirrorPinStyle(self.mmKey)
	local size = base * kindSize
	self:SetSize(size, size)

	local style = g.Style
	local ring, icon = self.ring, self.icon
	if look.ringTexture then   -- GatherMate source: no Glimmer ring to borrow, so a soft disc in the kind's colour
		ring:SetTexture(look.ringTexture)
	else
		ring:SetTexture(((style and style.MEDIA) or "") ~= "" and (style.MEDIA .. "ring") or GATHER_RING_FALLBACK)
	end
	ring:ClearAllPoints()
	ring:SetPoint("CENTER")
	ring:SetSize(size * GATHER_RING_GROW, size * GATHER_RING_GROW)
	ring:SetVertexColor(look.r, look.g, look.b)
	ring:SetAlpha(kindAlpha)

	local low = (style and style.ICON_CROP) or GATHER_CROP_LOW
	local high = (style and style.ICON_CROP_HIGH) or GATHER_CROP_HIGH
	icon:ClearAllPoints()
	icon:SetPoint("CENTER")
	icon:SetSize(size * GATHER_ICON_SHARE, size * GATHER_ICON_SHARE)
	icon:SetTexCoord(low, high, low, high)
	icon:SetTexture(look.icon)
	icon:SetAlpha(kindAlpha)
end

function MapMirrorGatherPinMixin:ApplyStyle()
	self:Layout()
end

function MapMirrorGatherPinMixin:OnReleased()
	self.gather, self.id, self.look = nil, nil, nil
	self.mmBase, self.mmKey = nil, nil
	if MapCanvasPinMixin.OnReleased then
		MapCanvasPinMixin.OnReleased(self)
	end
end

function MapMirrorGatherPinMixin:OnMouseEnter()
	local g, look = self.gather, self.look
	if look and look.title then   -- GatherMate source: just the node's name
		GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
		GameTooltip:SetText(look.title, 1, 1, 1)
		GameTooltip:AddLine("GatherMate2", 0.5, 0.5, 0.5)
		GameTooltip:Show()
		return
	end
	local node = look and look.node
	if not (g and node) then return end
	local L = _G.NaowhForever and _G.NaowhForever.L
	local name = type(L) == "function" and L(node[3]) or node[3]
	GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
	GameTooltip:SetText(GATHER_TEXT:format(name, node[2]), 1, 1, 1)
	local tier = look.tier
	local rgb = tier and g.Style and g.Style.TIER_RGB and g.Style.TIER_RGB[tier]
	if rgb and g.Target and g.Target.TierText then
		GameTooltip:AddLine(g.Target.TierText(node[1], node[2], tier), rgb.r, rgb.g, rgb.b)
	end
	GameTooltip:Show()
end

function MapMirrorGatherPinMixin:OnMouseLeave()
	GameTooltip:Hide()
end

----------------------------------------------------------------------
-- player position marker
----------------------------------------------------------------------

MapMirrorPlayerPinMixin = CreateFromMixins(MapCanvasPinMixin)

function MapMirrorPlayerPinMixin:OnLoad()
	self:UseFrameLevelType("PIN_FRAME_LEVEL_GROUP_MEMBER")
	self:SetScalingLimits(1, 1.0, 1.0)
	if self.SetIgnoreGlobalPinScale then
		self:SetIgnoreGlobalPinScale(true)   -- keep the arrow a readable size on the small map
	end
end

function MapMirrorPlayerPinMixin:SetFacing(facing)
	if self.arrow then
		self.arrow:SetRotation(facing or 0)
	end
end

function MapMirrorPlayerPinMixin:OnAcquired(x, y, facing)
	self:SetPosition(x, y)
	self:SetFacing(facing)
end


----------------------------------------------------------------------
-- built-in dimming of unexplored areas
----------------------------------------------------------------------
-- One flat tinted pin the size of the whole map, stacked *below* Blizzard's explored-area layer
-- (PIN_FRAME_LEVEL_MAP_EXPLORATION), so explored overlays are drawn at full brightness over it.

MAPMIRROR_FOG_LEVEL = "PIN_FRAME_LEVEL_MAPMIRROR_FOG"

MapMirrorFogPinMixin = CreateFromMixins(MapCanvasPinMixin)

function MapMirrorFogPinMixin:OnLoad()
	self:SetAlphaLimits(1.0, 1.0, 1.0)
	if self.SetIgnoreGlobalPinScale then
		self:SetIgnoreGlobalPinScale(true)
	end
end

-- Our stacking level is added when the map is set up. An unknown level name only fails later, when
-- the pin is stacked, so check it exists and otherwise sit with Blizzard's own fog layer.
function MapMirrorFogPinMixin:ChooseLevel()
	local map = self:GetMap()
	local manager = map and map.GetPinFrameLevelsManager and map:GetPinFrameLevelsManager()
	local level = MAPMIRROR_FOG_LEVEL
	if not (manager and manager.definitions and manager.definitions[level]) then
		level = "PIN_FRAME_LEVEL_FOG_OF_WAR"
	end
	self:UseFrameLevelType(level)
end

function MapMirrorFogPinMixin:SetStrength(strength)
	self.fill:SetColorTexture(0.03, 0.03, 0.05, strength)
end

function MapMirrorFogPinMixin:FitCanvas()
	local map = self:GetMap()
	if map then
		self:SetSize(map:DenormalizeHorizontalSize(1.0), map:DenormalizeVerticalSize(1.0))
	end
end

function MapMirrorFogPinMixin:OnAcquired(strength)
	self:ChooseLevel()
	self:SetPosition(0.5, 0.5)
	self:SetStrength(strength)
	self:FitCanvas()
end

function MapMirrorFogPinMixin:OnCanvasScaleChanged()
	self:FitCanvas()
end

function MapMirrorFogPinMixin:OnCanvasSizeChanged()
	self:FitCanvas()
end


----------------------------------------------------------------------
-- route line (Naowh Forever Journeys)
----------------------------------------------------------------------
-- Naowh Forever's Journeys draws the path to your waypoint as dots on the real world map only. It
-- tells us where the route goes (world coordinates, from Journeys.Guide.Points()), so the mirror
-- draws its own dots for the same points. Nothing is taken from the main map.

MapMirrorRoutePinMixin = CreateFromMixins(MapCanvasPinMixin)

local sqrt, fmod = math.sqrt, math.fmod

local ROUTE_DOT_FALLBACK = "Interface\\AddOns\\NaowhForever\\Core\\Media\\circle_mask"
local ROUTE_WALK_SIZE, ROUTE_LEG_SIZE = 7, 5
local ROUTE_WALK_GAP, ROUTE_LEG_GAP = 13, 11
local ROUTE_WALK_ALPHA, ROUTE_LEG_ALPHA = 0.9, 0.55
local ROUTE_FALLBACK_COLOR = { 0, 0x91 / 255, 0xed / 255 }   -- Naowh's blue, if its theme can't be read

local function RouteDotTexture()
	local ns = _G.NaowhForever
	local style = type(ns) == "table" and ns.Shared and ns.Shared.Style
	return (style and style.ROUND) or ROUTE_DOT_FALLBACK
end

local function RouteWalkColor()
	local ns = _G.NaowhForever
	local accent = type(ns) == "table" and ns.THEME and ns.THEME.accent
	if accent and accent.r then return { accent.r, accent.g, accent.b } end
	return ROUTE_FALLBACK_COLOR
end

-- the walking colour when none is chosen (Naowh's accent); the settings swatch shows it
MapMirrorRoutePinMixin.DefaultWalkColor = RouteWalkColor

-- Calls place(x, y) for a dot every `gap` units from a to b; `carry` continues the spacing from
-- the previous segment, and what is left over is returned for the next one.
local function RouteDots(ax, ay, bx, by, gap, carry, place)
	local dx, dy = bx - ax, by - ay
	local length = sqrt(dx * dx + dy * dy)
	local at = carry or fmod(length, gap)
	while at <= length do
		local t = length > 0 and at / length or 0
		place(ax + dx * t, ay + dy * t)
		at = at + gap
	end
	return at - length
end

-- The pin pool can reset/release a brand-new pin before OnLoad has run, so never assume OnLoad
-- happened: the dot list is created on first use.
function MapMirrorRoutePinMixin:GetDots()
	local dots = self.dots
	if not dots then
		dots = {}
		self.dots = dots
	end
	return dots
end

function MapMirrorRoutePinMixin:OnLoad()
	self:UseFrameLevelType("PIN_FRAME_LEVEL_AREA_POI")
	if self.SetIgnoreGlobalPinScale then
		self:SetIgnoreGlobalPinScale(true)
	end
	self:GetDots()
end

-- the route must never take clicks from the map
function MapMirrorRoutePinMixin:CheckMouseButtonPassthrough() end

function MapMirrorRoutePinMixin:Place(x, y)
	local dots = self:GetDots()
	self.count = self.count + 1
	local dot = dots[self.count]
	if not dot then
		dot = self:CreateTexture(nil, "OVERLAY")
		dot:SetTexture(RouteDotTexture(), nil, nil, "TRILINEAR")
		dots[self.count] = dot
	end
	dot:ClearAllPoints()
	dot:SetPoint("CENTER", self, "TOPLEFT", x, -y)
	dot:SetSize(self.size, self.size)
	local tint = self.tint
	dot:SetVertexColor(tint[1], tint[2], tint[3], self.alpha)
	dot:Show()
end

function MapMirrorRoutePinMixin:Draw()
	local map = self:GetMap()
	local points = self.points
	local opts = self.opts or {}
	local sizeMul, gapMul = opts.size or 1, math.max(0.1, opts.spacing or 1)
	local dots = self:GetDots()
	self.count = 0

	if map and points then
		local mapID = map:GetMapID()
		local canvas = map:GetCanvas()
		local w, h = canvas:GetSize()
		self:SetSize(w, h)
		self:SetPosition(0.5, 0.5)

		-- which world ("continent") this map sits in; route points of another one are skipped
		local continent = mapID and C_Map.GetWorldPosFromMapPos(mapID, CreateVector2D(0.5, 0.5))
		local scale = 1 / (map:GetCanvasScale() or 1)   -- keeps the dots one size on screen at any zoom
		local walkColor = opts.walkColor or RouteWalkColor()
		local legColor = opts.legColor
		local place = self.placeDot
		if not place then
			place = function(x, y) self:Place(x, y) end
			self.placeDot = place
		end

		local last, carry
		for _, p in ipairs(points) do
			local u, v
			if continent and p.c == continent then
				local _, pos = C_Map.GetMapPosFromWorldPos(p.c, CreateVector2D(p.x, p.y), mapID)
				if pos then u, v = pos.x, pos.y end
			end
			if u and last then
				self.size = (p.walk and ROUTE_WALK_SIZE or ROUTE_LEG_SIZE) * scale * sizeMul
				self.alpha = (p.walk and ROUTE_WALK_ALPHA or ROUTE_LEG_ALPHA) * (opts.alpha or 1)
				if p.walk then
					self.tint = walkColor
				else
					self.tint = legColor or (self.tints and self.tints[p.mode]) or walkColor
				end
				carry = RouteDots(last[1] * w, last[2] * h, u * w, v * h,
					(p.walk and ROUTE_WALK_GAP or ROUTE_LEG_GAP) * scale * gapMul, carry, place)
			else
				carry = nil
			end
			last = u and { u, v } or nil
		end
	end

	for i = self.count + 1, #dots do
		dots[i]:Hide()
	end
end

function MapMirrorRoutePinMixin:OnAcquired(points, tints, opts)
	self.points, self.tints, self.opts = points, tints, opts
	self:Draw()
end

function MapMirrorRoutePinMixin:OnReleased()
	self.points, self.tints, self.opts = nil, nil, nil
	for _, dot in ipairs(self:GetDots()) do
		dot:Hide()
	end
	if MapCanvasPinMixin.OnReleased then
		MapCanvasPinMixin.OnReleased(self)
	end
end

function MapMirrorRoutePinMixin:OnCanvasScaleChanged()
	self:Draw()
end

function MapMirrorRoutePinMixin:OnCanvasSizeChanged()
	self:Draw()
end
