-- MapMirror - a second, scalable copy of the world map.
-- Copyright (C) 2026 Robert
-- SPDX-License-Identifier: GPL-3.0-or-later

-- Your own dungeon and raid entrances for the mirror. Used only for a map that neither the game nor Questie
-- (see Entrances.lua) has any for. One line per door:
--
--   { map = "Westfall", x = 43.0, y = 72.0, name = "The Deadmines" },
--   { map = "Burning Steppes", x = 34.0, y = 85.0, name = "Molten Core", raid = true },
--
-- map: a zone's name as the game spells it, or its uiMapID. x, y: the place on that zone's map, in percent
-- (what TomTom / /mapmirror where print). raid = true draws the raid icon; without it the raid list in
-- Entrances.lua decides by the name.
MapMirrorEntranceData = {
}
