# Gulf Port weather

The playable Gulf Port scene uses the same weather field and rain renderer as Ban Klang. Gulf Port's moving local storm starts inland, about 11 km east and 8 km north of the district origin. The field stores storm position and wetness in map coordinates. When the world rebases, the sky and road material get the new scene origin and the rain renderer discards drops and collision hits from the old coordinates.

Rain fills a 16 m radius around the active camera. The streak shader projects the motion of each drop in the current view, and end-on drops have a minimum visible size. The two instanced batches follow the camera. A ray along the fall path checks for overhead cover and finds ground impacts. Drops can still render in open air beyond collision streaming range. [Godot MultiMesh](https://docs.godotengine.org/en/4.7/classes/class_multimesh.html) · [Godot spatial shader inputs](https://docs.godotengine.org/en/4.7/tutorials/shaders/shader_reference/spatial_shader.html#vertex-built-ins)

Clouds sample wind-advected 3D noise with separate controls for broad coverage, volume shape and edge erosion. The regional layer spans roughly 1.37–3.26 km above sea level. Compatibility uses 19 samples along each visible sky ray. Forward+ runs 26 samples at half resolution. The cubemap uses the atmosphere alone. This background pass draws clouds where the sky is visible, so the terrain still occludes them when looking down from above. [Godot sky shaders](https://docs.godotengine.org/en/4.7/tutorials/shaders/shader_reference/sky_shader.html) · [Godot 4.7.2 Compatibility sky draw](https://github.com/godotengine/godot/blob/4.7.2-stable/drivers/gles3/rasterizer_scene_gles3.cpp#L818-L920)

Gulf Port uses depth fog for atmospheric perspective. On a clear day it begins about 25 m from the camera and fades the horizon over several kilometers. In heavy rain the blend moves closer, and at dusk nearby sunlit haze picks up warmth. The sky's lowest band uses the same base color as the fog to blend land into the horizon. **H** toggles scene fog for comparison. Depth fog runs in Compatibility and Forward+. Godot's lit fog volumes run in Forward+ and suit local effects such as mist in a pool of light. [Godot fog settings](https://docs.godotengine.org/en/4.7/tutorials/3d/environment_and_post_processing.html#fog) · [Volumetric fog range and lighting](https://docs.godotengine.org/en/4.7/tutorials/3d/volumetric_fog.html)

## Verification

Run from the Borderline project directory.

```powershell
godot_console --path . --resolution 740x460 --fixed-fps 60 --script res://tests/rain_visibility_smoke.gd
godot_console --headless --path . --fixed-fps 60 --script res://tests/gulf_port_weather_smoke.gd
godot_console --path . --resolution 960x540 --disable-vsync --fixed-fps 60 --script res://tests/gulf_port_weather_smoke.gd -- --capture-folder "$env:TEMP/borderline-weather-captures"
godot_console --path . --resolution 1100x660 --fixed-fps 60 --script res://tests/gulf_port_weather_smoke.gd -- --capture-haze "$env:TEMP/borderline-haze"
```

The rain test compares rendered pixels at eight headings and steep camera angles. It also checks a new position outside the original rain bounds, an airborne view, a covered view and clear weather. The Gulf Port test uses the gameplay scene and checks keyboard shortcuts, wetting and drying, traffic lights and weather through a rebase. Its display mode captures clear, storm and storm with clouds switched off from the same street camera.

The haze comparison pauses the same dusk camera for both images and compares RGB changes in the foreground and distant terrain.
