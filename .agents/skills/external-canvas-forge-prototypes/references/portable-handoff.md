# Portable prototype handoff

## Part manifest contract

This JSON is an interchange description, not Building Forge's Building IR schema and not an engine-native scene. Keep it plain JSON with no functions or framework-specific objects.

```json
{
  "format": "borderline_asset_prototype_v1",
  "asset_id": "sample_asset",
  "category": "prop | furniture | vehicle | building_part | machine | environment",
  "units": "meters",
  "coordinate_system": {
    "x": "right",
    "y": "up",
    "z": "front",
    "origin": "Describe exact pivot/origin placement"
  },
  "parameters": {
    "width_m": 1.0,
    "height_m": 1.0,
    "depth_m": 1.0,
    "seed": 1
  },
  "bounds_m": {
    "min": [-0.5, 0.0, -0.5],
    "max": [0.5, 1.0, 0.5]
  },
  "parts": [
    {
      "id": "stable_part_id",
      "role": "structural | trim | glass | fabric | control | collision | decoration",
      "geometry": {
        "kind": "box | cylinder | beam | plane | custom_mesh",
        "dimensions_m": [1.0, 1.0, 1.0],
        "segments": 12
      },
      "transform": {
        "position_m": [0.0, 0.5, 0.0],
        "rotation_deg_xyz": [0.0, 0.0, 0.0],
        "pivot": "center"
      },
      "material": {
        "name": "painted_steel",
        "base_color_srgb": "#777777",
        "metallic": 0.65,
        "roughness": 0.55,
        "texture_reference": null
      },
      "collision": "solid | trigger | none"
    }
  ],
  "port_notes": ["Preserve the base pivot at floor level."]
}
```

The example values are placeholders. Replace them with measured values matching the interactive prototype. Every part position is relative to the asset origin; dimensions and bounds are in meters. Name parts semantically, not by arbitrary generated index. For custom geometry, include enough mesh/topology or parametric construction notes for the local Blender owner to recreate it.

## Copy-ready external-agent prompt

Paste this prompt into an external coding website's Canvas agent and replace the bracketed fields:

> Create an interactive prototype of **[one asset or asset variant]** in this website's Canvas/HTML preview for Borderline, a Godot 4.7 open-world game with a grounded photoreal art target. “Canvas” means this website's preview feature; use its supported technology, not a required framework. Three.js is a common option if already available and suitable. You do not have access to the game's repository, shell, Blender, or Godot, so do not claim local integration or engine validation.
>
> Use only the provided website sandbox and its available dependencies. Make the shape procedural and interactive with controls for **[2–5 useful parameters]**. Prefer an orbitable 3D view when supported. Preserve realistic meter-scale proportions. Project coordinates are meters with +X right, +Y up, +Z front; define the origin/pivot explicitly. Use the supplied reference and do not invent unseen details.
>
> Deliver: (1) a working preview in this website's Canvas, (2) source for the key preview component/page, (3) full `borderline_asset_prototype_v1` JSON manifest whose dimensions/transforms/materials update with the controls, and (4) concise notes for recreating the named parts as Blender objects/collections, including collision intent. If the request is a building-layout edit, provide an IR patch separately; do not mislabel the generic part manifest as Building IR.
>
> Before handoff, use the available browser preview to check the default view and each control, verify all part bounds and intentional intersections, and report exactly what you could not test. Blender baking, Godot import, collision, and gameplay checks belong to the local project owner.

## Example contribution boundaries

Good assignments: “Make a parameterized 1.2 m wide × 2.1 m high sliding-glass door assembly with frame, two leaves, handles, sill, origin at frame center floor; export named parts and material intent”; “Prototype a desk lamp with arm segments, shade, bulb/control zone, and toggleable emissive preview”; “Compare three curtain/blind opening ratios while keeping window dimensions fixed.”

Too broad for a context-free web agent: “Build the whole hotel interior and integrate it”; “Make the map photoreal”; “Recreate the full Godot Building Forge pipeline.” Split broad work into single assets or one view/state at a time.
