# Explore the approved region

Open [Regional Exploration](../world/exploration/regional_exploration.tscn) and press **F6** in Godot. This scene uses the approved terrain snapshot at **320 × 256 km**, seed **88807732**, and the [approved backbone](../terrain-v4-88807732-ff07e9a6/backbone-proposal.json). It starts in survey flight above Gulf Port.

| Input | Action |
|---|---|
| WASD and mouse | Move and look |
| Space / Ctrl | Climb / descend while flying |
| F | Land on dry terrain or return to flight |
| R | Cycle flight speeds through 45, 200, 900 and 3,000 m/s |
| M | Open the regional map |
| Shift + click on the map | Fly to that point. You can also pick a destination and use **Fly to**. |
| B | Toggle aerial backbone guides |
| Esc / left click | Release or recapture the mouse |

The explorer reads the signed elevation and water mask directly from the selected export. The water metadata stores lake elevations. The regional surface uses the original **1 km** horizontal sample spacing and real elevation in metres. It builds terrain collision around the walking player and periodically moves the render origin to keep the camera and player near zero. The approved backbone is visible on the map and as aerial alignment guides. [Godot large world coordinates](https://docs.godotengine.org/en/stable/tutorials/physics/large_world_coordinates.html)

## Regional population

The [population module](../addons/regional_population/) reads settlement anchors from the regional network export. It uses City Blocks to subdivide port, hub, town and village lots. Building proxies leave space for the approved backbone and have collision near the walking player. City batches stay visible at flight altitude, woodland tiles load around the player, and animated waterbird and deer proxies appear near suitable shore and woodland. Use **Wildlife · Coast** or **Wildlife · Woodland** in the map's destination list to visit a habitat at observation height. [Godot MultiMesh](https://docs.godotengine.org/en/stable/classes/class_multimesh.html)

This pass gives the region populated skylines, vegetation and moving fauna. Bridge decks, graded streets, building interiors and close range habitat detail need their own integration.

## Use the city research on the first district

Start with one Gulf Harbor district and open it from the regional scene. Use a local terrain grid with shore, flood, slope and protected space masks. Add population, use, street pattern and height controls to give the port, commercial streets and homes different rules.

1. Reserve a connection to the approved backbone at **Port Junction**. Grow local streets from entrances, waterfront access and development priorities. Keep segment proposals separate from land checks, junction snapping and loop closure. A priority queue is a candidate implementation for the street growth step. [Parish and Müller, Procedural Modeling of Cities](https://doi.org/10.1145/383259.383292)
2. Extract blocks from closed street boundaries, then subdivide by street frontage, access and zoning. Reuse City Blocks where its inputs fit. Use the Road Corridor module for grading and terrain joins.
3. Generate simple building volumes first. Check whether a player can walk from the regional road into a local street and reach a destination. Add facade rules, interiors and finer detail where that route needs them.

The district is the first place to compare organic streets and a planned grid using the same conditions. After it plays well, reuse the generator for the inland hubs with their own control maps.
