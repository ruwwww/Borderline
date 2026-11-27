# Canal Road terrain grading

The former ground sampler deliberately left clearance below the pavement. The pavement and terrain then used independent triangulations at the road edge. From the side, the asphalt read as a suspended sheet. A player could also meet a sudden rise at the edge. Centerline and lane raycasts missed this because their paths stayed inside the asphalt.

## What the references show

- **Civil cross section.** The crown carries water from the center toward the shoulder. The shoulder continues at a distinct cross slope, and the hinge point marks the start of the roadside slope. FHWA’s examples show 2% lane cross slope and several shoulder and roadside profiles. [FHWA roadway cross sections](https://highways.dot.gov/media/261721) · [FHWA roadside geometry definitions](https://highways.dot.gov/safety/local-rural/maintenance-drainage-features-safety/appendix-clear-zone-description)
- **Terrain grading in the literature.** Galin and colleagues refine terrain near the route, set elevations along the road corridor, and blend from the road’s cross section to the original ground. Where the route sits below the terrain, the process cuts into the ground. Where it sits above, the process fills beneath it. Figures 17 and 20 show the cross section and the transition. [Galin et al., Procedural Generation of Roads](https://perso.liris.cnrs.fr/egalin/Articles/2010-roads.pdf)
- **In-engine tools.** Unreal’s Landscape Splines adjust both terrain height and material weights using the spline width and lateral falloff. The Godot Road Generator’s Terrain3D connector similarly exposes side margin and falloff. Its maintainer notes that steep or twisted segments can need cleanup and that its ray-traced leveling has a limitation at procedural intersections. [Unreal Landscape Splines](https://dev.epicgames.com/documentation/en-us/unreal-engine/landscape-splines-in-unreal-engine#applying-splines-to-the-landscape) · [Godot Road Generator Terrain3D connector](https://github.com/TheDuckCow/godot-road-generator/wiki/Using-the-Terrain3D-Connector#known-limitations)

## Application in Borderline

Grade the at-grade corridor from the road alignment. The prototype profile targets a 2% crown, a roughly 1.6 m shoulder with 4% crossfall, and a gradual tie-in to the original terrain. Beside the district join, ease in the crown to match the existing street profile. Those dimensions are prototype choices for visual scale, drainage cues, and player traversal.

Use one triangulated surface throughout the asphalt, shoulder, and neighboring ground. The road footprint determines material coverage, and collision comes from the same triangles. Markings and road users sample the finished grade. This fits the current rural corridor and its T-junction. Bridges, retaining walls, and deliberate curbs can use dedicated geometry with authored contact edges and explicit walkable transitions. [Godot static trimesh collision](https://docs.godotengine.org/en/stable/classes/class_concavepolygonshape3d.html) · [Godot Road Generator bridge setup](https://github.com/TheDuckCow/godot-road-generator/wiki/Using-the-Terrain3D-Connector#high-level-setup)

For future terrain tiles and LODs, preserve the road profile across tile edges and keep near-player collision aligned with the rendered grade. Material-mask resolution controls visual edge detail. Terrain vertex spacing controls the shape of the shoulder and its tie-in. Recheck both when migrating the corridor to Terrain3D. [Terrain3D terrain and LOD architecture](https://terrain3d.readthedocs.io/en/stable/docs/system_architecture.html)

## Regression coverage

Sample collision from the paved surface out through each shoulder. Walk the player capsule across both sides of straight sections, curves, junction approaches, and the district connection. Inspect low side views for exposed gaps and floating paint. A lane-center raycast remains useful for traffic and covers a different part of the road.

The original surface failed 13 of 28 lateral controller walks. The largest change across an 11 cm interval at the asphalt edge was 79.9 cm. The unified surface passed all 28 walks, and the largest change across the same sampled edges fell to 4 mm. The regression also checks the crown, shoulder falloff, junction approaches and the connection to Market Road.

The [Road Corridor module](../addons/road_corridor/README.md) keeps the grade profile and footprints independent of Ban Klang. Its neutral benchmark measures footprint generation, the material-mask bake and terrain grading.
