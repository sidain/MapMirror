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
-- There are two ways to get the position, tried in turn (/mapmirror locator method auto|screen|distance):
--   distance: the arrow's distance to several flight masters (the method above).
--   screen:   where the arrow's marker for each flight master sits on the screen; several of them fix the camera
--             (x, y, z, yaw, pitch) and the player is found from the camera. Works without any distance reading and
--             in any dungeon, not only those with a list of anchors. See "Method 2" below.
-- "auto" starts with the method that worked last time (screen on a first run) and switches to the other one when
-- no fix has come for a while.
--
-- Runs only while the mirror is open, you are in a dungeon the locator can work in, and the option is on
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
local method, methodSince = nil, 0   -- the method driving the pin now: "distance" or "screen"
local AUTO_WAIT = 8                   -- s without a fix before auto tries the other method

local driver = CreateFrame("Frame")
driver:Hide()

local atan2 = math.atan2 or math.atan

local function isSecret(v)
	return issecretvalue and issecretvalue(v) or false
end

local function pinType()
	return (Enum and Enum.SuperTrackingMapPinType and Enum.SuperTrackingMapPinType.TaxiNode) or 2
end

local function distanceAvailable()
	return type(C_SuperTrack) == "table" and type(C_SuperTrack.SetSuperTrackedMapPin) == "function"
		and type(C_Navigation) == "table" and type(C_Navigation.GetDistance) == "function"
		and type(MapMirrorAnchors) == "table"
end

local screenAvailable -- defined with method 2 below

local function methodSetting()
	local s = MapMirrorDB and MapMirrorDB.dungeonPosMethod
	if s == "screen" or s == "distance" then return s end
	return "auto"
end

function DL.Available()
	return distanceAvailable() or (screenAvailable and screenAvailable()) or false
end

-- the instance ID we are in (nil outside instances)
function DL.InstanceID()
	if not (IsInInstance and IsInInstance()) then return nil end
	local id = GetInstanceInfo and select(8, GetInstanceInfo())
	return tonumber(id)
end

-- does this instance have anchors to work from?
-- the instances the locator can work in: those with a list of anchors (distance method) and, unless the screen
-- method is switched off, every instance (it needs only the flight masters that are in view)
local function dungeonLike()
	local kind = GetInstanceInfo and select(2, GetInstanceInfo())
	return kind == "party" or kind == "raid" or kind == "scenario"
end

function DL.HasAnchors(id)
	if not id then return false end
	local ids = MapMirrorAnchors and MapMirrorAnchors.maps and MapMirrorAnchors.maps[id]
	if distanceAvailable() and ids ~= nil and #ids >= 4 and methodSetting() ~= "screen" then return true end
	if screenAvailable and screenAvailable() and methodSetting() ~= "distance" and dungeonLike() then return true end
	return distanceAvailable() and ids ~= nil and #ids >= 4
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
	fix.x, fix.y, fix.z, fix.t, fix.rms, fix.src = x, y, z, now, rms, "distance"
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


-- =====================================================================================================================
-- Method 2: the marker on the screen.
--
-- The navigation arrow's marker sits on the screen where the super-tracked flight master is (C_Navigation.GetFrame,
-- the same frame readView uses for the facing). Every marker that is in view is a bearing: a pixel position on the
-- screen that depends on where the camera is and which way it looks. Several flight masters at once (we switch the
-- pin a few times a second) pin the camera down: x, y, z, yaw and pitch, by least squares on the pixel errors. The
-- player is the camera moved forward by the camera distance (GetCameraZoom) and down by the eye height.
-- This works without any distance, so it keeps working where C_Navigation.GetDistance gives nothing.
--
-- The idea of reading the marker's screen position this way was seen in ForeverDungeonJournal (Dungeon Journal by
-- Exehn); the code here is written for MapMirror, not copied from it. See THIRD_PARTY_LICENSES.txt.
--
-- Not shown to the solver: markers clamped to the screen edge (behind you or outside the picture). With fewer than
-- four markers in view there is no new fix; a still player keeps the last one for S_HOLD seconds.
-- =====================================================================================================================
local SCR = { reads = {}, list = {}, nodes = {}, byId = {}, tried = {}, fkList = {}, stale = 0, solves = 0 }
local S_FRAMES = 2                  -- frames to wait after a pin switch before the marker is read
local S_RMS, S_RMS_MOVING = 0.35, 0.6   -- fit limit, in screen pixels
local S_WINDOW, S_WINDOW_MOVING = 0.8, 0.3 -- s: how old a reading may be
local S_MINREADS = 4
local S_EYE = 2                     -- yards from the camera pivot down to the feet
local S_HOLD = 20                   -- s: a still player's last screen fix stays valid
local S_GAP = 0.05                  -- s between two solves
local S_CARRY = 1.5                 -- s a moving screen fix is carried on by the player's speed
local S_VIEWFOV = 6                 -- s: a screen-derived facing stays usable while standing
local floor_, cos, sin, tan, sqrt, pi = math.floor, math.cos, math.sin, math.tan, math.sqrt, math.pi

function screenAvailable()
	return type(C_SuperTrack) == "table" and type(C_SuperTrack.SetSuperTrackedMapPin) == "function"
		and type(C_Navigation) == "table" and type(C_Navigation.GetFrame) == "function"
		and type(C_Navigation.HasValidScreenPosition) == "function" and type(C_Navigation.WasClampedToScreen) == "function"
		and WorldFrame ~= nil and type(MapMirrorAnchors) == "table"
end

local function screenSize()
	local ok, w, h, s = pcall(function()
		return WorldFrame:GetWidth(), WorldFrame:GetHeight(), WorldFrame:GetEffectiveScale()
	end)
	if not ok or isSecret(w) or isSecret(h) or isSecret(s) or type(w) ~= "number" or type(h) ~= "number" then return nil end
	s = type(s) == "number" and s or 1
	if w < 1 or h < 1 then return nil end
	return w * s, h * s
end

-- focal length in the same units as the screen: like readView, cameraFov is taken as the horizontal field of view.
-- This is only the first guess; the factor SCR.fk (learned, see screenLearnF) corrects it.
local function baseF(w)
	local fov = tonumber(GetCVar and GetCVar("cameraFov")) or 90
	fov = math.max(30, math.min(120, fov))
	return (w / 2) / tan(math.rad(fov) / 2)
end

local function fkKey(w, h)
	return ("%dx%d/%s"):format(floor_(w + 0.5), floor_(h + 0.5), tostring(GetCVar and GetCVar("cameraFov")))
end

-- p = { x, y, z, yaw, pitch, fk, vx, vy, turn, tilt }: the camera (world yards, yaw 0 = world +x turning towards +y,
-- pitch up positive), the focal-length factor and, while moving, how fast the camera travels and turns.
-- r.at - now <= 0 is how long ago a marker was read. out gets the pixel errors, the squared sum is returned.
local function residuals(p, list, now, w, h, F0, out)
	local F, sum = F0 * p[6], 0
	for i = 1, #list do
		local r = list[i]
		local tau = r.at - now
		local x, y = p[1] + p[7] * tau, p[2] + p[8] * tau
		local yaw, pit = p[4] + p[9] * tau, p[5] + p[10] * tau
		local cy, sy, cp, sp = cos(yaw), sin(yaw), cos(pit), sin(pit)
		local n = r.n
		local dx, dy, dz = n[1] - x, n[2] - y, n[3] - p[3]
		local xc = dx * sy - dy * cy
		local yc = -dx * cy * sp - dy * sy * sp + dz * cp
		local zc = dx * cy * cp + dy * sy * cp + dz * sp
		local ex, ey
		if zc < 1 then ex, ey = 1e3, 1e3
		else ex, ey = w / 2 + F * xc / zc - r.px, h / 2 + F * yc / zc - r.py end
		out[2 * i - 1], out[2 * i] = ex, ey
		sum = sum + ex * ex + ey * ey
	end
	return sum
end

local FD_STEP = { 0.2, 0.2, 0.2, 1e-5, 1e-5, 1e-5, 0.02, 0.02, 1e-4, 1e-4 }
local jr, jres = {}, {}
-- Levenberg-Marquardt on the free parameters (free[j] true); p is changed in place; returns p, rms (pixels)
local function lm(p, free, list, now, w, h, F0, rounds)
	local nres = 2 * #list
	local cost = residuals(p, list, now, w, h, F0, jres)
	local idx = {}
	for j = 1, 10 do if free[j] then idx[#idx + 1] = j end end
	local n, damp = #idx, 1e-3
	for _ = 1, rounds do
		local J = {}
		for a = 1, n do
			local j = idx[a]
			local keep = p[j]
			p[j] = keep + FD_STEP[j]
			residuals(p, list, now, w, h, F0, jr)
			p[j] = keep
			local col = {}
			for i = 1, nres do col[i] = (jr[i] - jres[i]) / FD_STEP[j] end
			J[a] = col
		end
		local A, g = {}, {}
		for a = 1, n do
			A[a] = {}
			local s = 0
			for i = 1, nres do s = s + J[a][i] * jres[i] end
			g[a] = -s
			for b = 1, n do
				local t = 0
				for i = 1, nres do t = t + J[a][i] * J[b][i] end
				A[a][b] = t
			end
		end
		local stepped = false
		for _ = 1, 8 do
			local M = {}
			for a = 1, n do
				M[a] = {}
				for b = 1, n do M[a][b] = A[a][b] end
				M[a][a] = M[a][a] * (1 + damp) + 1e-12
				M[a][n + 1] = g[a]
			end
			local solvable = true
			for a = 1, n do
				local big = a
				for b = a + 1, n do if math.abs(M[b][a]) > math.abs(M[big][a]) then big = b end end
				M[a], M[big] = M[big], M[a]
				if math.abs(M[a][a]) < 1e-20 then solvable = false; break end
				for b = a + 1, n do
					local k = M[b][a] / M[a][a]
					for c = a, n + 1 do M[b][c] = M[b][c] - k * M[a][c] end
				end
			end
			if solvable then
				local d = {}
				for a = n, 1, -1 do
					local s = M[a][n + 1]
					for b = a + 1, n do s = s - M[a][b] * d[b] end
					d[a] = s / M[a][a]
				end
				local q = {}
				for j = 1, 10 do q[j] = p[j] end
				for a = 1, n do q[idx[a]] = p[idx[a]] + d[a] end
				local res2 = {}
				local c2 = residuals(q, list, now, w, h, F0, res2)
				if c2 < cost then
					for j = 1, 10 do p[j] = q[j] end
					local gain = cost - c2
					cost = c2
					for i = 1, nres do jres[i] = res2[i] end
					damp = math.max(damp / 4, 1e-9)
					stepped = gain > 1e-9 * (1 + cost)
					break
				end
			end
			damp = damp * 6
			if damp > 1e9 then break end
		end
		if not stepped then break end
	end
	return p, sqrt(cost / math.max(1, nres))
end

local STATIC = { true, true, true, true, true, false, false, false, false, false }
local STATIC_F = { true, true, true, true, true, true, false, false, false, false }
local MOVING = { true, true, true, true, true, false, true, true, true, true }

-- the player from the camera pose
local function playerFromCamera(p, zoom)
	local cp = cos(p[5])
	return p[1] + zoom * cos(p[4]) * cp, p[2] + zoom * sin(p[4]) * cp, p[3] + zoom * sin(p[5]) - S_EYE
end

-- where does the camera see this flight master? screen x, y (nil when it is behind the camera)
local function seen(cam, n, w, h, F)
	local cy, sy, cp, sp = cos(cam[4]), sin(cam[4]), cos(cam[5]), sin(cam[5])
	local dx, dy, dz = n[1] - cam[1], n[2] - cam[2], n[3] - cam[3]
	local zc = dx * cy * cp + dy * sy * cp + dz * sp
	if zc < 1 then return nil end
	return w / 2 + F * (dx * sy - dy * cy) / zc, h / 2 + F * (-dx * cy * sp - dy * sy * sp + dz * cp) / zc
end

local function savedFk(w, h)
	local t = MapMirrorDB and MapMirrorDB.screenFk
	local v = type(t) == "table" and t[fkKey(w, h)]
	return type(v) == "number" and v > 0.6 and v < 1.6 and v or nil
end

local function learnFk(w, h, v)
	if not (v > 0.6 and v < 1.6) then return end
	local ks = SCR.fkList
	ks[#ks + 1] = v
	if #ks > 9 then table.remove(ks, 1) end
	if #ks >= 3 then
		local c = {}
		for i, x in ipairs(ks) do c[i] = x end
		table.sort(c)
		local mid = c[floor_((#c + 1) / 2)]
		local close = 0
		for _, x in ipairs(c) do if math.abs(x - mid) <= 0.01 then close = close + 1 end end
		if close >= 3 then
			SCR.fk = mid
			if MapMirrorDB then
				MapMirrorDB.screenFk = type(MapMirrorDB.screenFk) == "table" and MapMirrorDB.screenFk or {}
				MapMirrorDB.screenFk[fkKey(w, h)] = mid
			end
		end
	end
end

local function cameraZoom()
	if type(GetCameraZoom) ~= "function" then return SCR.zoom or 0 end
	local ok, z = pcall(GetCameraZoom)
	if ok and not isSecret(z) and type(z) == "number" then SCR.zoom = z; return z end
	return SCR.zoom or 0
end

local function playerSpeed()
	if type(GetUnitSpeed) ~= "function" then return nil end
	local ok, s = pcall(GetUnitSpeed, "player")
	if ok and not isSecret(s) and type(s) == "number" then return s end
end

-- the last camera, moved on to now by the speed and turn rates it was fitted with
local function cameraNow(now)
	local c = SCR.cam
	if not (c and now - SCR.camAt < 2) then return nil end
	local dt = now - SCR.camAt
	return { c[1] + (SCR.vx or 0) * dt, c[2] + (SCR.vy or 0) * dt, c[3], c[4] + (SCR.wyaw or 0) * dt, c[5] + (SCR.wpitch or 0) * dt, c[6] }
end

local S_SEARCH_WINDOW = 2.0      -- s of readings a search may use (a full turn of the pin takes about that long)
local S_COARSE = 4               -- px: a search result up to this only tells where to look, it is not a fix

local TURNING = { true, true, true, true, true, false, false, false, true, true }

-- Solve for the camera from the markers read lately. One start per call while searching (a search is many starts).
-- Three situations: the camera is still (static fit over a long window), it turns or the player moves (short window,
-- turn rates and speed fitted too), or it is not known yet (search over a long window; a loose result only steers
-- the pin towards the flight masters that are in view).
local function screenSolve(now)
	local w, h = screenSize()
	if not w then return end
	local F0 = baseF(w)
	if SCR.fk == nil then SCR.fk = savedFk(w, h) or nil end
	local learning = SCR.fk == nil
	local swung = SCR.swungAt and now - SCR.swungAt < 0.6
	local turning = swung or moving
	local guess = cameraNow(now)

	local win = guess and (turning and S_WINDOW_MOVING * 1.2 or S_WINDOW) or S_SEARCH_WINDOW
	local list = SCR.list
	wipe(list)
	for _, r in pairs(SCR.reads) do
		if not r.clamped and now - r.at <= win then list[#list + 1] = r end
	end
	if guess and turning and #list < 6 then
		-- few markers in view while the camera moves: reach further back, the rate model makes up for the age
		wipe(list)
		for _, r in pairs(SCR.reads) do
			if not r.clamped and now - r.at <= 0.9 then list[#list + 1] = r end
		end
	end
	SCR.count = #list
	if #list < S_MINREADS then return end
	SCR.solves = SCR.solves + 1

	local limit = turning and S_RMS_MOVING or S_RMS
	local p, rms, free
	if guess then
		-- warm start: which parameters are free depends on how much the camera moves and how many markers there are
		local q = { guess[1], guess[2], guess[3], guess[4], guess[5], SCR.fk or guess[6] or 1, 0, 0, 0, 0 }
		if moving and #list >= 7 then free, q[7], q[8], q[9], q[10] = MOVING, SCR.vx or 0, SCR.vy or 0, SCR.wyaw or 0, SCR.wpitch or 0
		elseif turning and #list >= 6 then free, q[9], q[10] = TURNING, SCR.wyaw or 0, SCR.wpitch or 0
		else free = learning and STATIC_F or STATIC end
		p, rms = lm(q, free, list, now, w, h, F0, 25)
	end
	if not p or rms > limit then
		-- search: yaw in eighths of a turn, two tilts, three focal factors while the factor is unknown
		local k = SCR.searchK or 0
		local fks = learning and { 1, 0.9, 1.1 } or { SCR.fk }
		local starts = 16 * #fks
		local c = DL.center or { 0, 0, 0 }
		local fk = fks[floor_(k / 16) % #fks + 1]
		local q = { c[1], c[2], c[3] or 0, floor_((k % 16) / 2) * pi / 4, (k % 2 == 0) and -0.4 or 0, fk, 0, 0, 0, 0 }
		if SCR.cam then q[1], q[2], q[3] = SCR.cam[1], SCR.cam[2], SCR.cam[3] end
		local p2, r2 = lm(q, learning and STATIC_F or STATIC, list, now, w, h, F0, 40)
		if not rms or r2 < rms then p, rms, free = p2, r2, (learning and STATIC_F or STATIC) end
		SCR.searchK = (k + 1) % starts
	end
	SCR.rms = rms
	if not p then return end
	if p[6] < 0.5 or p[6] > 1.8 then return end
	-- enough room left over for the fit to mean something
	local nfree = 0
	for j = 1, 10 do if free[j] then nfree = nfree + 1 end end
	if 2 * #list - nfree < 3 then return end
	if rms > limit then
		-- a loose result: only a hint where the camera is, so the pin goes to the flight masters in view
		if rms <= S_COARSE and not guess then
			SCR.cam, SCR.camAt, SCR.coarse = { p[1], p[2], p[3], p[4], p[5], p[6] }, now, true
			SCR.vx, SCR.vy, SCR.wyaw, SCR.wpitch = 0, 0, 0, 0
		end
		return
	end
	-- the player; refuse a jump no walk explains, unless it repeats (a new, true place); the first fix must repeat too
	local zoom = cameraZoom()
	local px, py, pz = playerFromCamera(p, zoom)
	local last = SCR.last
	local speed = playerSpeed() or 15
	local jump, allow
	if last then
		allow = 4 + math.max(1.5 * speed, 3) * (now - last.t)
		jump = sqrt((px - last.x) ^ 2 + (py - last.y) ^ 2)
	end
	if not last or jump > allow then
		local c = SCR.cand
		if c and sqrt((px - c.x) ^ 2 + (py - c.y) ^ 2) <= 3 + speed * (now - c.t) then SCR.candN = SCR.candN + 1
		else SCR.candN = 1 end
		SCR.cand = { x = px, y = py, t = now }
		if SCR.candN < (last and 3 or 2) then
			SCR.cam, SCR.camAt = { p[1], p[2], p[3], p[4], p[5], p[6] }, now   -- keep tracking while it is checked
			return
		end
	end
	SCR.cand, SCR.candN, SCR.coarse = nil, 0, false
	-- the player's own velocity from the fixes of the last second, to carry a moving fix over a gap in the markers
	local hist = SCR.hist
	if not hist then hist = {}; SCR.hist = hist end
	hist[#hist + 1] = { px, py, now }
	while hist[1] and now - hist[1][3] > 1.0 do table.remove(hist, 1) end
	local pvx, pvy = 0, 0
	if moving and #hist >= 2 and now - hist[1][3] >= 0.3 then
		pvx, pvy = (px - hist[1][1]) / (now - hist[1][3]), (py - hist[1][2]) / (now - hist[1][3])
	end
	SCR.last = { x = px, y = py, z = pz, t = now }
	SCR.cam, SCR.camAt = { p[1], p[2], p[3], p[4], p[5], p[6] }, now
	if free == MOVING then SCR.vx, SCR.vy, SCR.wyaw, SCR.wpitch = p[7], p[8], p[9], p[10]
	elseif free == TURNING then SCR.vx, SCR.vy, SCR.wyaw, SCR.wpitch = 0, 0, p[9], p[10]
	else SCR.vx, SCR.vy, SCR.wyaw, SCR.wpitch = 0, 0, 0, 0 end
	if learning and #list >= 6 and free == STATIC_F and rms < limit then learnFk(w, h, p[6]) end
	fix = fix or {}
	fix.x, fix.y, fix.z, fix.t, fix.rms, fix.src = px, py, pz, now, rms, "screen"
	fix.vx, fix.vy = pvx, pvy
	view.yaw, view.at = wrap(p[4]), now
	updateWalk(px, py)
end

-- the marker of the flight master that is the target now: x, y on the screen, whether clamped; nil when none
local function readMarker()
	local N = C_Navigation
	local okF, f = pcall(N.GetFrame)
	if not okF or not f or not f.GetCenter then return nil end
	local okV, valid = pcall(N.HasValidScreenPosition)
	if not okV or isSecret(valid) or not valid then return nil end
	local okC, clamped = pcall(N.WasClampedToScreen)
	if not okC or isSecret(clamped) then return nil end
	local ok, cx, cy = pcall(f.GetCenter, f)
	if not ok or isSecret(cx) or isSecret(cy) or type(cx) ~= "number" or type(cy) ~= "number" then return nil end
	local okS, s = pcall(f.GetEffectiveScale, f)
	s = (okS and type(s) == "number") and s or 1
	return cx * s, cy * s, clamped and true or false
end

local function takeMarker(i, now)
	local x, y, clamped = readMarker()
	if not x then return false end
	local prev = SCR.lastPX
	-- the frame may still show the previous flight master for a frame: the same place twice is not taken
	if prev and prev.i ~= i and math.abs(prev.x - x) < 0.02 and math.abs(prev.y - y) < 0.02 and (SCR.retry or 0) < 3 then
		SCR.retry, SCR.stale = (SCR.retry or 0) + 1, SCR.stale + 1
		return false, true
	end
	SCR.retry = 0
	SCR.lastPX = { i = i, x = x, y = y }
	-- the same flight master a little ago, somewhere else on the screen: the camera moved or turned meanwhile
	local before = SCR.reads[i]
	if before and not before.clamped and not clamped and now - before.at < 1 and (math.abs(before.px - x) > 0.3 or math.abs(before.py - y) > 0.3) then
		SCR.swungAt = now
	end
	SCR.reads[i] = { n = SCR.nodes[i], px = x, py = y, at = now, clamped = clamped }
	return true
end

-- which flight master next: those the camera should see, least recently tried first; every fifth pick (and when the
-- camera is not known) the least recently tried of all, which is how a flight master coming into view is found
local function pickNext(now)
	local w, h = screenSize()
	local cam = cameraNow(now)
	local F = w and baseF(w) * (SCR.fk or 1)
	SCR.picks = (SCR.picks or 0) + 1
	local best, bestT, any, anyT
	for i, n in ipairs(SCR.nodes) do
		local t = SCR.tried[i] or 0
		if not anyT or t < anyT then any, anyT = i, t end
		if cam and w then
			local sx, sy = seen(cam, n, w, h, F)
			if sx and sx > 20 and sx < w - 20 and sy > 20 and sy < h - 20 and (not bestT or t < bestT) then best, bestT = i, t end
		end
	end
	if not best or SCR.picks % 5 == 0 then best = any end
	return best
end

local function screenSwitch(i, now)
	SCR.cur, SCR.frames = i, 0
	SCR.tried[i] = now
	local n = SCR.nodes[i]
	if not pcall(C_SuperTrack.SetSuperTrackedMapPin, pinType(), n.id) then SCR.pinErrors = (SCR.pinErrors or 0) + 1 end
end

local function screenStep(now)
	if not SCR.cur then
		if SCR.nodes[1] then screenSwitch(1, now) end
		return
	end
	SCR.frames = SCR.frames + 1
	if SCR.frames < S_FRAMES then return end
	local ok, wait = takeMarker(SCR.cur, now)
	if wait then return end
	if not ok then SCR.misses = (SCR.misses or 0) + 1 end
	if now - (SCR.solvedAt or 0) >= S_GAP then
		SCR.solvedAt = now
		screenSolve(now)
	end
	local nxt = pickNext(now)
	if nxt then screenSwitch(nxt, now) end
end

local function screenReset()
	wipe(SCR.reads); wipe(SCR.tried)
	SCR.cur, SCR.cam, SCR.last, SCR.cand, SCR.candN, SCR.lastPX, SCR.swungAt, SCR.hist = nil, nil, nil, nil, 0, nil, nil, nil
	SCR.searchK, SCR.rms, SCR.count, SCR.retry = 0, nil, nil, 0
end

-- reading along while another addon drives the pin: take the marker of whatever flight master it has chosen
local function screenReadAlong(now, id)
	local i = SCR.byId[id]
	if not i then return end
	if takeMarker(i, now) and now - (SCR.solvedAt or 0) >= S_GAP then
		SCR.solvedAt = now
		screenSolve(now)
	end
end

local function screenLoad()
	wipe(SCR.nodes); wipe(SCR.byId)
	local ids = {}
	for id, n in pairs(MapMirrorAnchors.nodes) do
		if n[1] and n[2] and n[3] then ids[#ids + 1] = id end
	end
	table.sort(ids)
	for _, id in ipairs(ids) do
		local n = MapMirrorAnchors.nodes[id]
		SCR.nodes[#SCR.nodes + 1] = { n[1], n[2], n[3], id = id }
		SCR.byId[id] = #SCR.nodes
	end
	screenReset()
end

DL.Internal = { lm = lm, residuals = residuals, seen = seen, playerFromCamera = playerFromCamera, SCR = SCR, baseF = baseF }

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
local screenTaken = false
local function stepPassive(now)
	local id = currentPin()
	if id and passivePin ~= id then passivePin, passiveSince, passiveTaken, screenTaken = id, now, false, false end
	-- the screen method reads the marker of whatever flight master is the target, whoever set it
	if id and not screenTaken and now - passiveSince >= 0.05 and screenAvailable() and methodSetting() ~= "distance" then
		screenTaken = true
		screenReadAlong(now, id)
	end
	local rec = id and byNode[id]
	if not rec then return end
	if passiveTaken or now - passiveSince < 0.15 then return end
	if not distanceAvailable() then return end
	local d = C_Navigation.GetDistance and C_Navigation.GetDistance()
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

local function distanceUsable() return distanceAvailable() and #allList >= 4 end

-- which method to drive: the setting, else the one that worked last time (the screen one on a first run)
local function pickMethod()
	local want, dOK, sOK = methodSetting(), distanceUsable(), screenAvailable()
	if want == "screen" and sOK then return "screen" end
	if want == "distance" and dOK then return "distance" end
	if sOK and dOK then
		return (MapMirrorDB and MapMirrorDB.dungeonPosLast) == "distance" and "distance" or "screen"
	end
	if sOK then return "screen" end
	if dOK then return "distance" end
end

local function goActive(now)
	passive = false
	saved = saved or remember()
	hideMarker(true)
	lastRead, lastReadAnchor = nil, nil
	if method == "screen" then
		screenReset()
		DL.startedAt = now
	else
		anchors = {}
		for i = 1, math.min(ACTIVE, #allList) do anchors[#anchors + 1] = allList[i] end
		switchTo(1, now)
	end
end

-- the other method takes over the pin (auto, when this one gives nothing)
local function useMethod(m, now)
	method, methodSince = m, now
	fix = nil
	DL.switches = (DL.switches or 0) + 1
	if running and not passive and not probeUntil then
		goActive(now)
		DL.mode = "driving the pin (" .. m .. ")"
	end
end

-- is there a fix this method can still stand behind? (a still player keeps a screen fix for a good while)
local function fixValid(now)
	if not (fix and fix.src == method) then return false end
	local age = now - fix.t
	return age <= FRESH or (method == "screen" and not moving and age <= S_HOLD)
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
			if id and (byNode[id] or SCR.byId[id]) then probeSeen[id] = true end
			stepPassive(now)                      -- harmless, and keeps readings coming meanwhile
			if now >= probeUntil then
				probeUntil = nil
				local n = 0
				for _ in pairs(probeSeen) do n = n + 1 end
				if n >= 2 then goPassive() else goActive(now) end
				DL.mode = passive and "reading along (another addon drives the pin)" or ("driving the pin (" .. tostring(method) .. ")")
			end
			return
		end
		if passive then
			stepPassive(now)
		else
			-- someone else took the pin from us? (the target isn't the flight master we set)
			local id = currentPin()
			local mine, since
			if method == "screen" then
				mine, since = SCR.nodes[SCR.cur or 0] and SCR.nodes[SCR.cur].id, SCR.tried[SCR.cur or 0] or now
			else
				mine, since = anchors[current] and anchors[current].id, switchedAt
			end
			if id and mine and id ~= mine and now - since > 0.3 then
				hijackSince = hijackSince or now
				if now - hijackSince > 0.5 then
					hijackSince = nil
					goPassive()
					DL.mode = "reading along (another addon drives the pin)"
				end
			else
				hijackSince = nil
			end
			if not passive then
				if method == "screen" then screenStep(now) else step(now) end
			end
		end
	end)
	if not ok then DL.lastError = tostring(err); blockedUntil = now + 1; return end
	if method == "screen" then
		if fix and fix.src == "screen" then lastOK = math.max(lastOK, fix.t) end
		if fixValid(now) then lastOK = math.max(lastOK, now - 3) end
	elseif lastReadAnchor and lastReadAnchor.t then
		lastOK = math.max(lastOK, lastReadAnchor.t)
	end
	if method and not probeUntil and not passive and fix and fix.src == method and now - fix.t < 1 then
		if MapMirrorDB and MapMirrorDB.dungeonPosLast ~= method then MapMirrorDB.dungeonPosLast = method end
	end
	if running and not probeUntil and not passive and methodSetting() == "auto" and distanceUsable() and screenAvailable()
		and now - math.max(methodSince, (fix and fix.src == method) and fix.t or 0) > AUTO_WAIT and not fixValid(now) then
		useMethod(method == "screen" and "distance" or "screen", now)
	end
	if not probeUntil and now - math.max(lastOK, DL.startedAt or now) > 4 then
		lastOK = now; DL.restarts = (DL.restarts or 0) + 1
		for _, a in ipairs(allList) do a.misses = 0 end
		lastRead, lastReadAnchor = nil, nil
		if passive then
			probeUntil, probeSeen = now + 0.9, {}     -- the other addon may have stopped: listen again
		elseif method == "screen" then
			wipe(SCR.reads); wipe(SCR.tried); SCR.cur = nil   -- stale readings go; the camera guess stays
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

-- the method driving the pin now ("distance" / "screen"), nil when not running
function DL.Method() return running and method or nil end

-- /mapmirror locator method auto|screen|distance
function DL.SetMethod(m)
	if m ~= "auto" and m ~= "screen" and m ~= "distance" then return false end
	if MapMirrorDB then MapMirrorDB.dungeonPosMethod = m end
	if running then
		local want = pickMethod()
		if want and want ~= method then useMethod(want, GetTime()) end
	end
	return true
end

-- start for the dungeon we are in; mapID (optional) is the map the mirror shows, used for the start guess.
-- Returns true when it is running, false when it cannot run here.
function DL.Start(mapID)
	if not DL.Available() then return false end
	local id = DL.InstanceID()
	if not (id and DL.HasAnchors(id)) then return false end
	if running and instanceID == id then return true end
	if running then DL.Stop() end
	anchors, pool, byNode, allList = {}, {}, {}, {}
	for _, nid in ipairs(MapMirrorAnchors.maps[id] or {}) do
		local n = MapMirrorAnchors.nodes[nid]
		if n then
			local rec = { id = nid, x = n[1], y = n[2], z = n[3], misses = 0 }
			byNode[nid] = rec
			allList[#allList + 1] = rec
		end
	end
	if screenAvailable() then screenLoad() end
	method = pickMethod()
	if not method then return false end
	methodSince, DL.switches = GetTime(), 0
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
		if #anchors > 0 then cx, cy = sx / #anchors, sy / #anchors else cx, cy = 0, 0 end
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
	screenReset()
end

-- the latest fix when it is fresh: x, y, z (world yards, as UnitPosition gives), the instance it belongs to, rms, age
function DL.Fix()
	if not (running and fix) then return nil end
	local age = GetTime() - fix.t
	local x, y = fix.x, fix.y
	if fix.src == "screen" then
		-- a still player keeps the last fix for a good while; a moving one is carried on by its own speed for a moment
		if moving then
			if age > S_CARRY then return nil end
			if fix.vx and age > 0.05 then x, y = x + fix.vx * age, y + fix.vy * age end
		elseif age > S_HOLD then
			return nil
		end
	elseif age > FRESH then
		return nil
	end
	return x, y, fix.z, instanceID, fix.rms, age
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
	if running and view.yaw and GetTime() - view.at <= ((method == "screen" and not moving) and S_VIEWFOV or 2) then return view.yaw end
	return walk.facing
end

-- /mapmirror locator: what the locator sees (English only, for reports)
function DL.Status()
	local out = {}
	local id = DL.InstanceID()
	out[#out + 1] = ("available %s (distance %s, screen %s), instance %s, usable here %s, running %s"):format(tostring(DL.Available()),
		tostring(distanceAvailable()), tostring(screenAvailable()), tostring(id), tostring(DL.HasAnchors(id)), tostring(running))
	out[#out + 1] = ("method setting %s, driving %s, last worked %s, switches %d"):format(methodSetting(), tostring(method),
		tostring(MapMirrorDB and MapMirrorDB.dungeonPosLast), DL.switches or 0)
	if running and method == "screen" then
		local now = GetTime()
		local w, h = screenSize()
		out[#out + 1] = ("screen: %d flight masters known, markers used %s, fit %s px, focal factor %s (%s), solves %d, stale %d, misses %d, pin errors %d"):format(
			#SCR.nodes, tostring(SCR.count), SCR.rms and ("%.3f"):format(SCR.rms) or "-",
			SCR.fk and ("%.3f"):format(SCR.fk) or "not learned yet", w and fkKey(w, h) or "?", SCR.solves, SCR.stale, SCR.misses or 0, SCR.pinErrors or 0)
		local on = 0
		for _, r in pairs(SCR.reads) do if not r.clamped and now - r.at <= S_WINDOW then on = on + 1 end end
		out[#out + 1] = ("screen: %d markers on screen in the last %.1f s, camera zoom %s"):format(on, S_WINDOW, tostring(SCR.zoom))
	end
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
