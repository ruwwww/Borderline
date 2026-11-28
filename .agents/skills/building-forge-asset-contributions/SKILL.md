---
name: building-forge-asset-contributions
description: Give bounded pre-engine modeling, furnishing, material, and fixture tasks to smaller or less capable agents working in Borderline Building Forge.
---

# Bounded contributions to Building Forge

Use this skill when a smaller/local AI agent should contribute a contained model or asset improvement before the result is imported into Godot. It is designed for tasks that can be specified, edited, and checked independently; it does not delegate open-ended art direction or engine integration.

Read the root `AGENTS.md` and `modules/building_forge/README.md` first. The Forge is engine-independent Python plus Blender 5.1.2. Its semantic Building IR, validator, solver, Blender BMesh compiler, and scatter catalog form the pre-engine asset pipeline.

## Pick a task that is safe to delegate

Prefer one bounded deliverable with a known input and output:

- Patch one existing Building IR plan: room/fixture/material labels, limited fixture placement, or a small set of metadata fields.
- Add or refine one reusable prop/prototype entry with explicit dimensions, material slots, pivot, and intended use.
- Improve one isolated Blender compiler helper or one surface detail that does not change the Building IR contract.
- Create one standalone Blender asset or one compact variant set with source `.blend` plus a reproducible export step.
- Add a focused validator check or fixture documenting a concrete geometric rule.

Avoid assigning multiple building presets, broad compiler redesigns, large topology changes, final Godot integration, or subjective whole-building redesign to a low-capability agent. Split such work into bounded slices with a separate reviewer controlling interfaces and exports.

## Task contract for the contributor

Give the agent:

1. One target plan, source asset, compiler function, or catalog entry.
2. One reference image or explicit dimensional/material requirements, if available.
3. Allowed files and the exact output files expected.
4. Invariants it must preserve: IDs, coordinate convention, dimensions, openings, circulation, collision intent, and existing metadata.
5. The narrow validation command and a request to return a summary of edits and any uncertainty.

Ask it not to change unrelated presets, public schemas, engine-side importers, or generated outputs outside the task. It should not reformat entire files or silently replace missing references with guesses. If a requirement cannot be checked from the supplied artifacts, it must report that instead of inventing a value.

For reusable task prompts and acceptance cards, read [references/task-cards.md](references/task-cards.md).

## Coordinate and asset contract

- Building IR and exported glTF use local metric coordinates: +X right, +Y up, +Z front; floor 0 walk surface is y=0. Rectangles use x/z/w/d.
- Preserve stable semantic IDs for rooms, doors, windows, circuits, fixtures, props, and colliders. Do not rename IDs just to improve display labels.
- Keep entry paths, door swings/sliding clearances, stairwell openings, headroom, furniture access, and collision alignment intact.
- Props should carry measurable dimensions, sensible origins, material assignments, and repeat/scatter bounds. Never use an object origin as a substitute for geometry bounds when checking placement.
- Keep source `.blend` or deterministic generator data. A `.glb` is an output artifact; do not make it the only editable source when a source workflow exists.
- Do not integrate an unvalidated asset into the Godot gameplay scene. First validate its source plan and bake, inspect the result, then let the owning project/module workflow import it.

## Validation gates

Run the narrowest checks that cover the changed artifact:

```powershell
python -m unittest discover -s modules/building_forge/tests
python -m building_forge validate <plan.json>
python -m building_forge bake <plan.json> --save-blend
```

Run commands from the repository root; adjust paths only when using a generated output directory. If the current plan requires Blender, make sure Blender 5.1.2 is available. A successful JSON validation does not prove the baked geometry is correct.

Before handoff, inspect the baked `.blend` or render the asset and check real scale, visible intersections, openings, circulation, collider intent, UVs/material slots, and repeated-prop overlap. Keep the review scoped to the changed asset. Report unavailable Blender/render checks explicitly; never imply that a model is import-ready when only its IR passed.

The owning agent should review the diff, run relevant tests, accept or revise the result, and handle engine import separately. This skill authorizes bounded file contributions only; it does not imply permission to commit, push, publish, or replace approved assets.
