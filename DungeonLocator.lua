-- MapMirror - a second, scalable copy of the world map.
-- Copyright (C) 2026 Robert
-- SPDX-License-Identifier: GPL-3.0-or-later
-- This program is free software: you can redistribute it and/or modify it under the terms of the GNU General Public
-- License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later
-- version. It is distributed WITHOUT ANY WARRANTY. See LICENSE.

-- Your position inside a dungeon, for the mirror's arrow.
--
-- Ported from OneForAll's DungeonLocator.lua (by Smoergi, GPL-3.0-or-later); the method is theirs.
-- The game hides your own position inside instances, but the navigation arrow still tells you the distance to a
-- super-tracked map pin - also to a flight master on another continent, measured in the instance's own
-- coordinates. We track a few flight masters around the dungeon in turn (DungeonAnchors.lua), read the distance
-- to each and work out x, y, z from them (least squares). The result is in the same world coordinates as
-- UnitPosition, so C_Map.GetMapPosFromWorldPos turns it into a place on the mirror's dungeon map.
--
-- Runs only while the mirror is open, you are in a dungeon that has anchors, and the option is on
-- (/mapmirror locator). While it runs it borrows the game's super-tracked pin and hides its marker on the
-- screen; both are given back when it stops. OnUpdate only while running.
--
-- Differences from OneForAll's version: no QoL option or dungeon map data (the start guess is the middle of the
-- map the mirror shows); the result is handed out as a place on a map (MapPosition) and a facing, instead of
-- being drawn here; a heading from your own walking is the last-resort facing.

local DL = {}
MapMirrorLocator = DL

local ACTIVE = 6        -- flight masters in the rotation (the rest of the list replaces those that never answer)
local SETTLE = 0.1      -- s after a switch before the distance is read
local TIMEOUT = 0.7     -- s without a new reading -> that flight master missed
local MAX_AGE_MOVING, MAX_AGE_STILL = 1.2, 6
local MAX_RMS = 12      -- yards: worse fits are not shown
local MIRROR_TRY = { 300, 600, -300, -600, 900, 0 } -- extra start heights when a fit is bad (see solve)
local FRESH = 3         -- s: a fix older than this is not used for the arrow

local lastOK = 0
local running, instanceID, mapUsed
local pool, anchors -- anchors[i] = { id, x, y, z, d, t, misses, ok }
local byNode, allList -- every flight master of this dungeon's list: byNode[nodeID] = the same records
local passive = false   -- another addon (OneForAll's dungeon map) drives the super-tracked pin: we only read along
local probeUntil, probeSeen
local passivePin, passiveSince, passiveTaken, passiveRec
local current, switchedAt, lastRead, lastReadAnchor
local moving = false
local fix -- { x, y, z, t, rms }
local walk = {} -- walking heading: last point we measured it from, and the heading
local markerAlpha, saved

local driver = CreateFrame("Frame")
driver:Hide()

local atan2 = math.atan2 or math.atan

local function isSecret(v)
	return issecretvalue and issecretvalue(v) or false
end

local function pinType()
	return (Enum and Enum.SuperTrackingMapPinType and Enum.SuperTrackingMapPinType.TaxiNode) or 2
end

function DL.Available()
	return type(C_SuperTrack) == "table" and type(C_SuperTrack.SetSuperTrackedMapPin) == "function"
		and type(C_Navigation) == "table" and type(C_Navigation.GetDistance) == "function"
		and type(MapMirrorAnchors) == "table"
end

-- the instance ID we are in (nil outside instances)
function DL.InstanceID()
	if not (IsInInstance and IsInInstance()) then return nil end
	local id = GetInstanceInfo and select(8, GetInstanceInfo())
	return tonumber(id)
end

-- does this instance have anchors to work from?
function DL.HasAnchors(id)
	local ids = id and MapMirrorAnchors and MapMirrorAnchors.maps and MapMirrorAnchors.maps[id]
	return ids ~= nil and #ids >= 4
end

local function remember()
	local s = {}
	local ST = C_SuperTrack
	if ST.GetSuperTrackedMapPin then s.kind, s.id = ST.GetSuperTrackedMapPin() end
	if ST.GetSuperTrackedQuestID then s.quest = ST.GetSuperTrackedQuestID() end
	if ST.IsSuperTrackingUserWaypoint then s.waypoint = ST.IsSuperTrackingUserWaypoint() end
	return s
end

local function restore(s)
	local ST = C_SuperTrack
	if ST.ClearSuperTrackedMapPin then pcall(ST.ClearSuperTrackedMapPin) end
	if not s then return end
	if s.kind and s.id then pcall(ST.SetSuperTrackedMapPin, s.kind, s.id) end
	if s.quest and s.quest ~= 0 and ST.SetSuperTrackedQuestID then pcall(ST.SetSuperTrackedQuestID, s.quest) end
	if s.waypoint and ST.SetSuperTrackedUserWaypoint then pcall(ST.SetSuperTrackedUserWaypoint, true) end
end

-- the arrow's marker on the screen would jump between the flight masters: hidden while we run
local function hideMarker(hide)
	local m = SuperTrackedFrame
	if not (m and m.SetAlpha) then return end
	if hide then
		if markerAlpha == nil then markerAlpha = m:GetAlpha() or 1 end
		m:SetAlpha(0)
	elseif markerAlpha ~= nil then
		m:SetAlpha(markerAlpha); markerAlpha = nil
	end
end

local function currentPin()
	local ST = C_SuperTrack
	if not (ST and ST.GetSuperTrackedMapPin) then return nil end
	local ok, kind, id = pcall(ST.GetSuperTrackedMapPin)
	if not ok or isSecret(kind) or isSecret(id) or kind ~= pinType() then return nil end
	return id
end

local function switchTo(i, now)
	current, switchedAt = i, now
	local a = anchors[i]
	if not pcall(C_SuperTrack.SetSuperTrackedMapPin, pinType(), a.id) then a.misses = a.misses + 1 end
end

local function nextIndex()
	return (current % #anchors) + 1
end

-- a flight master that never answers is swapped for the next one of the list
local function missed(a)
	a.misses = a.misses + 1
	if a.misses >= 3 and not a.ok and #pool > 0 then
		local id = table.remove(pool, 1)
		local n = MapMirrorAnchors.nodes[id]
		a.id, a.x, a.y, a.z, a.d, a.t, a.misses = id, n[1], n[2], n[3], nil, nil, 0
	end
end

-- least squares (Levenberg-Marquardt) for x, y, z from the distances; points = { { x, y, z, distance } }; returns x, y, z, rms
local function sqErr(points, x, y, z)
	local sum = 0
	for _, p in ipairs(points) do
		local dx, dy, dz = x - p[1], y - p[2], z - p[3]
		local e = math.sqrt(dx * dx + dy * dy + dz * dz) - p[4]
		sum = sum + e * e
	end
	return sum
end

function DL.Solve(points, x, y, z)
	if #points < 4 then return nil end
	local err = sqErr(points, x, y, z)
	local lambda = 1e-3
	for _ = 1, 60 do
		local a11, a12, a13, a22, a23, a33, b1, b2, b3 = 0, 0, 0, 0, 0, 0, 0, 0, 0
		for _, p in ipairs(points) do
			local dx, dy, dz = x - p[1], y - p[2], z - p[3]
			local r = math.sqrt(dx * dx + dy * dy + dz * dz)
			if r < 1e-6 then r = 1e-6 end
			local jx, jy, jz = dx / r, dy / r, dz / r
			local e = r - p[4]
			a11, a12, a13 = a11 + jx * jx, a12 + jx * jy, a13 + jx * jz
			a22, a23, a33 = a22 + jy * jy, a23 + jy * jz, a33 + jz * jz
			b1, b2, b3 = b1 + jx * e, b2 + jy * e, b3 + jz * e
		end
		-- damped: the flight masters lie nearly level, so the height alone is weakly determined
		local d11, d22, d33 = a11 * (1 + lambda) + 1e-9, a22 * (1 + lambda) + 1e-9, a33 * (1 + lambda) + 1e-6
		local det = d11 * (d22 * d33 - a23 * a23) - a12 * (a12 * d33 - a23 * a13) + a13 * (a12 * a23 - d22 * a13)
		if math.abs(det) < 1e-18 then return nil end
		local s1 = (b1 * (d22 * d33 - a23 * a23) - a12 * (b2 * d33 - a23 * b3) + a13 * (b2 * a23 - d22 * b3)) / det
		local s2 = (d11 * (b2 * d33 - a23 * b3) - b1 * (a12 * d33 - a23 * a13) + a13 * (a12 * b3 - b2 * a13)) / det
		local s3 = (d11 * (d22 * b3 - b2 * a23) - a12 * (a12 * b3 - b2 * a13) + b1 * (a12 * a23 - d22 * a13)) / det
		local nx, ny, nz = x - s1, y - s2, z - s3
		local nerr = sqErr(points, nx, ny, nz)
		if nerr < err then
			x, y, z, err = nx, ny, nz, nerr
			lambda = math.max(lambda / 3, 1e-7)
			if math.abs(s1) + math.abs(s2) + math.abs(s3) < 0.005 then break end
		else
			lambda = lambda * 4
			if lambda > 1e6 then break end
		end
	end
	return x, y, z, math.sqrt(err / #points)
end

-- your walking heading, for when neither the game nor the screen gives a facing: measured over at least 5 yards,
-- not between two fixes in a row (their few yards of noise would turn the arrow at random).
-- 0 = north, turning left (like GetPlayerFacing); world x points north and y west, so the heading is atan2(dy, dx).
local function updateWalk(x, y)
	if not walk.x then walk.x, walk.y = x, y; return end
	local dx, dy = x - walk.x, y - walk.y
	if dx * dx + dy * dy >= 25 then
		walk.facing = atan2(dy, dx)
		walk.x, walk.y = x, y
	end
end

local pts = {}
local function solve(now)
	wipe(pts)
	local maxAge = moving and MAX_AGE_MOVING or MAX_AGE_STILL
	for _, a in ipairs(anchors) do
		if a.d and a.t and now - a.t <= maxAge then pts[#pts + 1] = { a.x, a.y, a.z, a.d } end
	end
	if #pts < 4 then return end
	local x0, y0, z0
	if fix then x0, y0, z0 = fix.x, fix.y, fix.z else x0, y0, z0 = DL.center[1], DL.center[2], DL.center[3] or 0 end
	local x, y, z, rms = DL.Solve(pts, x0, y0, z0)
	-- the flight masters lie nearly in one plane, so a second answer mirrored below / above them fits almost as well
	-- (OneForAll 6.4.1, Hall of Thanes: the rooms are at z 490 - 555, the solver started at 0 and found the mirror at
	-- z -333 with 33 yards error). When the fit is bad, also start above and below and take the best.
	if not x or rms > MAX_RMS then
		for _, dz in ipairs(MIRROR_TRY) do
			local x2, y2, z2, r2 = DL.Solve(pts, x0, y0, (DL.center[3] or z0 or 0) + dz)
			if x2 and (not x or r2 < rms) then x, y, z, rms = x2, y2, z2, r2 end
		end
	end
	if not x or rms > MAX_RMS then return end
	fix = fix or {}
	fix.x, fix.y, fix.z, fix.t, fix.rms = x, y, z, now, rms
	updateWalk(x, y)
end

-- the view direction (OneForAll 6.4.0-beta16: GetPlayerFacing is hidden inside instances). The navigation arrow also
-- puts its target on the screen (C_Navigation.GetFrame, like the game's own marker): a flight master in front of the
-- camera sits left or right of the middle by the angle between the view and that flight master, whose bearing we
-- know from the position. view = camera yaw in facing terms (0 = north, turning left). t = place on the screen from
-- -1 (left edge) to 1 (right edge); tan(angle) = -t * K with K = tan(half the horizontal field of view): first from
-- the "cameraFov" setting, then learned from two flight masters seen one after the other while standing (median of
-- the last estimates).
local view = { ks = {} }
local function wrap(a)
	while a > math.pi do a = a - 2 * math.pi end
	while a < -math.pi do a = a + 2 * math.pi end
	return a
end
local function fovK()
	if view.k then return view.k end
	local fov = tonumber(GetCVar and GetCVar("cameraFov")) or 90
	return math.tan(math.rad(math.max(30, math.min(120, fov))) / 2)
end
local function screenT()
	local N = C_Navigation
	if not (N and N.GetFrame and WorldFrame) then return nil end
	if N.WasClampedToScreen and N.WasClampedToScreen() then return nil end -- behind you or off the screen
	local nav = N.GetFrame()
	if not (nav and nav.GetCenter) then return nil end
	local x, wx = nav:GetCenter(), WorldFrame:GetCenter()
	if isSecret(x) or isSecret(wx) then return nil end
	if type(x) ~= "number" or type(wx) ~= "number" then return nil end
	local s, ws = nav:GetEffectiveScale() or 1, WorldFrame:GetEffectiveScale() or 1
	local half = (WorldFrame:GetWidth() or 0) * ws / 2
	if half < 1 then return nil end
	local t = (x * s - wx * ws) / half
	if t ~= t or math.abs(t) > 0.97 then return nil end
	return t
end
-- the field of view from two readings: b1 + atan(t1 K) = b2 + atan(t2 K)
local function learnK(r1, r2)
	if math.abs(r1.t - r2.t) < 0.3 then return end
	local best, bestE
	for k = 0.4, 2.6, 0.02 do
		local e = math.abs(wrap(r1.b - r2.b + math.atan(r1.t * k) - math.atan(r2.t * k)))
		if not bestE or e < bestE then best, bestE = k, e end
	end
	if not best or bestE > math.rad(2) or best < 0.45 or best > 2.55 then return end
	local ks = view.ks
	ks[#ks + 1] = best
	if #ks > 9 then table.remove(ks, 1) end
	if #ks >= 3 then
		local c = {}
		for i, v in ipairs(ks) do c[i] = v end
		table.sort(c)
		view.k = c[math.floor((#c + 1) / 2)]
	end
end
local function readView(a, now)
	if not fix then return end
	local t = screenT()
	if not t then return end
	local b = atan2(a.y - fix.y, a.x - fix.x)
	local r = { b = b, t = t, at = now, a = a }
	local last = view.last
	if last and last.a ~= a and not moving and now - last.at < 1.0 then learnK(last, r) end
	view.last = r
	local yaw = wrap(b + math.atan(t * fovK()))
	-- smoothed a little (two flight masters seldom agree to the degree); a big turn is taken at once
	if view.yaw and now - view.at < 2 and math.abs(wrap(yaw - view.yaw)) < math.rad(60) then
		yaw = wrap(view.yaw + wrap(yaw - view.yaw) * 0.6)
	end
	view.yaw, view.at = yaw, now
end

local function step(now)
	local a = anchors[current]
	local waited = now - switchedAt
	if waited < SETTLE then return end
	local d = C_Navigation.GetDistance()
	if isSecret(d) then return end
	if type(d) == "number" and d > 0 then
		-- the arrow still shows the last flight master for a moment after a switch: wait for a different value
		local same = lastReadAnchor and lastReadAnchor ~= a and lastRead and math.abs(d - lastRead) < 0.05
		if not same then
			a.d, a.t, a.misses, a.ok = d, now, 0, true
			lastRead, lastReadAnchor = d, a
			solve(now)
			readView(a, now)
			switchTo(nextIndex(), now)
			return
		end
	end
	if waited >= SETTLE + TIMEOUT then
		missed(a)
		switchTo(nextIndex(), now)
	end
end

-- Read along while someone else drives the pin: once a flight master has been the target for a moment, the
-- distance on the arrow is its distance. (The arrow still shows the previous flight master for a moment after a
-- switch, so a value equal to the previous reading is not taken.)
local function stepPassive(now)
	local id = currentPin()
	local rec = id and byNode[id]
	if not rec then return end
	if passivePin ~= id then passivePin, passiveSince, passiveTaken = id, now, false end
	if passiveTaken or now - passiveSince < 0.15 then return end
	local d = C_Navigation.GetDistance()
	if isSecret(d) or type(d) ~= "number" or d <= 0 then return end
	if lastReadAnchor and lastReadAnchor ~= rec and lastRead and math.abs(d - lastRead) < 0.05 then return end
	rec.d, rec.t, rec.misses, rec.ok = d, now, 0, true
	lastRead, lastReadAnchor = d, rec
	passiveTaken = true
	solve(now)
	readView(rec, now)
end

local function goPassive()
	passive = true
	anchors = allList
	if saved then saved = nil end        -- the other addon owns the pin now; we give nothing back
	hideMarker(false)
	passivePin, passiveTaken = nil, false
end

local function goActive(now)
	passive = false
	anchors = {}
	for i = 1, math.min(ACTIVE, #allList) do anchors[#anchors + 1] = allList[i] end
	saved = remember()
	hideMarker(true)
	lastRead, lastReadAnchor = nil, nil
	switchTo(1, now)
end

-- an error doesn't stop it for good: it waits a second and goes on; no reading for 4 s listens afresh
local blockedUntil = 0
local hijackSince
driver:SetScript("OnUpdate", function()
	local now = GetTime()
	if now < blockedUntil then return end
	local ok, err = pcall(function()
		if probeUntil then
			local id = currentPin()
			if id and byNode[id] then probeSeen[id] = true end
			stepPassive(now)                      -- harmless, and keeps readings coming meanwhile
			if now >= probeUntil then
				probeUntil = nil
				local n = 0
				for _ in pairs(probeSeen) do n = n + 1 end
				if n >= 2 then goPassive() else goActive(now) end
				DL.mode = passive and "reading along (another addon drives the pin)" or "driving the pin"
			end
			return
		end
		if passive then
			stepPassive(now)
		else
			-- someone else took the pin from us? (the target isn't the flight master we set)
			local id = currentPin()
			if id and anchors[current] and id ~= anchors[current].id and now - switchedAt > 0.3 then
				hijackSince = hijackSince or now
				if now - hijackSince > 0.5 then
					hijackSince = nil
					goPassive()
					DL.mode = "reading along (another addon drives the pin)"
				end
			else
				hijackSince = nil
			end
			if not passive then step(now) end
		end
	end)
	if not ok then DL.lastError = tostring(err); blockedUntil = now + 1; return end
	if lastReadAnchor and lastReadAnchor.t then lastOK = math.max(lastOK, lastReadAnchor.t) end
	if not probeUntil and now - math.max(lastOK, DL.startedAt or now) > 4 then
		lastOK = now; DL.restarts = (DL.restarts or 0) + 1
		for _, a in ipairs(allList) do a.misses = 0 end
		lastRead, lastReadAnchor = nil, nil
		if passive then
			probeUntil, probeSeen = now + 0.9, {}     -- the other addon may have stopped: listen again
		else
			pcall(switchTo, 1, now)
		end
	end
end)

local motion = CreateFrame("Frame")
motion:RegisterEvent("PLAYER_STARTED_MOVING")
motion:RegisterEvent("PLAYER_STOPPED_MOVING")
motion:RegisterEvent("PLAYER_LEAVING_WORLD")
motion:SetScript("OnEvent", function(_, event)
	if event == "PLAYER_LEAVING_WORLD" then DL.Stop(); return end
	moving = event == "PLAYER_STARTED_MOVING"
end)

function DL.IsRunning() return running end

-- start for the dungeon we are in; mapID (optional) is the map the mirror shows, used for the start guess.
-- Returns true when it is running, false when it cannot run here.
function DL.Start(mapID)
	if not DL.Available() then return false end
	local id = DL.InstanceID()
	if not (id and DL.HasAnchors(id)) then return false end
	if running and instanceID == id then return true end
	if running then DL.Stop() end
	anchors, pool, byNode, allList = {}, {}, {}, {}
	for _, nid in ipairs(MapMirrorAnchors.maps[id]) do
		local n = MapMirrorAnchors.nodes[nid]
		if n then
			local rec = { id = nid, x = n[1], y = n[2], z = n[3], misses = 0 }
			byNode[nid] = rec
			allList[#allList + 1] = rec
		end
	end
	if #allList < 4 then return false end
	for i, rec in ipairs(allList) do
		if i <= ACTIVE then anchors[#anchors + 1] = rec else pool[#pool + 1] = rec.id end
	end
	-- start guess: the middle of the dungeon map (world x, y), height 0 (the mirror-image retries find the real one)
	local cx, cy
	if mapID and C_Map and C_Map.GetWorldPosFromMapPos and CreateVector2D then
		local ok, _, pos = pcall(C_Map.GetWorldPosFromMapPos, mapID, CreateVector2D(0.5, 0.5))
		if ok and pos then
			cx, cy = pos.x, pos.y
			if isSecret(cx) or isSecret(cy) then cx, cy = nil, nil end
		end
	end
	if not cx then
		local sx, sy = 0, 0
		for _, a in ipairs(anchors) do sx, sy = sx + a.x, sy + a.y end
		cx, cy = sx / #anchors, sy / #anchors
	end
	DL.center = { cx, cy, 0 }
	running, instanceID, mapUsed, fix = true, id, mapID, nil
	passive, passivePin, passiveTaken = false, nil, false
	view.yaw, view.last = nil, nil -- the learned field of view stays for the session
	walk.x, walk.y, walk.facing = nil, nil, nil
	lastRead, lastReadAnchor = nil, nil
	DL.startedAt = GetTime()
	-- First listen for 0.9 s without touching anything: if the super-tracked flight master changes by itself,
	-- another addon (OneForAll's dungeon map) is already driving it, and we read along instead of fighting it.
	probeUntil, probeSeen = GetTime() + 0.9, {}
	lastOK = GetTime()
	driver:Show()
	return true
end

function DL.Stop()
	if not running then return end
	running = false
	driver:Hide()
	if saved then restore(saved); saved = nil end
	hideMarker(false)
	fix, passive, probeUntil = nil, false, nil
end

-- the latest fix when it is fresh: x, y, z (world yards, as UnitPosition gives), the instance it belongs to, rms, age
function DL.Fix()
	if not (running and fix) then return nil end
	local age = GetTime() - fix.t
	if age > FRESH then return nil end
	return fix.x, fix.y, fix.z, instanceID, fix.rms, age
end

-- a world position (a, b) -> place on the map with this ID, as fractions, or nil when it falls outside the map
local function toMap(id, a, b, mapID)
	local ok, _, pos = pcall(C_Map.GetMapPosFromWorldPos, id, CreateVector2D(a, b), mapID)
	if not (ok and pos) then return nil end
	local mx, my
	if pos.GetXY then mx, my = pos:GetXY() else mx, my = pos.x, pos.y end
	if isSecret(mx) or isSecret(my) then return nil end
	if type(mx) == "number" and type(my) == "number" and mx >= 0 and mx <= 1 and my >= 0 and my <= 1 then
		return mx, my
	end
end

-- where the fix lies on the map with this ID: x, y as fractions of the map, or nil. The game's world vector is
-- (UnitPosition's first value, second value); the flight masters are listed in the same order as the game's own
-- data, so that order is tried first. If the place falls outside the map that way, the other order is tried and
-- remembered, in case the two are the other way round on this client.
function DL.MapPosition(mapID)
	local x, y, _, id = DL.Fix()
	if not (x and mapID and C_Map and C_Map.GetMapPosFromWorldPos and CreateVector2D) then return nil end
	local first = DL.swapped and "swapped" or "plain"
	local mx, my
	if first == "plain" then
		mx, my = toMap(id, x, y, mapID)
		if not mx then
			mx, my = toMap(id, y, x, mapID)
			if mx then DL.swapped = true end
		end
	else
		mx, my = toMap(id, y, x, mapID)
		if not mx then
			mx, my = toMap(id, x, y, mapID)
			if mx then DL.swapped = false end
		end
	end
	return mx, my
end

-- Which of several maps of the same dungeon (its floors or wings) holds the fix? Returns the map ID, or nil.
-- The map on screen (current) stays if it still holds the fix, so the mirror doesn't flip back and forth at a
-- border; otherwise the map that holds it nearest to its middle. Also settles the order of the world coordinates:
-- if no map holds the fix one way round but one does the other way, that way round is used from then on.
function DL.BestMap(list, current)
	local x, y, _, id = DL.Fix()
	if not (x and list and C_Map and C_Map.GetMapPosFromWorldPos and CreateVector2D) then return nil end
	local function scan(swapped)
		local a, b = x, y
		if swapped then a, b = y, x end
		local best, bestD, holdsCurrent
		for _, m in ipairs(list) do
			local mx, my = toMap(id, a, b, m)
			if mx then
				if m == current then holdsCurrent = true end
				local d = (mx - 0.5) ^ 2 + (my - 0.5) ^ 2
				if not bestD or d < bestD then best, bestD = m, d end
			end
		end
		return best, holdsCurrent
	end
	local swapped = DL.swapped and true or false
	local best, holdsCurrent = scan(swapped)
	if not best then
		local best2, holds2 = scan(not swapped)
		if best2 then DL.swapped = not swapped; best, holdsCurrent = best2, holds2 end
	end
	if holdsCurrent then return current end
	return best
end

-- the game's facing (radians, 0 = north, turning left) when it gives one here, else nil (hidden inside instances)
function DL.GameFacing()
	local f = GetPlayerFacing and GetPlayerFacing()
	if isSecret(f) then return nil end
	return type(f) == "number" and f or nil
end

-- the best facing we have: the game's, else the view direction from the screen, else the way you walk
function DL.Facing()
	local f = DL.GameFacing()
	if f then return f end
	if running and view.yaw and GetTime() - view.at <= 2 then return view.yaw end
	return walk.facing
end

-- /mapmirror locator: what the locator sees (English only, for reports)
function DL.Status()
	local out = {}
	local id = DL.InstanceID()
	out[#out + 1] = ("available %s, instance %s, anchors for it %s, running %s"):format(tostring(DL.Available()),
		tostring(id), tostring(DL.HasAnchors(id)), tostring(running))
	local raw = GetPlayerFacing and GetPlayerFacing()
	out[#out + 1] = ("facing: GetPlayerFacing %s (%s), used %s"):format(isSecret(raw) and "secret" or tostring(raw),
		type(raw), tostring(DL.Facing()))
	if running then
		local now = GetTime()
		for i, a in ipairs(anchors) do
			out[#out + 1] = ("%s%d: node %d  distance %s  age %s  misses %d"):format(i == current and ">" or " ", i, a.id,
				a.d and ("%.1f"):format(a.d) or "-", a.t and ("%.1fs"):format(now - a.t) or "-", a.misses)
		end
		out[#out + 1] = ("mode: %s; restarts %d, last error %s"):format(tostring(DL.mode or "listening"), DL.restarts or 0, tostring(DL.lastError))
		out[#out + 1] = ("super-tracked flight master now: %s"):format(tostring(currentPin()))
		local N = C_Navigation
		out[#out + 1] = ("view: screen %s, K %.2f (%s, cameraFov %s), yaw %s, age %s"):format(
			tostring(N and N.GetFrame and N.GetFrame() and true or false), fovK(),
			view.k and ("learned from " .. #view.ks) or "setting", tostring(GetCVar and GetCVar("cameraFov")),
			view.yaw and ("%.0f deg"):format(math.deg(view.yaw)) or "-", view.at and ("%.1fs"):format(now - view.at) or "-")
		if fix then
			out[#out + 1] = ("fix x %.1f y %.1f z %.1f  rms %.1f  age %.1fs"):format(fix.x, fix.y, fix.z, fix.rms or 0, now - fix.t)
			local mx, my = DL.MapPosition(mapUsed)
			out[#out + 1] = ("on map %s: %s (order %s)"):format(tostring(mapUsed), mx and ("%.1f, %.1f"):format(mx * 100, my * 100) or "no place on that map", DL.swapped and "swapped" or "plain")
			if C_Map and C_Map.GetMapPosFromWorldPos and CreateVector2D and mapUsed then
				for _, order in ipairs({ { "x,y", fix.x, fix.y }, { "y,x", fix.y, fix.x } }) do
					local ok, uiMap, pos = pcall(C_Map.GetMapPosFromWorldPos, instanceID, CreateVector2D(order[2], order[3]), mapUsed)
					local px, py
					if ok and pos then if pos.GetXY then px, py = pos:GetXY() else px, py = pos.x, pos.y end end
					out[#out + 1] = ("  world (%s) -> map %s: %s"):format(order[1], tostring(uiMap), px and ("%.3f, %.3f"):format(px, py) or "nothing")
				end
			end
		else
			out[#out + 1] = "no fix yet"
		end
	end
	return out
end
