# Reusable modules and benchmarks

Develop each tool against its own fixtures in a clean project. Borderline supplies map data, art and engine integration through adapters. Changes to a module should pass its isolated tests first and the Borderline gameplay tests after integration.

| Module | Module inputs and outputs | Independent fixture |
| --- | --- | --- |
| [Road Corridor](../../modules/road_corridor/README.md) | Alignment, profile and closures in. Lane routes, grading samples, paved footprints and markings out. | Rolling T junction with straight approach, slope and bend in the standalone Road Corridor Godot project. |
| [Terrain Field](../../modules/terrain_field/README.md) | Source geometry, world transform and sample grid in. Elevations and mesh tiles out. | Two overlapping analytic ramps with a transform and uncovered corner. |
| [City Blocks](../../modules/city_blocks/README.md) | Block envelope, frontage, seed, exclusions and height samples in. Stable footprint IDs and foundation ranges out. | Terraced block with reserved land and a steep corner. |
| [World Visibility](../../modules/world_visibility/README.md) | Geometry instances, a shared bounding box and camera ranges in. Native culling and proxy selection. | Detail and proxy with a camera that crosses both ends of the hysteresis band, then turns away. |
| [Enterable Buildings](../../modules/enterable_buildings/README.md) | Authored floor plan, placement and observer position in. Shell, collision, fit-out lifecycle and floor-map data out. | Rotated two-room building with offset doors and repeated approach/leave cycles. |
| Weather and precipitation | Region bounds, time, authored weather cells and wind in. Rain, wetness and exposure queries out. Renderer supplies audio, roofs, materials and effects. | Two overlapping rain cells, a dry route and a covered bay. Measure transition continuity and wetting/drying time. |
| Volumetric clouds | Density field, lighting, wind and quality in. Raymarched sky, transmittance and optional shadow field out. | Fixed sky camera and a moving camera path. Measure cost and temporal artifacts with the same density field. |
| Terrain and scatter | Height and normal queries, layer masks, seeds and exclusion polygons in. Repeatable instance transforms out. | Neutral hill, channel and roadside with fixed densities and seeds. Measure regeneration time, placement clearance and draw calls. |
| Traffic and NPC intent | Lane and pedestrian graph, destinations, queues, hazards and weather samples in. Routes, speed targets and observable decisions out. | Junction, crosswalk and shelter with scripted stimuli. Measure collisions, yield behavior, throughput and route completion. |

Road Corridor, Terrain Field, City Blocks, World Visibility and Enterable Buildings have their own Godot projects. Weather, clouds, scatter placement, and traffic and NPC intent are still integrated in the game. [City and terrain research](city-and-terrain-generation.md) records upstream comparisons and fixtures for the next module passes.

## Visibility and interior ownership

World Visibility is shared by producers such as City Blocks, scatter placement and future streamed terrain assets. A geometry producer owns source meshes and placement. Borderline owns cell boundaries, distance budgets and which details contribute to the skyline. The current integration keeps building mass, terrain and distant canopy silhouettes visible. It culls facade details and trunks by distance and uses a coarser mesh for distant canopies. Native frustum culling applies per batch.

Enterable Buildings owns the shell, fit-out, floor-plan polygons and player containment. The world owns site placement, approach grading and observer updates. The map UI chooses which dataset to show and keeps outdoor waypoint state. This lets a building maintain its door and collision lifecycle independently of the camera and lets both modules run in clean projects.

Test occluders and texture impostors against the same fixed cameras before introducing them. Solid walls can make good occluders when doorway and window openings are preserved. A mesh proxy suits the current canopy geometry and works in Compatibility without a billboard bake or alpha atlas. Larger authored interiors can supply packed scene chunks once profiling shows where smaller residency groups are useful. [Godot occlusion culling](https://docs.godotengine.org/en/stable/tutorials/3d/occlusion_culling.html) · [Godot background resource loading](https://docs.godotengine.org/en/stable/tutorials/io/background_loading.html)

### Reference measurements

Godot 4.7.2 Compatibility on Intel Iris Xe, OpenGL 3.3, at 960 × 540. Each A/B case freezes the scene and camera in clear weather with volumetric clouds disabled. The benchmark takes 64 visible-pass samples per policy after warming up each switch. The full-detail run uses the same batch layout and disables ranges and distant proxies.

| Camera | Policy | Draws p50 | Primitives p50 | Viewport CPU p95 | Viewport GPU p95 |
| --- | --- | ---: | ---: | ---: | ---: |
| Civic Plaza | Full detail | 121 | 181,240 | 4.14 ms | 4.70 ms |
| Civic Plaza | Range culling and canopy proxies | 107 | 153,388 | 4.45 ms | 4.94 ms |
| Regional overlook | Full detail | 656 | 926,557 | 15.79 ms | 16.30 ms |
| Regional overlook | Range culling and canopy proxies | 583 | 766,783 | 10.35 ms | 12.45 ms |

The fixed overlook benefits from fewer submitted primitives and lower measured viewport time. At Civic Plaza the submission count drops and measured p95 rises slightly in this run. The metrics cover fixed views and do not establish a frame-time budget for travel.

The standalone visibility fixture recorded 2 draws and 4,236 primitives nearby, 1 draw and 12 primitives at distance, and zero draws behind the camera on both Compatibility and Forward+ with D3D12. The standalone building fixture measured fit-out instantiation at 0.399 ms p50 and 0.656 ms p95 over 15 timed reloads. Those interior timings cover a small procedural proxy with one fixture.

## Compare with commercial tools

Use the same dimensions, control points, elevations, road profile, terrain spacing and goals across tools. RoadBLD and EasyRoads3D are comparison candidates for road authoring and grading. Record engine, tool version, hardware, output quality settings and all manual corrections. Keep bake time, artist time, runtime cost and traversal quality as separate rows. Mark an unavailable stage as unavailable in the record. This keeps environment differences visible in the comparison.

Measure gaps, overlaps, side entry, pavement/shoulder slope, junction connectivity and generated collision before comparing speed. Keep the neutral fixture stable as modules evolve. Measure Borderline separately as an integration workload.
