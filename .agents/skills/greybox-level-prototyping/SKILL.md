---
name: greybox-level-prototyping
description: Block out Borderline gameplay spaces and asset layouts to test scale, navigation, sightlines, and interaction before final modeling, using a browser Three.js/Canvas demo or Blender Building Forge.
---

# Greybox level and asset prototyping

Use this skill to make a greybox/blockout for a building, room, street segment, prop layout, or small gameplay area. Read root `AGENTS.md` and choose the production owner before starting. Greyboxing here is a temporary development method for spatial/gameplay validation; Borderline's visual target remains grounded and photoreal.

## Choose the prototype route

- **External website Canvas / Three.js:** use when the contributor has no repo, shell, Blender, or Godot access. Follow `.agents/skills/external-canvas-forge-prototypes/SKILL.md` and provide an interactive preview plus a metric part/layout manifest. Three.js is preferred when already supported, not required by every website.
- **Blender Building Forge:** use for room/building footprints, openings, corridors, stairs, fixtures, and furniture placement that fit the semantic Building IR. Follow `.agents/skills/building-forge-asset-contributions/SKILL.md`; validate the plan, then use a fast non-GI bake when Blender is available. There is no dedicated greybox compiler mode assumed by this skill.
- **Godot scene blockout:** use when the purpose is to validate actual player movement, collision, vehicle access, camera framing, or gameplay. Build a temporary, clearly named blockout scene/resource and test it in gameplay; do not represent a browser or Blender preview as a Godot test.

If multiple routes are useful, use browser/Three.js for quick alternatives, then reproduce only the selected blockout in Forge/Godot. Keep the same dimensions, orientation, and stable IDs across the handoff.

## Blockout contract

Before geometry, define what question the greybox should answer (for example: “Can the player enter the lobby, find reception, and reach the stair hall without crossing the door sweep?”). Then record:

- Asset/space ID, units, +X right / +Y up / +Z front, origin/pivot, bounds, and floor elevations.
- Entry/exit points, primary route, blocked/restricted areas, stairs/ramps, interaction points, and major sightline/landmark goals.
- Human, vehicle, or prop dimensions relevant to clearance and collision.
- The specific dimensions or layouts being compared, and a fixed seed if generation is involved.

Use simple boxes, planes, cylinders, and clean extrusions. Apply distinct, temporary neutral values by role (walkable surface, wall, structure, opening, obstacle, interactive target) and reserve a high-contrast color for navigation or interaction markers. Avoid textures, decals, bevel passes, prop dressing, UV/lightmap work, and photoreal shading unless one of those is the thing being tested. This is a construction aid, not the final art style.

## Project scale reference

- The current Borderline player capsule is **1.78 m high × 0.64 m diameter** (`player/player.tscn`). Design clearance around the capsule, not just a nominal doorway width; check the collision shape through the full opening and turn.
- Current walk and sprint speeds are **1.5 m/s** and **4.2 m/s** (`player/player.gd`). Use them to judge route length, stopping space, and camera approach when the question depends on movement.
- Building Forge local metric convention: +X right, +Y up, +Z front; floor 0 walk surface y=0; stairs climb toward -Z in the standard building plan. Keep all positions and part bounds metric.
- Confirm current values in the source files before relying on them; they may change as the controller evolves.

## Validation loop

1. Keep the blockout minimal and build only geometry needed to answer the stated question.
2. Check part bounds, floor heights, openings, stair/landing transition, door motion/sweep, and intentional overlaps. Avoid hidden intersections and accidental sealed entrances.
3. For Forge, run the Building IR validator and a representative non-GI bake; inspect the baked geometry, not only the plan. For Three.js, inspect the prototype from entry, exit, and player-height views and make sure dimension controls update both model and manifest. For Godot, run the affected scene and traverse the path with the real controller and collision enabled.
4. Record what passed, what failed, and the next change needed. Keep this a greybox until the human approves the space and gameplay flow; do not automatically convert neutral materials into final art.

Read [references/greybox-review.md](references/greybox-review.md) for the short review rubric and handoff format.
