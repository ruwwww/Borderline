# Agent workflow for Borderline

## Project context

- This is a Godot 4.7 open-world game prototype. Open `project.godot`; use the Godot version configured for this checkout rather than upgrading the project as part of unrelated work.
- Read `README.md` and the relevant feature/module documentation before changing behavior. Check `git status` first and preserve work already present in the working tree.
- The game aims for a grounded, photoreal presentation. Simplified geometry is appropriate for fast gameplay prototyping when explicitly useful; do not turn that into a default low-poly art direction.
- Map, terrain, weather, traffic, buildings, interiors, player control, and visibility are long-lived systems. Prefer working slices with clear ownership and reusable interfaces over project-specific monoliths.

## Individual task workflow

1. **Establish scope.** Identify the scene, module, callers, existing docs, and relevant smoke/benchmark scripts. Keep the requested change local; do not opportunistically renovate other scenes.
2. **Understand before editing.** Trace the runtime path from scene setup to the owning system. Preserve authored data and unrelated user changes. For procedural assets, inspect the source `.blend`/generator and export pipeline before editing generated `.glb` files.
3. **Make a small, reviewable change.** Keep reusable systems independent of a single map or scene. Use explicit setup/configuration and stable typed interfaces. Avoid hidden scene-tree assumptions and duplicated state. Keep project-specific adapters in the project layer.
4. **Validate at the right level.** Run the relevant existing headless smoke test for gameplay/logic changes. For visual, lighting, material, or geometry changes, launch the affected scene with a display renderer, inspect a screenshot from the player-relevant view, and check more than one useful state (for example day/night or interior/exterior). Do not claim visual success from parsing or headless startup alone. Run a benchmark when changing performance-sensitive streaming, culling, MultiMesh, traffic, weather, or rendering paths.
5. **Review and report.** Inspect `git diff --check`, the final diff, and repository status. Report changed files, the validation actually performed, and any remaining limitations. Do not say a visual issue is fixed without visual evidence.

## Godot and GDScript conventions

- Keep scripts compatible with the checked-in Godot 4.7 project. Prefer typed GDScript, named constants for tunable behavior, and `@export` settings where scene authors need control.
- Use scene-local coordinates and explicit transforms consistently. For streamed/world-scale systems, account for origin/region transforms rather than assuming global coordinates equal local coordinates.
- Connect and disconnect signals deliberately; guard references that can be freed during streaming. Keep player-owned/drivable entities separate from ambient NPC pools and generated proxies.
- Avoid per-frame allocations, unbounded node creation, and one-light-per-instance patterns in world-scale paths. Reuse pools, batch repeated geometry, and expose useful counters for developer diagnostics.
- Treat imported assets and `.godot/` as generated/imported state according to `.gitignore`. Commit source assets and exports only when the repository's asset workflow expects them; never include editor caches or machine-specific captures.

## Reusable module boundaries

- Keep modules independently understandable and benchmarkable. A module should own its algorithms and data contract; world scenes should adapt terrain, roads, weather, or gameplay inputs into that contract.
- Avoid direct dependencies from reusable `addons/` systems into `world/`, a specific district, or UI. Pass observers, terrain sampling, weather, and callbacks explicitly through setup/configuration APIs.
- Prefer deterministic seeds and explicit configuration for procedural generation so results can be reproduced, compared, and reviewed.
- When changing a module API, update its README/docs, example or fixture, and dependent callers in the same change. Preserve a small standalone test or demo path where the module already has one.
- Keep prototype generators and review tools separate from the playable world pipeline. A preview is not evidence that gameplay loads or streams the generated result.

## Procedural art and visual QA

- For Blender-authored procedural assets, preserve editable source files and make the export reproducible. Keep geometry, collision, UVs, material assignments, lighting metadata, and interaction metadata aligned across source and runtime exports.
- Check the asset at realistic scale and from gameplay camera distances. Inspect seams, intersections, collision access, texture repetition/UV channels, light direction, and night visibility. A successful import does not guarantee a correct render.
- Keep visual fixes scoped to the requested asset/scene unless the user asks for a broader retrofit. Avoid replacing a failing texture/atlas with another opaque workaround; validate UV channel usage and material sampling directly.

## Documentation and decisions

- Update the closest README or feature document when behavior, controls, setup, exports, or module contracts change. Explain intent and constraints, not code line-by-line.
- Record durable architectural choices in `docs/decisions/` as sequential ADRs when a decision is costly to reverse. Do not create an ADR for a routine local fix.
- Keep docs grounded in the checked-in implementation. If a workflow is not automated or a test was not run, say so plainly.

## Git and handoff

- Start by checking `git status --short`; never overwrite or discard pre-existing user work.
- Keep commits focused and use a descriptive conventional prefix such as `feat:`, `fix:`, `docs:`, or `chore:`. Before committing, inspect the staged diff and check for secrets, caches, captures, and unrelated files.
- Do not amend, force-push, reset, clean, or rewrite shared history unless the user explicitly asks. Push only the intended branch and report the resulting commit/remote status.
- Do not claim tests, benchmarks, screenshots, or editor validation that were not actually performed.
