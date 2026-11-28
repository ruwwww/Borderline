---
name: godot-gameplay-systems
description: Build or change Borderline gameplay systems in Godot, including player control, NPCs, vehicles, interaction, interiors, weather, and developer tools.
---

# Godot gameplay systems in Borderline

Use this skill for runtime gameplay and system behavior in the Borderline Godot project. First read the root `AGENTS.md`, `README.md`, and the owner module's README or feature notes.

## Design constraints

- Target the project's checked-in Godot 4.7 version. Prefer typed GDScript and explicit configuration over scene-tree guessing.
- Keep reusable systems in their owning `addons/` or `control/` module. Keep map-specific adaptation in `world/` and presentation in `ui/` or `developer/`.
- Reusable modules should not reach into `world/` to find a particular map. Pass observers, terrain sampling, weather, and callbacks through setup methods or typed configuration.
- Preserve coordinate-space boundaries. Check whether values are global, region-local, or scene-local before moving characters, vehicles, props, and markers.
- Keep player-controlled vehicles and other persistent gameplay entities distinct from pooled ambient NPCs and disposable proxies.
- Expose meaningful tuning through exported properties or configuration resources when designers need to change it. Avoid adding a new framework for a one-scene behavior.
- For world-scale behavior, consider streaming, culling, pooling, physics cost, and developer-visible counters as part of the feature rather than a later cleanup.

## Implementation loop

1. Trace the scene setup, owning module, callers, and existing smoke tests. Check `git status` and do not overwrite unrelated changes.
2. State the behavior invariant in code or a short note when it is not obvious (for example, disabling ambient traffic must not disable the player's car).
3. Implement the smallest end-to-end slice, including its scene hookup and user-facing control when relevant.
4. Run the closest existing headless smoke test for logic changes. For visual behavior, use the display renderer and inspect the affected gameplay view; headless startup only validates loading and scripts.
5. Review the diff and report what was tested and what remains unverified.

## Existing project landmarks

- Character and equipment control: `player/` and `control/`.
- Traffic and vehicle control: `addons/traffic_system/`, `addons/vehicle_system/`, and `control/vehicle_boarding.gd`.
- Enterable buildings, doors, and lighting: `addons/enterable_buildings/`.
- Gulf Port integration: `world/gulf_port/`.
- Developer movement, bookmarks, metrics, and debug controls: `developer/`.
- Existing behavioral checks: `tests/*_smoke.gd`.

Update the owning module docs and all direct callers when changing a reusable API. Keep scene controls discoverable and avoid stealing gameplay input while a developer UI text field is focused.
