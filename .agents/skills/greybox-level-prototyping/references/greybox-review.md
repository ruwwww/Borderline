# Greybox review and handoff

## Quick review rubric

Review from the viewpoint the player will actually use. Mark each item as `pass`, `fail`, or `not checked`:

1. **Scale:** Human/vehicle reference fits; doors, corridors, stairs, furniture and ceilings preserve usable clearances.
2. **Route:** Entry to objective to exit is continuous and understandable; no wall, furniture, prop, or collision closes the route accidentally.
3. **Collision:** Walkable surfaces connect cleanly; there are no invisible blockers, floating steps, gaps, or decorative meshes used as accidental floors.
4. **Spatial hierarchy:** Main route, destination, landmarks, and optional spaces can be distinguished without final art or texture.
5. **Sightlines:** Player-height view has the intended visibility and concealment; important doors/interactions can be found from the planned approach.
6. **Interactions:** Door swing/slide, switch, desk, vehicle approach, or other interaction area is reachable without entering unrelated geometry.
7. **Handoff consistency:** IDs, units, axes, origin, bounds, material roles and parameters agree between preview and manifest/Building IR.

Do not call a failed or untested item a pass. Record one or two screenshots/views that show the most important route and any failure.

## Contribution handoff

```text
Prototype ID:
Question this blockout answers:
Route tested:
Units / axes / origin:
Dimensions tested:
Files or Canvas source:
Manifest or Building IR:
Views reviewed:
Checks: scale / route / collision / hierarchy / sightlines / interactions
Result: pass | needs revision | not tested
Known overlaps or assumptions:
Recommended next blockout edit:
```

Keep the first pass easy to revise. A greybox demonstrates spatial intent; it does not establish final mesh topology, material quality, collision productionization, Blender export correctness, or Godot runtime performance.
