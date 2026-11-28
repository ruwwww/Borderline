# Agent asset contribution package

## Suggested contribution folder

Keep each agent's work separate so it can be reviewed, consumed once, promoted to a shared pool, or rejected without collisions:

```text
assets/agent_contributions/<asset_id>/
├── asset_manifest.json
├── source/                 # .blend, generator code, or Canvas source when available
├── preview/                # screenshots or turntable views supplied by the producer
└── README.md               # provenance, intended use, validation and review status
```

This is a suggested intake layout, not an existing Forge import API. Do not claim it is automatically discovered by Godot or Building Forge. Never overwrite another contribution folder; use a unique stable ID.

## Manifest contract

Keep the manifest plain JSON so an external agent can emit it without project tools. For geometry details, the `parts` and coordinate conventions should follow `borderline_asset_prototype_v1` from the `external-canvas-forge-prototypes` skill. This intake wrapper adds lifecycle and provenance fields:

```json
{
  "format": "borderline_asset_contribution_v1",
  "asset_id": "desk_lamp_industrial_a",
  "display_name": "Industrial Desk Lamp A",
  "category": "prop",
  "source_agent": "external agent or contributor name",
  "source_files": ["source/desk_lamp.blend"],
  "preview_files": ["preview/front.png", "preview/side.png"],
  "provenance": {
    "created_from": "original | supplied_reference | modified_asset",
    "license": "user_created | SPDX identifier | unknown",
    "attribution": []
  },
  "units": "meters",
  "coordinate_system": {"x": "right", "y": "up", "z": "front", "origin": "base center at floor"},
  "bounds_m": {"min": [-0.2, 0.0, -0.2], "max": [0.2, 1.4, 0.2]},
  "parts": [],
  "intended_use": ["hotel bedside table", "office desk"],
  "surfaces_or_slots": ["desk_top", "nightstand_top"],
  "collision": {"intent": "solid base; no collision for shade details", "verified": false},
  "validation": {
    "manifest": "not_run | passed | failed",
    "blender_bake": "not_run | passed | failed",
    "visual_review": "not_run | passed | failed",
    "godot_import": "not_run | passed | failed"
  },
  "pool_status": "pending_review",
  "human_review": {"reviewer": null, "decision": "pending", "notes": ""}
}
```

`parts` may be the `borderline_asset_prototype_v1` named-part data or a documented source-specific representation; do not claim two formats are interchangeable without an adapter. Keep validation statements truthful and distinguish geometry preview, Blender bake, and Godot import.

## Lifecycle

```text
received → isolated → one-off-ready
                    ↘ pending_review → approved → pooled
                                      ↘ rejected / revise
```

- **received:** source or handoff arrived; fields may be incomplete.
- **isolated:** unique ID and package exist; no shared consumers.
- **one-off-ready:** local owner validated the source/bake for one named plan or scene. This does not imply pool approval.
- **pending_review:** evidence is assembled; canonical pool remains unchanged.
- **approved:** a human explicitly recorded a decision for this asset and its current version.
- **pooled:** local owner integrated the approved item into its canonical source/catalog and verified a representative consumer.
- **rejected / revise:** do not delete the source; record reasons and next action.

Only the local owner updates `pool_status` to `approved`/`pooled`, and only after a human review decision is present. If source content changes materially after approval, return it to `pending_review`.

## Human review checklist

- Does the reference/source have clear reuse rights and attribution?
- Are real meter dimensions, origin, axis/front direction, and bounds explicit and correct?
- Does the model match the intended visual target and reference at gameplay scale?
- Are all part intersections intentional? Does it fit the specified surface/slot and leave the expected interaction/circulation clearance?
- Are material slots, roughness/metalness/emission, transparency, and texture references useful and reproducible?
- Is collision intent appropriate and tested separately from decorative detail?
- Can the source or generator be reproduced, and is the output stable/deterministic?
- Does the candidate add value beyond existing pool entries, and is its stable ID unique?

## Building Forge pool integration

For scatter/fit-out props, `modules/building_forge/scatter_assets.json` currently stores entries with `name`, `prototype`, metric `size`, and `parts` (`shape`, `pos`, `dims`, `material`), with optional `slots`. `interior_furnishing.py` reads this catalog to place assets; `blender_compiler.py` bakes the part records. The external HTML prototype exporter is source-specific. When promoting an asset, document the translation from the contribution manifest, preserve the original package, update the source/export/catalog as appropriate, add a test for the new catalog contract or placement invariant, and bake a representative plan before marking the pooled asset ready.
