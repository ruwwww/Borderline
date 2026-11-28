# Building Forge bounded task cards

Use one card per delegated assignment. Fill the brackets with concrete values and remove irrelevant requirements. Give the contributor only the plan/source files needed for that card.

## Card: Building IR patch

**Goal:** Update `[plan.json]` to `[one measurable change]`.

**Allowed files:** `[plan.json]` and, only if necessary, `[focused test/fixture]`.

**Preserve:** All existing IDs except `[explicitly allowed IDs]`, coordinate convention, exterior dimensions, entrances, stairs, opening sizes, light circuit references, and circulation clearance.

**Acceptance:** `python -m building_forge validate [plan.json]` succeeds; changed values match `[dimensions/material palette/reference]`; diff contains no unrelated edits.

**Do not:** Rewrite the solver/compiler/schema, rename IDs, modify Godot scenes, or guess missing measurements.

## Card: Reusable prop or scatter entry

**Goal:** Add one `[prop type]` for `[surface/use]` to `[catalog/source]`.

**Provide:** Approximate metric bounds `[x × y × z]`, pivot location, expected material slots, allowed rotation range, and reserved clearance around `[doors/lights/other props]`.

**Acceptance:** Asset source is editable/reproducible; the catalog identifies the source and measured bounds; a fixture or bake shows the prop stays within `[supporting surface]` and does not cover reserved access zones.

**Do not:** Add unlicensed external meshes/textures, bake an atlas without explicit UV requirements, or directly edit final engine scenes.

## Card: Isolated Blender/compiler detail

**Goal:** Improve only `[function/object/detail]` in `[file]` to achieve `[observable result]`.

**Preserve:** Function inputs/outputs, axis convention, semantic object names, material slots, collider naming, and all unrelated building presets.

**Acceptance:** Add/update a focused test for `[rule]`; run the Forge unit suite and bake `[one representative plan]`; compare the output to `[capture/expected geometry]`.

**Do not:** Change the IR schema, batch/export API, or generated exports for other presets without explicit approval from the task owner.

## Required handoff

Return:

- Files changed and what changed in one sentence each.
- Validation commands run and their actual results.
- Any requirement that could not be verified, especially Blender render, UV/material appearance, collision, or clearance.
- A concise list of remaining concerns. Do not describe the output as production-ready or engine-ready unless the requested bake and visual checks passed.
