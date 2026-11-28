---
name: external-canvas-forge-prototypes
description: Create portable interactive asset prototypes in an external AI website's Canvas/HTML preview when the agent has no repository, shell, Blender, or Godot access.
---

# External Canvas prototypes for Borderline / Building Forge

This skill is written for an AI coding agent working inside an external website sandbox that calls its HTML/app preview “Canvas”. Assume it has **no access to the Borderline repository, local files, shell, Blender, Godot, or project MCP tools**. Work only with the provided prompt, references, and whatever Canvas/editor/preview that website supplies. Never imply that you imported, baked, ran, or tested the result in the game.

## Project context to preserve

Borderline is a Godot 4.7 open-world game aiming for a grounded photoreal presentation. Building Forge is a standalone Python + Blender 5.1.2 procedural architecture tool. It uses a semantic Building IR for building layout and exports metric glTF/Godot assets. The eventual owner agent will integrate and validate your handoff locally.

The game may accept simplified geometry during a prototype, but the design target remains realistic scale, proportion, materials, and silhouette. Your Canvas demo is an **interactive design/geometry prototype**, not a final game asset and not proof of visual quality in Godot.

Building Forge / Godot asset coordinates are metric and right-handed for this project: **+X right, +Y up, +Z front**. Origin and pivot must be explicit. Building plans use floor 0 walk surface at y=0 and rectangles `{x, z, w, d}`. Do not force unrelated props or machinery into the building-layout IR; describe them with the portable part manifest below.

## Work within the website sandbox

- Use only the files, editor, preview, and dependencies actually provided by the website. Do not assume a terminal, package installation, file system outside the app, repository checkout, or external network.
- “Canvas” means the website's preview feature, not a required HTML `<canvas>` element or a particular framework. Use the site-provided stack and preview format: it may be plain HTML/CSS/JavaScript, React, Next.js, or another supported setup.
- Prefer an orbitable 3D view for physical assets. Three.js is a common choice when the website environment already supports it; use the existing preview's supported dependencies and controls. Do not assume package installation or add a framework just to satisfy this skill. If interactive 3D is unavailable, provide a useful 2D drawing/projection and clearly label the limitation.
- Keep geometry procedural and parameter-driven. Expose a small useful set of controls (dimensions, spacing, count, material or variant) and ensure changing them updates both the preview and export data.
- Prefer deterministic geometry and seed any optional variation. Use provided reference images and requirements; do not fabricate exact branding, engineering specs, or hidden context.
- A polished canvas prototype is allowed to use simplified geometry, but preserve real-world proportions and make each important part recognizable. Include dimensions and material intent instead of relying on color alone.
- Keep the code small and readable enough for another agent to port. Avoid backend services, auth, persistence, app-wide routing, complex state libraries, or unrelated product UI.

## Required handoff outputs

The final response/artifact must contain all of these, even if the website preview is the main deliverable:

1. **Interactive prototype** in the website's Canvas/HTML preview using the site's supported technology, with useful controls and a clear default view.
2. **Portable part manifest JSON** describing the current design in meters: asset ID/type, origin/pivot, overall bounds, parameter values, and named parts with primitive/mesh intent, dimensions, position, rotation, material properties, and semantic role. Provide a visible Copy/Export JSON control if supported; otherwise include the full JSON in the handoff.
3. **Porting notes** mapping prototype pieces to Blender objects/collections and explaining which dimensions, pivots, materials, instances, and collisions should be preserved. Keep this brief and concrete.
4. **Source code** for the key preview component/page or a clear way to retrieve it from the website. Include any small helper data needed to reproduce the preview.
5. **Validation statement** limited to what you actually observed in the browser preview. State explicitly that Blender bake, Godot import, collision, and gameplay validation remain for the local owner agent.

When the requester supplies a Building Forge plan and asks specifically for a building-layout change, return an IR patch or a clear JSON delta separately. Do not silently mutate unrelated semantic IDs or claim that a generic part manifest is a valid Building IR document.

For manifest shape and a copy-ready assignment prompt, read [references/portable-handoff.md](references/portable-handoff.md).

## Review before handoff

- Confirm the preview actually renders and the main controls work in the available browser preview; if preview execution is unavailable, say so and still return source plus manifest.
- Check every part's dimensions and transform against the overall bounds; use real meter units and make overlaps intentional or documented.
- Confirm the asset's origin, front direction, material intent, and collision grouping are explicit.
- Ensure the exported manifest reflects the current controls, not a stale hard-coded default.
- Summarize assumptions and unverified items. Do not say “Blender-ready”, “Godot-ready”, “photorealistic”, or “tested in game” unless those claims were actually established by the local owner workflow.
