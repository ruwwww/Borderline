---
name: asset-contribution-intake
description: Intake separate AI or human asset contributions so they can be used on one target immediately or added to Borderline's reusable Building Forge pool after human review.
---

# Asset contribution intake for Borderline

Use this skill when an asset arrives from a separate agent or external Canvas prototype, or when deciding whether a new prop belongs in the shared Building Forge pool. Read root `AGENTS.md`, `modules/building_forge/README.md`, and the producer skill/reference if available.

## Two adoption paths

Keep the contributor's work isolated. Choose one path based on the task; do not make every one-off asset a global dependency.

### A. Drop-in use for one requested asset/scene

- Keep the contribution in an isolated source/manifest folder and translate only the needed asset into the selected Building Forge plan or scene.
- Reuse it for that named target without adding its ID to the global catalog. Preserve the contributor's source and record its provenance.
- Validate the plan and Blender bake, then inspect the result for scale, bounds, intersections, openings/approach clearance, material slots, and collision intent before calling it ready for engine import.
- Keep the integration local so the asset can be replaced or removed without editing unrelated building presets.

### B. Shared asset-pool registration

- Treat pool registration as a separate curation step. The human must explicitly review and approve the contribution before it becomes a shared catalog entry. A passing test, model preview, agent claim, or previous approval of a different asset is not human approval for this one.
- Until approval, mark it `pending_review` and do not add it to the shared catalog or use it as an assumed production-ready asset.
- After approval, add the stable asset ID, source/prototype reference, measured size, named part data, materials, and any placement surfaces/slots to the appropriate pool. For Building Forge scatter props, the current runtime catalog is `modules/building_forge/scatter_assets.json`.
- Maintain the source path expected by `modules/building_forge/export_scatter_assets.mjs`. That exporter currently reads three specific standalone HTML prototypes and extracts their catalog/generator code; a generic Canvas HTML page or a `borderline_asset_prototype_v1` JSON file is **not** automatically a compatible source. Either add a deliberate adapter/export step or register the reviewed parts directly in the canonical catalog with tests and documentation.
- After registration, run Forge tests and bake at least one representative consumer plan. Verify that the new stable ID survives into `prototype_assets` and compiles as intended.

## Intake contract

Every contribution should have a stable unique ID and a package containing the source or reproducible generator, a plain JSON manifest, preview evidence, intended use, dimensions/units, origin and axis convention, material intent, collision intent, license/provenance, and validation status. Do not silently drop unavailable source or license information; record it as unknown and keep the asset out of the shared pool until resolved.

For the concrete package format, status values, review gate, and acceptance checklist, read [references/contribution-package.md](references/contribution-package.md).

## Ownership and decisions

- The contributor may create the isolated prototype/package and self-report checks they actually ran. They cannot approve their own work for the shared pool.
- The local owner handles translation into the Forge catalog/export path and Godot import. Keep the contributor's original files unchanged as provenance.
- Do not edit the canonical catalog before human approval. Do not describe a Canvas preview, a valid manifest, or a successful Blender bake as proof of gameplay integration.
- If the asset is not a scatter/fit-out prop (for example, vehicle, architecture shell, terrain kit, or character), route it to its owning asset/module pool. Do not force it into `scatter_assets.json`.

## Handoff

Report the chosen path, asset ID, source and manifest locations, checks completed, any human decision still needed, and exactly what remains before engine use. If approval was not recorded in the task context, leave shared-pool registration pending.
