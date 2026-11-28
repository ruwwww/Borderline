# Regional map port

Port the existing Borderline gameplay systems to the approved **320 × 256 km** map, seed **88807732**, with its approved backbone. The intentional behavior change is city layout generation. Use the existing assets, road and terrain grading, building and interior lifecycle, traffic, pedestrians, player controls, GPS, weather, day–night cycle and developer tools on the new map.

## 1. Connect the existing world systems to the snapshot

Use the regional snapshot for bounds, elevations, water, settlement anchors and the approved backbone. Put the scene and coordinate adaptation in one place. Bind the existing map, weather and developer tools to the scene's services rather than assume Ban Klang node paths and fixed coordinates. Bind freight, customs and civic interactions to their placed points while retaining their existing progression. Ensure the streaming and origin shift distinguish persistent world positions, used for weather, routes and saved bookmarks, from local positions used for rendering and physics.

Review by opening the regional scene, moving and using the existing world map, weather controls and developer teleport. Check that waypoint and player positions agree before and after a rebase.

## 2. Use citygen for street layout

Run a deterministic Godot 4 layout generator per settlement. Feed it the approved road access points, district bounds, density and pattern controls, and terrain and water restrictions. Adopt the priority queue, `globalGoals` for proposal and branch timing, and `localConstraints` for rejection, snapping, intersection splitting and loop closure. Larger streets within a city grow from fixed access points. Their profile and mesh come from Road Corridor. The approved regional backbone supplies the access geometry for this step. [Author's algorithm notes](https://www.tmwhere.com/city_generation.html) · [Upstream source and Godot 3 port](https://github.com/t-mw/citygen)

Extract block faces from the resulting street graph. Feed compatible blocks to City Blocks and derive frontage-aligned lots for irregular faces. Pass those lots to the existing building kit selection and Enterable Buildings. In the upstream demo, random placement and SAT handle building overlap. Here, street frontage and existing lot validation also support entrances, map polygons and streamed interiors. If adapting code directly, retain the upstream MIT and applicable third-party notices. [Upstream license](https://github.com/t-mw/citygen/blob/master/LICENSE)

## 3. Play one complete district, then apply the port across the map

Start with Gulf Port to validate an end-to-end dependency chain before applying the same layout and gameplay flow to the other settlement anchors. Use the approved backbone to locate the regional approach. Refine the terrain locally where streets need physical profiles. Road Corridor supplies the common road geometry, collision tie-ins, map footprints and lane routes. Feed those routes to the existing TrafficManager, PedestrianManager and GPS, and use the existing building catalogue and streamed fit-outs.

Review by walking onto the road from both shoulders, driving a car through the district, seeing NPC traffic and pedestrians use the network, opening a mapped interior, and flying or teleporting to an inland settlement. Check that the same seed produces the same graph and that entrances and objects clear the road and parcels. Expand residency by cell rather than instantiating every interior and collider together.

Use the existing countryside and region vegetation and World Visibility code with the new terrain inputs. The workspace audit found no pre-existing Ban Klang animal system to port. The parallel bird/deer proxy and box-city population pass are outside the gameplay port.

Implementation order and checkpoints are tracked in [the development checklist](todo.md#regional-map-port).

# Borderline countryside playtest

Extend the continuous Ban Klang world east of Market Road with a rural junction, a rain shelter, and a low wetland. Use simple meshes to test placement, weather and traffic.

- Generate the terrain proxy from world-space height samples. Keep the sampling boundary compatible with a future Terrain3D provider.
- Give each road segment and junction a stable ID. Use the same sampled cross sections for the paved mesh, collision, map footprint and scatter exclusion. Use lane paths and a marked pedestrian crossing for the first traffic behaviors.
- Sample precipitation in world space. Feed rain, wet surfaces, sky and driving behavior from one weather state. Author rain shelter with ordinary scene collision.
- Start cloud rendering with a world-space noise volume, height profile, sunlight attenuation and bounded ray steps. Reference implementations include [three-clouds-webgpu](https://github.com/johnfewell/three-clouds-webgpu), the [Three.js 3D Tiles example](https://github.com/mrdoob/three.js/pull/33292), and the local Cloudline Flight Lab, especially `volumes.js`. Use a full-resolution march on Compatibility and the half-resolution sky pass on Forward+.

Run both command-line playtests after integration. Review dry, rainy and sheltered views using the same camera setup. Track production work in [the checklist](todo.md).
