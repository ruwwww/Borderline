# Borderline · Ban Klang

Import `project.godot` in Godot 4.7 and press **F5**. The player starts on Market Road. Walk toward the loading bay, check the manifest at the dispatch desk, and follow the marker to customs. After clearance, head west along Market Road and follow the Civic Plaza marker to finish the delivery.

| Input | Action |
| --- | --- |
| WASD / arrow keys | Move relative to the camera |
| Mouse | Orbit the camera |
| Shift / Ctrl | Sprint / walk |
| Q | Switch camera shoulder |
| E | Interact with the dispatch desk |
| M | Open or close the world map or the current floor plan |
| Map click / right-click | Place / clear a waypoint |
| Map drag / mouse wheel | Pan / zoom |
| 1 / 2 / 3 | Switch between local weather, clear skies, and a district-wide storm |
| 4 | Toggle raymarched clouds |
| L | Toggle headlights and rear lights while driving |
| F6 | Show or hide the developer panel while playing |


## Gulf Port apartments

Open `world/gulf_port/gulf_port.tscn` to play with the rebuilt Coastal Apartments. Approach a door, vehicle or light control to see its in-world prompt. Press **E** to use it. Looking at a table lamp or switch and clicking also toggles that light. **4** switches to night so you can compare lit and unlit windows from outside.

[Building Forge](modules/building_forge/README.md) exports the apartment with matching geometry, collision, lighting metadata and seeded props from the three scatter prototypes. The lobby has a stocked oak rack, and the ground-floor Shop Unit has a stocked glass-door cooler. Gulf Port tracks light states by lot and circuit during play. Real lights and furnishings stream near the player, with window tint representing lit rooms from farther away.

## Gulf Port Hotel

The hotel has a double glass entrance leading into an open lobby, with side reception, a lounge and a dedicated stair hall. The breakfast room and guest rooms use props from the same scatter catalog. Use **E** on a wall switch or aim and click a bedside lamp to toggle its own circuit.

## Regional open world

The playable region spans 1,012 × 888 m. Market Road links the freight district to Old Town and Downtown. Canal Road reaches the eastern ridge. The regional road loop connects the city, North Terrace, the ridge and South Fields. Use **M** to see the loop, the irrigation reservoir and the delivery destination.

The [regional layout](world/region/layout.gd) holds the authored road anchors and target landform. [Terrain Field](../modules/terrain_field/README.md) samples that mesh. [City Blocks](../modules/city_blocks/README.md) places seeded building envelopes around reserved civic space. The game loads and releases terrain and building collision near the player while keeping the regional visual tiles resident. [Research and benchmarks](docs/city-and-terrain-generation.md) cover `hxtnv/citygen`, classic city generators, and methods for terrain-aware roads and DEM sampling.

Open [Regional Terrain Lab](tools/terrain_lab/terrain_lab.tscn) and press **F6** to explore the next regional map at 144 × 112 km or larger. Generate a variation, inspect the dry and monsoon terrain, and mark a preferred candidate. [Terrain Lab controls and export](docs/terrain-generator.md)

Use **Settlements & Network** in Terrain Lab to inspect the preferred region's planning layer. [Placement, routing and export](docs/settlements-and-network.md)

Open [Regional Exploration](world/exploration/regional_exploration.tscn) with **F6** to fly, land, and walk on the approved 320 × 256 km terrain. [Controls and the first district](docs/regional-exploration.md)

Civic Plaza has two walk-in proxies, **Records Office** and **Civic Grocer**, on the world map. Approach the marked entrance and walk into the building. The minimap changes to the ground-floor plan. **M** opens the larger plan and **World map** switches the overlay back to the outdoor map. [Enterable Buildings](../modules/enterable_buildings/README.md) handles door geometry, collision and proximity fit-outs.

[World Visibility](../modules/world_visibility/README.md) applies camera-distance culling to regional facade details and trunks, with simpler meshes for distant canopies.

## Weather in Gulf Port

Use **Shift+1** for local weather, **Shift+2** for clear weather, **Shift+3** for a storm, and **Shift+4** to toggle volumetric clouds. **1–4** select the time of day. Press **H** to compare the view with distance haze on or off. Roads dry gradually after rain stops, and traffic reacts to rain where each car is driving. [Weather implementation and verification](docs/gulf-port-weather.md)

## Canal Road countryside

Follow Market Road east into the hills. The Canal shelter and wetland are on the world map. The moving storm is sampled by world position. Stand at the crossing and look toward the shelter to compare exposed pavement with the area beneath the roof.

- `world/nature/countryside.gd` supplies the heightfield proxy, road alignment and seeded vegetation. The player can walk from the market to the country road in the same world scene.
- The [Road Corridor module](addons/road_corridor/README.md) owns the graph, road profile and footprints. Canal Road, shoulders and surrounding ground share one triangulated surface and collider. The map and terrain material use the same footprints.
- `world/weather/weather_field.gd` drives the rain, road wetness, sky and traffic speed. In a downpour the pedestrian heads for shelter. Watch the crossing to see drivers brake and yield.
- Ban Klang starts at **09:30**. The default 24 in-game hours take **24 real minutes**. Open **F6** to edit **Full 24h cycle**, pause the clock while weather continues, or jump to **Dawn**, **Noon**, **Dusk** or **Midnight**. Change the starting hour and default duration on the **Weather** node in the scene inspector. [Day–night implementation notes](docs/day-night-research.md)
- With the developer panel open, click the game to steer the camera and press **Esc** to return the cursor to the panel. Movement inputs stay active when no developer field or dropdown has keyboard focus.
- Moving vehicles switch on their low beams and rear running lights at dusk or in heavy rain. While driving, **L** overrides the automatic setting until you exit the vehicle.

See [the development checklist](tasks/todo.md) for the photoreal rain pass, editable roads, Terrain3D and broader traffic milestones.
See [module development and benchmarks](docs/module-development.md) for the packages and their independent test fixtures.

## Learn the project in Godot

- Open `world/ban_klang.tscn`. **FreightWarehouse** is an instanced scene inside the same world as the market road, customs, and player. Its doorway is a physical opening.
- Open `player/player.tscn` and select **Player**. Change **Acceleration** in the Inspector and compare how the controller responds. The script separately sets the camera heading, character facing, and velocity.
- Select a POI such as **CustomsPOI** in the district. Its position is the world position used by both maps. Follow `ui/world_map.gd` to see how those markers are read and `ui/map_view.gd` to see the world-to-map conversion.
- The imported avatar supplies idle and walk clips. The controller speeds up the walk clip at higher movement speeds. A dedicated sprint clip and the final protagonist rig belong in the next animation pass.
- The freight interior and the regional districts use the same world coordinates. Campaign saves, map discovery, and network-based route lines are specified in `docs/world-map-feature.md`.

Asset authors and source licenses are listed in `assets/CREDITS.md`.

## Verification

Run `godot_console --headless --path borderline --fixed-fps 60 --script res://tests/world_smoke.gd` from the workspace root to test the continuous route, map input, and waypoint behavior.

Run `godot_console --headless --path borderline --fixed-fps 60 --script res://tests/countryside_smoke.gd` to check terrain traversal, route geometry, vehicle yielding and shelter behavior.

Run `godot_console --headless --path borderline --fixed-fps 60 --script res://tests/road_verge_smoke.gd` to test both sides of the roadway, junction approaches and the district transition with the player controller.

Run `godot_console --headless --path borderline --fixed-fps 60 --script res://tests/region_smoke.gd` to walk from the initial market into Civic Plaza, test the ridge connection, compare tile edges, and verify map waypoint elevations and collider residency.

Run `godot_console --headless --path borderline --fixed-fps 60 --script res://tests/interior_smoke.gd` to walk through both civic buildings and verify collision, map changes and fit-out unloading. Run with a display renderer and `-- --capture-folder <absolute-folder>` to capture the venues.

Run `godot_console --path borderline --resolution 960x540 --script res://tests/visibility_benchmark.gd` to measure fixed-camera rendering with and without regional visibility ranges.

For fixed regional views of Downtown, the road loop, Ridge Gate and the world map, run without `--headless` and add `--resolution 1280x720` and `-- --capture-folder <absolute-folder>`.

To capture the same view in clear weather and in the storm with clouds on and off, run the countryside script with a display renderer and pass `-- --capture-folder <absolute-folder>`. Use `--resolution 960x540 --disable-vsync` for the reference measurements and `--rendering-method forward_plus` to select Forward+.
