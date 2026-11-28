# Borderline development checklist

## Regional map port

- [ ] Wire the existing controller, world map, developer tools and weather to the approved regional snapshot. Verify waypoint, bookmark and terrain coordinates across an origin shift.
- [ ] Generate one city graph with the `citygen` queue and proposal/constraint rules. Verify repeatability, fixed backbone connections, legal intersections and closed block faces.
- [ ] Feed blocks and frontage lots to City Blocks and the existing building kits. Verify clear road and door approaches and the existing interior streaming lifecycle.
- [ ] Connect the existing Road Corridor, traffic, pedestrians and GPS in Gulf Port. Review driving, side entry from both shoulders and matching map routes.
- [ ] Apply the same port to the remaining settlement anchors. Reuse the existing vegetation and visibility logic and activate the existing gameplay systems by proximity.

## Current focus

- [ ] **OW2 Bake and stream regional tiles.** Bake generated mesh, silhouettes, collision and parcels offline. Load proximity cells in the background. Measure startup, memory, and p95 and p99 frame time along Market Road → Civic Plaza → the ridge.
- [ ] **OW3 Visibility budget.** Compare mesh proxies, baked impostors and doorway-safe occluders after production meshes are introduced. Repeat fixed views and camera paths with the same weather and density. Track draw calls, GPU time and visible swaps.
- [ ] **I2 Authored interior assets.** Add multiple floors, stair connections and persistent room IDs. Test background loading of packed fit-out scenes and room groups before increasing the citywide interior count.
- [ ] **CT2 Terrain-aware street proposals.** Reuse nearby authored approach IDs, grade and water constraints. Benchmark contour-guided local streets, terrain-aware arterial routing, and cut/fill against the existing world plan.
- [ ] **CT3 City authoring and benchmarks.** Subdivide irregular blocks, preserve pinned doors and landmarks on rebakes, and run the same inputs against the commercial candidates in the [research record](../docs/city-and-terrain-generation.md).
- [ ] **W3 Photoreal rain.** Add drainage and persistent puddles, surface-specific splashes, backlit rain near lights, exposed and sheltered audio, and Forward+ reflections. Compare clear, light rain and downpour at fixed exposure, including a view from inside the warehouse.
- [ ] **W4 Weather authoring.** Add an editor preview for rain cells, controls for wind and storm motion, and presets for low fog, drizzle and monsoon. Verify smooth overlap and weather persistence during travel and save/load.
- [ ] **R2 Road authoring.** Add editable spline and junction resources, grade and curvature limits, invalid junction diagnostics, shoulders, curb ramps, driveways and turn permissions. Preserve stable IDs and hand-authored overrides on regeneration.
- [ ] **A2 Intersection behavior.** Use R2 lane connections for turning traffic, intersection reservations and following gaps. Verify opposing turns, queues, a pedestrian crossing, and a stalled vehicle at the same junction.
- [ ] **Independent packages.** Extract weather, clouds, terrain/scatter and traffic/intent behind the inputs and outputs in [module development](../docs/module-development.md). Give each a clean Godot fixture and a reproducible benchmark.
- [ ] **Commercial tool comparison.** Run the rolling T junction against a road grading tool with equivalent inputs. Record fidelity, generation time and manual correction time.

## Delivered in the countryside prototype

- [x] **W1 Localized weather.** Enter a moving rain cell in the same scene, detect cover under both roofs, and verify asphalt dries gradually.
- [x] **N1 Natural route.** Walk from Market Road to the rising country road with continuous collision. Provide a canal shelter, wetland, and vegetation with verified road clearance.
- [x] **R1 Shared road data.** Generate profiles, markings, two left-hand lanes and map footprints from spline sections. Grade the terrain as a single surface with a crown, shoulder and walkable tie-in. Check both road sides, junction approaches, crossovers into the district and routes over open segments.
- [x] **W2 Rain baseline.** Compare wind-driven streaks, ground impacts and the change in asphalt roughness in fixed-camera captures.
- [x] **C1 Cloud baseline.** Render world-space density from a 3D texture and compare the same paused storm with clouds on and off on both renderers.
- [x] **A1 Traffic and intent.** Verify wet-road speed reduction, vehicle braking for the player, pedestrian yielding, and a pedestrian taking shelter during the storm.

## Delivered in the regional world

- [x] **OW1 Continuous region.** Open the existing freight scene into Old Town, Downtown, North Terrace, Eastern Ridge and South Fields. Show the extended region in the pause map and let the player finish the manifest delivery at Civic Plaza.
- [x] **CT1 Research and neutral fixtures.** Sample an authored target mesh in Terrain Field and generate footprints in City Blocks. Run both standalone benchmarks and measure the upstream flat citygen reference.
- [x] **OW1 traversal checks.** Walk into Downtown and across both sides of a regional road and the Ridge Gate connection with the regular controller. Verify that neighboring terrain tiles have matching heights and distant tile colliders release.
- [x] **OW3 regional visibility baseline.** Cull facade details and trunks by camera distance and switch canopies to geometry proxies. Benchmark the renderer with the same camera and scene, with and without the range policy.
- [x] **I1 Walk-in civic buildings.** Walk through the Records Office and Civic Grocer from the continuous outdoor world. Compare threshold geometry, doorway collision, proximity fit-outs and the automatic ground-floor map.

## Vehicle simulation research

[Vehicle simulation research](https://docs.google.com/document/d/1GPXn9ARYw6brfUmzdGjRrIfOCTGcVoE62WebLcGBZic) records the hypotheses and acceptance criteria. V1 can use the standalone fixture while road authoring and weather work continue.

- [ ] **V1 Vehicle handling lab.** Use one pickup proxy to compare Godot's built-in vehicle with a four-contact rigid-body prototype at a fixed physics tick. Test repeatable acceleration, braking, a constant-radius bend and a bump. Record the resolved physics backend, stop distance, yaw response, suspension travel, contact loss and physics p95. Choose a solver after the comparison and playable review.
- [ ] **V2 Surface integration.** Reuse R1 road coverage, terrain collision and the weather wetness query at each wheel contact. Compare dry and wet asphalt, gravel and split grip with replayed inputs. Test both directions across the Canal Road seam and shoulders for contact loss and chassis clearance.
- [ ] **V3 Shared driver control.** Run a player and an NPC through the same steering, throttle and brake interface on the selected rig. Verify approach, yield and resume at the existing crosswalk. Use R2 and A2 for junction turns and right-of-way, and A4 for later traffic handoff and persistence.

## Next dependencies

- [ ] **N2 Terrain3D evaluation.** Import one Gaea tile pair, verify the region seam and water levels, then compare placement and frame time with the proxy using the same road and scatter sampling contract.
- [ ] **N3 Scatter authoring.** Group plants by cell and mesh. Measure regeneration and rendering as density rises. Use road, shoulder and parcel footprint boundaries as exclusion inputs.
- [ ] **R3 District integration.** After R2, migrate existing streets in sections. Route map waypoints and pedestrians from the same graph. Test closures, one-way turns and reroutes.
- [ ] **C2 Cloud quality.** Compare low-resolution marching with temporal accumulation and depth-aware reconstruction. Add a cloud shadow benchmark and evaluate bands, shimmer and sky cost on a moving camera.
- [ ] **A3 NPC intent.** After A2 and R3, add schedules, destination selection, pedestrian pathfinding, interruption and recovery. Verify deterministic choices and record each agent's current reason for acting.
- [ ] **A4 Traffic persistence.** Add rerouting, parking and traffic state across loaded cells. Verify that spawning, unloading and returning to a cell preserve active destinations.

## Verification

`world_smoke.gd` and `countryside_smoke.gd` are the regression checks. Capture mode records viewport CPU and GPU p95 and visible draw calls at a fixed camera. Use the same frozen weather, traffic and camera for cloud comparisons. Record the GPU, API, Godot version, resolution and scene when comparing results.

### Canal shelter baseline before shared road grading

Godot 4.7.2 on Intel Iris Xe at 960 × 540. Each row uses 45 frames from the fixed camera and paused storm. CPU values cover viewport rendering work.

| Renderer | Clouds | Viewport CPU p95 | GPU p95 | Visible draw calls |
| --- | --- | ---: | ---: | ---: |
| Compatibility, OpenGL | On | 13.32 ms | 7.05 ms | 113 |
| Compatibility, OpenGL | Off | 9.28 ms | 7.51 ms | 113 |
| Forward+, D3D12 | On | 0.74 ms | 4.70 ms | 39 |
| Forward+, D3D12 | Off | 0.78 ms | 4.05 ms | 39 |

These timings come from one local run per renderer. Repeat after warmup when evaluating a performance budget.
