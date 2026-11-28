---
name: blender-procedural-assets
description: Create or revise Blender-authored procedural assets and their Godot exports for Borderline buildings, props, scatter, and environment kits.
---

# Blender procedural assets for Borderline

Use when editing a Blender source asset, procedural geometry, scatter/prop pipeline, or Blender-to-Godot export. Follow root `AGENTS.md` and the relevant asset/module documentation.

## Source and export discipline

- Treat `.blend` files or reproducible generator scripts as editable sources. Do not make a one-way `.glb` edit when an editable source exists and is expected to be maintained.
- Identify the project's export path, object names, scale, axes, material setup, collision expectations, and metadata contract before changing the asset.
- Keep runtime exports reproducible from their sources. Update all dependent exports and metadata together when the workflow requires it; avoid unrelated re-bakes.
- Use the scatter prototypes under `scratchpad/scatter-props/` as source material when they fit the requested work. Adapt their useful methods into maintained tools or assets only when the user requests integration; do not silently treat scratchpad code as production infrastructure.
- Preserve modularity: reusable prop/catalog logic belongs in the asset or building module; placement choices belong to the building/scene configuration.

## Geometry and visual checks

- Verify dimensions at real-world scale and inspect the asset in its intended Godot scene and gameplay camera distance.
- Check intersections, doorway and furniture clearance, collision coverage, normals, UV0 tiling, UV2/lightmap sampling, material assignments, and shadow/light direction.
- Confirm repeated props do not overlap, float, penetrate walls, block navigation, or create obvious deterministic repetition. Use reproducible seeds where scatter varies.
- For windows and transparent doors, distinguish exterior-facing illumination from interior lights. Test lit/unlit states from both inside and outside; ensure treatment controls remain interactive where intended.
- A successful export or import is not a visual pass. Capture and inspect the rendered result. If texture coordinates or atlas sampling are suspect, inspect the mesh UV channels and shader sampling before changing textures.

## Handoff

Document source files, export outputs, regeneration steps, and runtime integration in the owning module docs. Run the nearest asset/building smoke test, then visually inspect the resulting scene. Report scale, tested views/states, and any manual Blender action that was not automated.
