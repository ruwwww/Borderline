---
name: procedural-world-generation
description: Design, implement, or review Borderline procedural terrain, roads, settlements, city layout, streaming, and map-scale generation.
---

# Procedural world generation in Borderline

Use for terrain, road-network, settlement, city-generation, and regional map work. Read `AGENTS.md` and the relevant generator documentation before editing. Keep authoring/review previews distinct from the playable world pipeline.

## World model

- This project targets a very large regional world (current map work includes a 320 × 256 km terrain). Keep regional planning data separate from the local playable district's meter-scale geometry.
- Preserve the established regional terrain/map and approved road backbone unless the user asks to change them. Local roads, lots, blocks, and city patterns can be generated at later stages.
- Prefer data-driven controls and deterministic seeds. Use sampled terrain, population/settlement signals, land/water masks, and explicit constraints instead of hard-coding a final-looking map into one function.
- Roads, terrain, drainage, bridges, settlements, and parcels must share explicit spatial references and boundary rules. Never treat two overlapping meshes as a valid terrain-road integration; align the surface, collision, map representation, and terrain footprint.
- Keep reusable generation algorithms in independent modules/addons. World scenes should adapt project data to module contracts and own project-specific placement decisions.

## Generation and review

1. Find the current source of truth for terrain, backbone roads, seeds, and exports. Do not regenerate or replace approved data casually.
2. Define the required inputs, coordinate space, scale, deterministic seed behavior, constraints, and output contract before changing an algorithm.
3. Validate graph topology and geographic constraints before rendering: disconnected endpoints, loops/intersections, land/water crossings, terrain grades, settlement access, and boundary clipping.
4. Inspect both the planning map and the resulting playable scene. A terrain lab or generator preview does not prove the full world is loaded or traversable in gameplay.
5. Compare a fixed seed and benchmark before/after when changing streaming or generation cost. Report the seed, dimensions, validation path, and any remaining gaps.

## Module landmarks

- Regional terrain and exploration: `addons/regional_terrain/`, `addons/terrain_field/`, `world/exploration/`, and `tools/terrain_lab/`.
- Regional settlement planning: `addons/regional_population/` and `tools/terrain_lab/`.
- Roads and blocks: `addons/road_corridor/`, `addons/city_blocks/`, and `world/gulf_port/`.
- Existing research and design notes live under `docs/` and `tasks/`.

When revising a generator contract, update the module docs, deterministic fixtures/smoke tests, and the gameplay adapter in the same focused change. Do not claim realism based on visual appearance alone; state which geographic and network properties were checked.
