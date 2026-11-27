# Borderline countryside playtest

Extend the continuous Ban Klang world east of Market Road with a rural junction, a rain shelter, and a low wetland. Use simple meshes to test placement, weather and traffic.

- Generate the terrain proxy from world-space height samples. Keep the sampling boundary compatible with a future Terrain3D provider.
- Give each road segment and junction a stable ID. Use the same sampled cross sections for the paved mesh, collision, map footprint and scatter exclusion. Use lane paths and a marked pedestrian crossing for the first traffic behaviors.
- Sample precipitation in world space. Feed rain, wet surfaces, sky and driving behavior from one weather state. Author rain shelter with ordinary scene collision.
- Start cloud rendering with a world-space noise volume, height profile, sunlight attenuation and bounded ray steps. Reference implementations include [three-clouds-webgpu](https://github.com/johnfewell/three-clouds-webgpu), the [Three.js 3D Tiles example](https://github.com/mrdoob/three.js/pull/33292), and the local Cloudline Flight Lab, especially `volumes.js`. Use a full-resolution march on Compatibility and the half-resolution sky pass on Forward+.

Run both command-line playtests after integration. Review dry, rainy and sheltered views using the same camera setup. Track production work in [the checklist](todo.md).
