---
name: visual-performance-qa
description: Diagnose visual defects or rendering and gameplay performance regressions in Borderline using reproducible scene checks, screenshots, and useful metrics.
---

# Visual and performance QA for Borderline

Use when a scene looks wrong, a visual change needs verification, or gameplay has become slow. Consult `AGENTS.md`, `README.md`, the relevant feature notes, and the devtools before changing code.

## Reproduce first

- Identify the exact scene, camera position/direction, time/weather state, player mode, and interaction state that exposes the problem.
- Reproduce from the same scene and relevant configuration. For visual bugs, capture the rendered frame with a display renderer; a headless test cannot verify appearance.
- For performance problems, use the developer metrics panel (F10) and preserve a baseline before attributing the cause. Inspect frame time/p95, script and physics time, render CPU/GPU, draw calls, objects, triangles, nodes/resources, physics bodies, VRAM, rain counters, and active regional tiles where available.
- Change one suspected subsystem at a time and compare the same camera/state. Be careful not to diagnose from a single FPS reading or a capture with a different renderer/resolution.

## Rendering-specific checks

- Verify scale, transforms, occlusion/culling distance, collision/visual alignment, material UV channel usage, light range and direction, transparency, and day/night behavior as applicable.
- For rain/clouds, test multiple camera headings and vertical angles, sheltered and exposed areas, clear and storm states, and across the edges of the district/region.
- For interiors and glazing, inspect inside and outside, near and far, with room lights on/off, and with blinds/curtains in each supported state.
- Prefer removing or replacing an incorrectly sampled atlas/material to layering unverified shader workarounds. Validate the actual UV set and renderer support.

## Performance-specific checks

- Separate CPU script, physics, render CPU, and GPU costs before optimizing. Inspect scene/object counts and subsystem counters to find why costs scale with distance or scene size.
- Check toggles, pooling, culling, visibility ranges, and resource lifetime at both near and far views. Ensure disabled systems actually stop expensive work rather than only hiding their visuals.
- Use the existing benchmark/smoke scripts where available. Record renderer, resolution, scene/seed, camera state, duration, and the values compared.

## Report honestly

Provide the reproduced condition, root cause evidence, specific fix, before/after validation, and any untested conditions. If the issue cannot be reproduced, say which conditions were tried rather than claiming it is fixed.
