# MapMirror

A second copy of the world map you can shrink, fade and toggle with a key.
Built on Blizzard's own secondary map frame (`BattlefieldMapFrame`), so it follows
your zone automatically and Blizzard keeps the frame itself working.

## Install
Copy the `MapMirror` folder to `World of Warcraft/<client>/Interface/AddOns/`.

TOC note: the `## Interface:` line lists the live (12.x) versions plus 16001, the number
HandyNotes uses for the forever client. If the AddOns screen still marks it out of date,
run `/mapmirror debug`, read the `TOC` number it prints, add it to the `## Interface:`
line (comma separated), or tick "Load out of date AddOns".

## Use
- Key Bindings > AddOns > MapMirror > **Toggle MapMirror**
- `/mapmirror` (or `/mm`) toggles, `/mapmirror config` opens the settings, which now live under **Options > AddOns > MapMirror** (the old pop-up window is gone). The **MapMirror** page holds the general options (window, what is on the map,
  unexplored areas); nested under it are a page each for **Naowh Forever** (route line, gather icons, gather buttons),
  **OpenMap** (friends, guild, dungeon floors, bosses) and **Other addons** (Questie / GatherMate icons, HandyNotes,
  TomTom, Veilmap). `/mapmirror config naowh|openmap|addons` opens one of them directly
- `/mapmirror scale 0.8` · `/mapmirror opacity 60` · `/mapmirror click on|off` · `/mapmirror poi on|off` · `/mapmirror clamp on|off` · `/mapmirror group on|off` · `/mapmirror dungeon on|off` · `/mapmirror fog on|off` · `/mapmirror dim on|off|40` · `/mapmirror marker on|off` · `/mapmirror locator on|off` · `/mapmirror route on|off` · `/mapmirror gather on|off` · `/mapmirror openmap ...` · `/mapmirror where` · `/mapmirror status` · `/mapmirror reset`
- Moving it: right-click the small "Battlefield Minimap" tab above the map, untick **Lock**, then press and
  hold the left button on the tab, drag, and release to drop. (Blizzard's own "click to pick up, click again to
  drop" behaviour is replaced because it fights the screen clamp.)
  By default the map can't be dragged off the screen, and scaling it up near an edge pulls it back
  in. Untick **Keep on screen** in the options page (or `/mapmirror clamp off`) to allow it.

## Points of interest
The **Points of interest** toggle (options page or `/mapmirror poi`) switches Blizzard's own
POI layers on the mirror: area POIs (town services such as inns and mailboxes, when the map is
showing a place that has them), event POIs, gossip icons, flight points, pet tamers, dungeon and
Delve entrances, dig sites. Delve entrances are added by MapMirror since Blizzard's secondary
map doesn't include them. Turning it off leaves everything else (you, group, quests, ...) alone.

## What's on it
Everything Blizzard's secondary map already shows (you, group, flight points, Blizzard POIs,
vignettes, dig sites, dungeon entrances, ...) plus, added by this addon: quest
markers (blobs, quest POIs, quest givers, bonus objectives, tracked content, waypoint)
and world quests. Quest-giver / tracked-content visibility follows your main map's
Tracking filters.

### Buttons, keep-me-centered, margin, boss size
- **Buttons** (Options > MapMirror > Naowh Forever page, "Buttons"): herb, ore, center on me, keep me centered, and the
  dungeon floor arrows each have their own tick for being on the mirror or not. Size and corner apply to the row.
- **Keep me centered**: the button on the mirror (or the tick, or `/mapmirror follow on|off`) keeps the view on you.
  When you drag or zoom the map yourself it waits **followTimeout** seconds (default 15; slider 3 - 120, or type any
  number in the box; `/mapmirror follow 20` sets it) and then goes back to you.
- **Margin** (General page, `/mapmirror margin 10`): how far past each edge of the map you can pan, as a percentage
  of the map. Default 10. The slider goes 0 - 100, the box takes any number. It works by widening the pan limits of
  the mirror's scroll container; `/mapmirror margin` prints what the game's own limits are.
- **Margin background** (General page, `/mapmirror bg on|off|<percent>|#rrggbb`): the empty space past the map's edge is filled
  with a colour instead of showing the game through it. Tick, colour swatch and opacity slider sit under the Margin slider.
  It is drawn behind the map, so it never covers anything, and it fades with the mirror's own Opacity. Opacity 0 shows nothing.
- **Boss marker size** (OpenMap page, `/mapmirror boss 1.5`): the skulls on a dungeon floor, 1 = 14 pixels.
- Every slider on every page now has a text box next to it. The box takes numbers above the slider's end too.

### Herbs and ore from GatherMate2
Under Options > AddOns > MapMirror > Naowh Forever, **Gather icons > Source** picks who supplies the herb and ore
spots: Naowh Forever's Glimmer, GatherMate2, or Automatic (Naowh if it is loaded, else GatherMate2). With GatherMate2
the mirror reads its saved nodes for the zone it shows (herbs and ore) and draws a coloured disc with the node's
picture; the Herbs / Ore switches, the icon size and the two buttons on the mirror work the same. GatherMate's own
herb and ore icons that also arrive through "Addon icons" are left out then, so nothing is drawn twice (its fishing,
gas and treasure icons still come through Addon icons). `/mapmirror gathermate` prints what the source sees; send that
if no nodes show.

### Pin lists: tick, size and opacity for every icon (0.29)
The **Questie**, **Naowh Forever**, **OpenMap / OpenMapPlus**, **OneForAll**, **GatherMate2**, **HandyNotes** and **Other addons**
pages each end in a list of the icons that addon puts on the mirror. Every row has:
- a **tick**: show it or not,
- a **Size (x)** slider and number box: a multiplier on top of the icon's normal size (0.2 - 4; the box takes more),
- an **Opacity (%)** slider and number box (0 - 100).
Changes show at once on the open mirror. Above each list: **Show all**, **Reset size and opacity** (for the rows in that list) and
**Refresh list**. Rows: Questie, GatherMate2 and other addons' icon kinds (they appear once the mirror has drawn them; Questie's
have plain names such as "Quest available"), HandyNotes plugins, herbs / ore / the route line (Naowh Forever, GatherMate2),
friends / guild / boss markers (OpenMap), flight masters / zeppelins / ships / the tram / zone crossings (OneForAll). Questie and
GatherMate2 also have a switch for all of their icons. Settings are saved in `MapMirrorDB.pinStyle`.
Notes: sizes multiply the existing global sizes (gather icon size, flight master size on General, boss size is the boss row itself);
HandyNotes pins are resized and faded from outside, so a plugin that redraws its pins resets them for a moment before MapMirror
applies the setting again.

### Choosing single kinds of icons (`/mapmirror types`)
Options > AddOns > MapMirror > Other addons > **Icon kinds** (inline in the page; `/mapmirror types` opens it) lists every kind of
icon the mirror has copied from other addons (Questie's available / complete / object icons, GatherMate's, Naowh's,
whatever registers with HereBeDragons), grouped by addon and with a small picture and the number on the zone shown,
each with a tick. HandyNotes plugins are listed the same way on the HandyNotes page, GatherMate2's kinds on the GatherMate2 page. A kind only appears once the mirror has drawn it, so open the mirror
on a zone first. "Show all" clears the list. Naowh's route line and gather icons, TomTom, and the landmarks below
have their own switches on their own pages. HandyNotes plugins are filtered by the name HandyNotes gives its pins;
if a plugin stays after you untick it, tell me which one.

### OneForAll landmarks
**Show OneForAll's landmarks** (Other addons page, `/mapmirror landmarks on|off`, off by default) draws OneForAll's
flight masters, ships and zeppelins, the Deeprun Tram and zone crossings, each kind with its own tick. Flight masters
have a size slider of their own (`lmFlightSize`); the other landmarks share a second one. OneForAll keeps this data private, so the data (and the icons) are copied into MapMirror
(`LandmarkData.lua`, `Art/`); OneForAll doesn't have to be installed. Dungeon entrances are not copied: the game's own
points of interest already show them.

### Your position inside dungeons (flight-master trick)
The game hides where you are inside the older dungeons, so the arrow used to sit still or stay hidden. With
**Work out my position inside dungeons** on (options page, or `/mapmirror locator on` / `off`) MapMirror does what
OneForAll's dungeon map does: it points the game's waypoint arrow at faraway flight masters in turn and works out
where you are from them. That place goes onto the mirror's dungeon map as your arrow. There are two ways to read
the flight masters, and MapMirror has both:
- **distance** (OneForAll's way): the distance the arrow shows to each of a few flight masters; where you are follows
  from those distances. It needs `C_Navigation.GetDistance` to answer inside the dungeon and a dungeon that
  `DungeonAnchors.lua` lists.
- **screen**: where the arrow's marker for each flight master sits on your screen. Every marker in view is a bearing,
  four or more of them fix the camera (x, y, z, which way it looks and tilts), and you are the camera moved forward by
  the camera distance. It needs no distance reading and works in any dungeon or raid, listed or not. The camera's
  field of view is learned and saved (`MapMirrorDB.screenFk`). It needs about four flight masters in view; a still
  player keeps the last fix for 20 s, a moving one is carried on by his own speed for 1.5 s.
- `/mapmirror locator method auto | screen | distance`. **auto** (the default) starts with the method that worked
  last time (screen on a first run) and tries the other after 8 s without a fix. The arrow's direction is the game's facing if it gives one, else the camera
direction read from the screen, else the way you are walking.
- It only runs while the mirror is open and you are in a dungeon or raid (the screen method), or in one that `DungeonAnchors.lua` lists (the distance method).
- While it runs it borrows the game's super-tracked pin and hides its marker on the screen, and gives both back
  when it stops (mirror closed, dungeon left, option off). A tracked quest or waypoint arrow is paused meanwhile.
- If OneForAll's dungeon map (or its mini map) is open, it already drives the super-tracked pin. MapMirror notices that in its first second and reads the distances along with it instead of fighting it; with OneForAll closed, MapMirror drives the pin itself.
- In a dungeon with several floors or wings (Maraudon, Uldaman, ...) the mirror now switches to the map that holds your position, once the locator has one.
- Where the client has no dungeon map to put the position on (the mirror then shows a picture of the dungeon over another map), MapMirror asks the client for every map it knows a world area for inside the dungeon and uses the one holding your position; the report lists them. The dungeon pictures from OneForAll's own dungeon map are not used: their data is shared with OneForAll by its author's private agreement and can't be copied.
- `/mapmirror locator` (on its own, it only reports and changes nothing) prints what it sees (which flight master it is on, distances, fit error, the place on the
  map). Send that if the arrow is wrong or missing.
- This gives your own position only; party members' dots in dungeons are still hidden, because the game gives no
  way to read where they are.
- Credit: the distance method, `DungeonLocator.lua` (its first half) and `DungeonAnchors.lua` come from OneForAll (by Smoergi,
  GPL-3.0-or-later). If you ever share MapMirror with these files in it, it has to be released under the GPL too.
  The idea of reading the markers' place on the screen was seen in ForeverDungeonJournal (Dungeon Journal, by Exehn);
  the screen method's code in `DungeonLocator.lua` was written for MapMirror, not copied.

### Icons from other addons (Questie, GatherMate, Routes, ...)
Town services (mailbox, inn, bank, ...), quest givers and similar markers on the real map are usually not
Blizzard POIs at all: addons such as Questie draw them through the HereBeDragons library. An icon like that
can only exist on one map, so MapMirror draws a *copy* of each icon that belongs to the zone the mirror is
showing (same picture, same position, and hovering forwards to the original icon's tooltip). It never takes
the icon away from the main map. Clicking those copies does nothing; use the main map for that.
Copies are never drawn smaller than a readable 14px (Questie sizes its icons from the main map's zoom).
Switch it off with **Addon icons** in the options page. Icon libraries are recognised by what they contain, not by their name, so private or renamed copies work too.
Questie 12.9 and newer keep their HereBeDragons copy as a Questie module instead of registering it with LibStub;
MapMirror reads it from there.
If icons are missing, `/mapmirror icons` lists the libraries it found and follows the icons
through each step (registered, on this map, something to draw, inside the map, size) and says where they drop out.

### Naowh Forever gather icons (optional; used automatically if Naowh Forever: Quality of Life is loaded)
The herb and vein icons Naowh's Glimmer puts on the minimap (a ring around the Find Herbs / Find Minerals icon)
are drawn on the mirror too, at every spot Glimmer knows for the zone the mirror is showing. Only Glimmer's
*data* is used (where nodes grow, the skill each needs, the skill-up tiers); what shows is decided by
MapMirror's own settings, not Naowh's, so you can switch them independently of Naowh.
- **Herbs** and **Ore** each have their own switch: options page, or `/mapmirror gather herbs on|off` and `/mapmirror gather ore on|off`.
- **Colour by skill-up chance** rings each icon orange / yellow / green / grey (or red when you lack the skill)
  from your own skill; off gives one colour per kind (`/mapmirror gather colours on|off`).
- **Gather icon size** (`/mapmirror gather size 1.2`, 1 = Naowh's default minimap size); **Gather icons** is the master switch (`/mapmirror gather on|off`).
- **Buttons on the map:** two small buttons (herb, ore) sit on a corner of the mirror and switch those icons on and
  off with a click (lit = shown, grey = hidden). Their size, which corner they hug and how far in from it they sit
  are set under Options > AddOns > MapMirror; `/mapmirror gather buttons on|off` hides or shows them.
- All spots are shown, not only for your professions. A zone can have several hundred; lower the size if it gets crowded.
- In combat the icons are held back and drawn when it ends (Glimmer can't unpack its spot data in combat).
- `/mapmirror status` prints the switches and how many spots the current map has.

### HandyNotes and TomTom (optional; used automatically if loaded)
- **HandyNotes:** every plugin's icons show on the mirror, with tooltips and right-click
  menus. It reuses HandyNotes' own map provider, so new plugins just work. Creating or
  dragging notes is done on the main map (don't ctrl+shift-drag notes on the mirror).
- **TomTom:** waypoints in the zone the mirror is showing appear as pins. Click a pin to
  point the arrow at it, right-click to remove it. TomTom's world-map modifier + right-click
  on the mirror (default Ctrl+right-click) creates a waypoint. Waypoints in other zones
  don't show (the mirror follows your current zone).
- Both can be switched off in `/mapmirror config`.

## Route line (Naowh Forever Journeys)
When Naowh Forever's **Journeys** (Route Planner) is planning a route to your waypoint, the mirror draws the same
dotted line: your walk in Naowh's blue, then each leg after it in its own colour (flights, ships, trams, portals).
Naowh only draws that line on the main map, so MapMirror reads the route's points from Journeys
(`NaowhForever.Journeys.Guide.Points()`) and draws its own dots; nothing is taken from the main map. It redraws as the
route or your position changes, and does nothing when there is no route or Naowh Forever isn't loaded.
Switch it off with **Route line** in the options page or `/mapmirror route on|off`.
Dot size, spacing (down to 0.2x, five times as many dots) and colours (walking part, and flights/ships/portals) are in **Route line: colour, size, spacing...**
in the options page, or `/mapmirror route config`. Colours left on auto follow Naowh's theme and per-kind colours. Route points in another
continent than the one the mirror is showing are skipped.


## Fog of war (unexplored areas)
The forever client hides the parts of a zone you haven't explored and gives addons no data to draw them, so
the picture of the undiscovered parts has to ship inside an addon. MapMirror doesn't carry that data.
Pick who draws unexplored areas on the mirror: the **Unexplored areas** drop-down in the options page lists
what's installed, or `/mapmirror fog veilmap|openmap|naowh|questie|dim|off`.

- **OpenMap**: see "OpenMap" below.
- **Veilmap** (default): its tinted fog is drawn on Blizzard's secondary map, which the mirror is built on. MapMirror
  flips Veilmap's "Battlefield Map" fog switch; colour and opacity are set in Veilmap's own options.
- **Built-in dimming**: see below, no other addon needed.
- **Naowh Forever / Questie**: listed when installed, but **not hooked up yet**. Naowh Forever's code isn't open and
  I found no unexplored-area drawing in Questie. `/mapmirror fogprobe` lists what they expose that looks fog-related
  (and which fog-looking providers the main map and the mirror have) so a hook can be written from real names.
- **Off**: no tint from MapMirror or Veilmap's battlefield fog.

`/mapmirror status` shows whether Veilmap is there and whether it has fog data for the zone being shown.

### Veilmap re-centering the main map
Veilmap puts the main (M) world map back at the screen centre every time it opens or resizes. **Stop Veilmap
re-centering the main map** (options page, or `/mapmirror mainmap on|off`, on by default) replaces just that
one Veilmap function, so Blizzard's normal placement applies; Veilmap's scale, fade and fog are untouched.
Veilmap's own drag-to-remember position no longer takes effect while this is on.

### Built-in dimming (no addon, approximate)
**Dim unexplored areas (built-in)** (options page, or `/mapmirror dim on|off`, `/mapmirror dim 40` for the
strength in percent) needs no other addon. The client only reports the areas you *have* explored (as overlay
pictures that Blizzard's own layer draws); it never gives the outline of the ones you haven't. So this lays a flat
dark tint over the whole map, *under* Blizzard's explored-area layer, and the explored overlays show through at
full brightness. Because it can't know the outlines: land, ocean and gaps that no overlay covers are dimmed
too, even in a fully explored zone, and maps with no explored overlay at all (cities, dungeons, a zone you have
never entered) are left alone. It is off by default. Choosing it turns Veilmap's mirror fog off so they don't stack.
Quest area highlights and everything else stay above the tint.

## Blizzard icons page (0.30)
Options > AddOns > MapMirror > **Blizzard icons** lists the game's own icons on the mirror, each kind with a tick, a **Size (x)**
slider and an **Opacity (%)** slider (and number boxes), like the other pin lists: town and zone icons (inn, mailbox ...), event
icons, gossip, flight points, pet tamers, dungeon / raid entrances, Delve entrances, dig sites. The **Points of interest** switch
is still the master switch (it is on this page too). Size and opacity reach the game's pins from outside, so a pin the game
redraws resets for a moment before they are applied again. Layers the main map has beyond these eight follow the master switch only.

## Dungeon and raid entrances (0.30)
Questie draws no entrances, and on some clients the game's own entrance layer has nothing for a zone, so MapMirror can draw them
(Options > Blizzard icons > Added by MapMirror, `/mapmirror entrances [on|off]`). Where they come from, first match wins:
1. the game's own list (`C_EncounterJournal.GetDungeonEntrancesForMap`): then Blizzard's entrance layer draws them (and MapMirror
   adds nothing) while that layer is ticked on the Blizzard icons page;
2. **Questie's zone database** (`ZoneDB`, read at run time, nothing copied);
3. `EntranceData.lua`: your own list, one line per door (format in the file).
Icons are the game's Dungeon / Raid pictures where the client has them, else MapMirror's own (`Art/entrance_dungeon.tga`,
`entrance_raid.tga`). Raid or dungeon is told from the instance's name. `/mapmirror entrances` prints what each source has for the
map on the mirror; send that if doors are missing or in the wrong place.

## Caves and mines (0.30)
Out in the world the game keeps the zone's map for you even in a cave or mine that has a map of its own. With **Caves and mines**
on (Options > General, `/mapmirror caves on|off`) MapMirror looks for a dungeon-type or "micro" map named like the sub-zone you
stand in (and belonging to the zone), and shows it. A dungeon-type map is used straight away; a micro map only while you are indoors
or on its patch of the zone, so a town with a micro map is not swapped for it. `/mapmirror caves` prints the sub-zone, what it
found under that name and why it did or didn't switch.

## Dungeons and other instances
The mirror shows the map for wherever you stand, and switches when you change floors (checked every half
second and on zone/indoor events).

Some clients, including the forever client in classic dungeons (Wailing Caverns, ...), tell addons there is
*no map* for a player inside an instance, so the game falls back to the world map. The instance's number is
still known, so MapMirror finds the dungeon's own map in the game's map data, with no dungeon addon involved:
first by the instance each dungeon map belongs to, then (for the "hidden" maps that aren't linked into the
world map) by matching every map the game knows on the dungeon's name and type (**Dungeon maps (instances)**, or `/mapmirror dungeon on|off`). If a dungeon has several
floors, it can't tell which one you are on without a position, so it shows the lowest-numbered floor that
has art.

**Your position:** Blizzard's arrow needs a position the client often withholds inside instances. When the
map can't say where you are, MapMirror tries to work it out from your world coordinates and draw its own
rotating arrow (**Position marker (instances)**, or `/mapmirror marker on|off`). On clients that also hide
world coordinates inside instances (the forever client does: `/mapmirror where` shows `nil, nil`), there is
no position to draw, so no arrow is shown rather than a wrong one.

`/mapmirror where` shows what the client reports for your location, and `/mapmirror status` shows whether the
mirror is shown, where it is, and any map the client refused to show. Include both in bug reports.

If the game refuses to show a map on the mirror, MapMirror says so once in chat, remembers it, and uses the
game's own choice instead. Blizzard opens the mirror from its zone-change handler only *after* switching maps, so
if that switch fails the mirror used to stay hidden without a word; MapMirror now opens it anyway when its
setting says it should be open.

## OpenMap (optional)
[OpenMap](https://github.com/openmap-world/openmap) is an open-source world-map addon for WoW Forever. It publishes its
code and data as the global `OpenMap`, and MapMirror reads three things from it. Each can be switched off, and
anything missing is skipped, so an OpenMap update that changes its internals costs that one option, not the addon.
(These are OpenMap's internals, not its public `OpenMapAPI`, which has no friends or fog data.)

### Friends and guild
Friends and guild members who use OpenMap and have **Share where you are** on show as class-coloured dots, with
name, level, class and zone in the tooltip. MapMirror listens for the same location messages (`OpenMapLoc`) that
OpenMap does, so **OpenMap doesn't have to be installed on your side**, only on theirs. Like OpenMap: guild
messages only from your guild, whispers only from friends (Battle.net friends too, same faction); a dot goes after
150 seconds without word; people in your party/raid are left to Blizzard's own dots; sharing nothing means no dot
(OpenMap's "zone badges" for people who don't share are not drawn).
Settings panel: **OpenMap: friends / guild on the map**, or `/mapmirror openmap friends|guild on|off`.

### Fog of war (unexplored areas)
OpenMap ships the pictures of every zone's explored-area pieces. MapMirror takes the ones the client doesn't list
as explored and draws them dimmed, under Blizzard's explored layer, so explored areas keep full brightness and
unexplored ones show their terrain darkened (also in a zone you've never entered, which the built-in dimming can't
do). Pick it with the **Unexplored areas** button (it appears once OpenMap is loaded) or `/mapmirror fog openmap`;
the strength is the same `/mapmirror dim 40` setting. Maps OpenMap has no data for (cities, dungeons) are left alone.

### Dungeon maps
Inside a dungeon or raid, if OpenMap has floor pictures for it (Blizzard's maps, the maps drawn for Forever's own
dungeons, or ones built from the minimap, in OpenMap's own order and honouring its "from the minimap" setting),
they're drawn over the whole mirror, with boss markers (skulls, tooltip = boss name). Without a position inside
instances the floor is picked from the sub-zone you're in, and **< >** arrows at the top of the mirror switch floor
(shown for dungeons with more than one). This covers whatever the mirror would otherwise show (the world map, in
instances the client has no map for), so world-map icons don't clutter a dungeon. Your own arrow and group dots stay on top.
Settings panel: **OpenMap dungeon maps**, or `/mapmirror openmap dungeon|bosses on|off`.

**Dungeon maps from** (a drop-down on the OpenMap page, under Dungeons, or `/mapmirror openmap maps auto|openmapplus|openmap|dj|client`) picks where the
dungeon pictures come from: *Automatic* (the default: OpenMap / OpenMapPlus, Dungeon Journal where those have no bosses, then the
game's own map), *OpenMapPlus*, *OpenMap*, *Dungeon Journal*, or *Game's own map* (nothing drawn over it). A fixed choice uses only
that source; if it has nothing for a dungeon, the game's own map shows. It is separate from the OpenMap / OpenMapPlus *Source* setting
below, which still decides the fog of war.

### Dungeon Journal (optional)
[Dungeon Journal](https://www.curseforge.com/wow/addons/dungeonjournal) (the Forever build, `ForeverDungeonJournal`) has its own
map pictures and boss positions for the dungeons it covers, including Forever's new ones. MapMirror reads them from
Dungeon Journal's loaded data at run time (nothing of it is copied into MapMirror). It steps in for a dungeon only when
OpenMap has **no boss list** for it, for example The Drowned City, or has no map for it at all. In that case Dungeon
Journal's own picture is drawn as well as its skulls, because its boss positions are fractions of its own art and would
not line up on OpenMap's. Where OpenMap has bosses for the dungeon, nothing changes. Floors are picked from the
sub-zone name as before, and the **< >** arrows work for it too.
Switch it off with **Dungeon Journal's map and bosses where OpenMap has no bosses** in the options page or
`/mapmirror openmap dj on|off`. Dungeon Journal's floors that are built from the client's tile pictures are drawn
without Dungeon Journal's small patch pictures.

`/mapmirror openmap` prints what OpenMap offers here (version, people heard from, unexplored pieces on this map,
floors for this instance); include it in bug reports.

## Party / raid members
**Show party / raid members** (options page, or `/mapmirror group on|off`) drives Blizzard's own
"Show party members" option for the mirror, so it can't silently stay off.

## If something is missing
`/mapmirror pins` refreshes every layer on its own (so a hidden Lua error is reported) and compares what
the mirror is drawing with the main world map, listing any kind of pin the main map has that the mirror
doesn't. Open the main map on the same zone first. Please include its output with bug reports.

`/mapmirror debug` lists every layer it added or skipped, plus the client build.
A layer Blizzard renamed or removed is skipped, not an error.


## 0.28.0
Flight master size reaches addon (Questie ...) icons: tick **Flight master size** on a kind in Other addons > Icon kinds
(kinds whose picture is named flight / taxi are ticked for you). The list shows file names where the game can give them.

## 0.27.1
Keep me centered and the center button widen the pan margin to at least 50%, so you can be centered near the map's edge
(with the default 10% the arrow stayed off center there).

## 0.27.0
The icon types list is inline (no pop-up); HandyNotes has its own page. The flight master size now also catches any pin
whose template or picture says flight / taxi, and `/mapmirror flight` lists every kind of pin on the mirror.

## 0.26.0
The route line's settings are inline on Options > General (no pop-up; `/mapmirror route config` opens that page). A gear
button on the mirror, top left by default, opens the settings; its corner, offsets and size are under General > Settings
button.

## 0.25.0
Options: General holds the route line, gather icons and buttons; a **Sources** page (after General) holds every
drop-down that picks a source; OneForAll, Veilmap and GatherMate2 have pages of their own. `/mapmirror flight` reports
what is sizing the flight master icons.

## 0.24.2
Options: wider window; **General** is its own page under MapMirror (Misc merged into it); a **Change log** page. The
flight master icon size (Options > General) applies to the game's own flight master pins, OneForAll's landmarks and
other addons' flight master icons alike.

## 0.18.0

- **Boss markers** are now children of the dungeon floor picture instead of separate pins, so they can't end up hidden under
  it. Dungeon Journal is asked for the current dungeon directly (`CurrentDungeon()`), then by instance ID and by name, and its
  boss list is read more loosely. Bosses placed by hand with `/openmap bosses` are shown too.
  If a dungeon still has none, `/mapmirror bosses` in it prints exactly what was found (paste it into a bug report).
- **Maximum zoom**: Options > General has a slider and a number box (1 or more, times the game's own zoom limit, default 3);
  `/mapmirror zoom 3` does the same.

- **Buttons**: a "center on me" button joins the herb and ore buttons. All of them now hang from one anchor (corner, in from
  the side, in from the top / bottom, size) and each group can be switched off in Options > Naowh Forever (Buttons).
  `/mapmirror center` does the same from chat.
- **Party dots on top**: the party / raid dots get a stacking level above every other pin (Options > General, "Party dots on top of everything").
- **Misc** options (now at the end of Options > General): bag bar size, a multiplier on its Edit Mode size (slider and a number box that takes any value; `/mapmirror bagscale 1.5`), and the
  "stop Veilmap re-centering the main map" switch moved here from Other addons.
- **Fake positions hidden in dungeons**: where the game has no real map of the dungeon, your arrow, the party dots and OpenMap
  friends are hidden until the position has been seen to move with you (Options > General; `/mapmirror position` says why).
- Fixed ADDON_ACTION_BLOCKED (SetPassThroughButtons) from pins acquired in combat: pins skip that call in combat and the OpenMap people dots are left alone then.
- OpenMap friend / guild dots are drawn above every other pin too (just under the party dots); same switch as the party dots.
- Fixed: error every tick from the position check (a lost second return value), which also stopped the arrow being hidden in instances. Extra zoom steps and the party-dot switch are now written through securecallfunction so the game never reads tainted values from them (the SetPassThroughButtons block on quest pins).
- Taint hunting: nothing MapMirror remembers is written into the game's zoom container any more, and with Maximum zoom at 1 the
  game's zoom code isn't hooked at all. To see exactly what taints the map (ADDON_ACTION_BLOCKED on SetPassThroughButtons /
  SetPropagateMouseClicks): `/console taintLog 2`, reproduce it, then read `Logs/taint.log` in the WoW folder.

## License
MapMirror is free software under the **GNU General Public License, version 3 or (at your option) any later version**
(GPL-3.0-or-later); see `LICENSE`. It contains code and data from OneForAll, QuestieDB/Questie and Carbonite, all
GPL-3.0-or-later or GPL-3 compatible; `THIRD_PARTY_LICENSES.txt` lists what comes from where. MapMirror is
distributed without any warranty.

## OpenMap and OpenMapPlus
The fog of war pictures, dungeon floors and boss markers can come from either **OpenMap** or **OpenMapPlus** (its fork). Options >
AddOns > MapMirror > **OpenMap / OpenMapPlus** > Source: *Automatic* (OpenMapPlus if it is loaded, else OpenMap), *OpenMapPlus* or
*OpenMap*; `/mapmirror openmap source auto|openmap|openmapplus`. Pick *Unexplored areas: OpenMap / OpenMapPlus* on the General page
for the fog. OpenMapPlus's painted dungeon floors are drawn too. OpenMapPlus doesn't share players' places, so the friends / guild dots
still only show people who run the original OpenMap. `/mapmirror openmap` prints which one is in use.

## 0.31: precedence, detected addons, per-addon ticks
- **Sources page** now starts with **Addons MapMirror found** (what is loaded) and **Order of precedence** (Up / Down). When two
  sources draw the same flight master, dungeon / raid door or herb / ore node at the same place, the higher one keeps its icon and the
  lower one's pin is hidden. Icons from one source never hide each other; icons nobody else draws are never hidden. Default order:
  Blizzard, Naowh Forever, Questie, HandyNotes, OneForAll, GatherMate2, other.
- The single "Icons from other addons" switch is gone. Each addon's page has **Use <addon>'s icons** (Blizzard, Naowh Forever, Questie,
  HandyNotes, GatherMate2, OneForAll, TomTom; every other addon that has drawn icons gets a tick on Other addons). Doubles are allowed.
- **Doors**: all sources are merged (the game's list no longer hides Questie's / EntranceData.lua's). Hyjal's dungeon and raid both show.
- **Blizzard flight points**: if the game's flight layer is on and ticked but draws nothing while the taxi list has points for the map,
  MapMirror draws them itself. `/mapmirror entrances` prints how many the game lists for the map.
