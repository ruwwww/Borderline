# Smart Camera System Research & Architecture

**Borderline · Godot 4.7.2 (GL Compatibility) · 27 November 2026**

Replace the bare `SpringArm3D` + post-hoc `Camera3D.h_offset` rig in `player/player.tscn` and `player/player.gd` with a standalone, reusable `addons/smart_camera/` module driven by multi-stage `PhysicsDirectSpaceState3D.cast_motion()` sweeps, predictive feelers, asymmetric damping, GL Compatibility–safe avatar fading/hiding, and unified perspective modes (**1P**, **3P-Back**, **3P-Front**).

---

## 1. Diagnosis of Borderline's Current Camera Failures

Auditing `player/player.tscn`, `player/player.gd`, `project.godot`, `assets/character/casual_walker_godot.glb`, `addons/vehicle_system/drivable_car.gd`, and all seven baked building floor plans (`assets/buildings/*/*_plan.json`) exposes five concrete root causes behind the indoor camera bugs.

### 1.1 Borderline Interior Envelope vs. Current Camera Geometry

Measured across all seven Cambodia × Thailand building kits (`assets/buildings/*/*_plan.json`):

| Archetype | Footprint (m) | Story Height (m) | Clear Ceiling (~m) | Entry / Passage Width (m) | Door Height (m) | Stair Width (m) | Min Stair Headroom (m) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `shophouse_single` | 4.50 × 14.00 | 3.30 | 3.12 | 1.80 / **1.40** | 2.45 | **1.25** | **2.08** |
| `shophouse` | 8.40 × 14.00 | 3.40 | 3.22 | 2.20 / 1.80 | 2.45 | 1.91 | 2.20 |
| `apartment` | 18.00 × 15.00 | **3.10** | **2.92** | 2.20 / 1.80 | 2.45 | 2.00 | **2.06** |
| `hotel` | 22.00 × 16.00 | 3.20 | 3.02 | 2.60 / 2.00 | 2.45 | 2.00 | 2.18 |
| `office` | 20.00 × 18.00 | 3.40 | 3.22 | 2.60 / 2.00 | 2.45 | 2.00 | 2.20 |
| `civic_grocer` | 22.00 × 20.00 | 3.40 | 3.22 | 2.60 / 2.00 | 2.45 | 2.00 | 2.20 |
| `civic_office` | 28.00 × 20.00 | 3.40 | 3.22 | 2.60 / 2.00 | 2.45 | 2.00 | 2.20 |

Player body (`player/player.tscn:6-11, 28-41`): capsule `radius = 0.32 m`, `height = 1.78 m`; `CameraYaw` at `y = 1.52 m`; `SpringArm3D` with `spring_length = 4.25 m`, default pitch `-0.24 rad` (`-13.75°`), `SphereShape3D(radius = 0.46 m)`, `margin = 0.16 m`; `Camera3D` with `fov = 66.0°`, `near = 0.08 m`, and `h_offset = ±0.43 m` (`player/player.gd:148`).

### 1.2 Exact Failure Modes

1. **Unchecked lateral `Camera3D.h_offset` clips straight through side walls (`player/player.gd:147-148`).**
   - In Godot's C++ source (`scene/3d/camera_3d.cpp`, `Camera3D::_get_adjusted_camera_transform()`), `h_offset` translates the rendered camera origin sideways along local `+X`: `tr.origin += tr.basis.get_column(0) * h_offset`.
   - `SpringArm3D` sweeps strictly along its own local `+Z` centerline (`scene/3d/physics/spring_arm_3d.cpp`) and is completely blind to child `Camera3D.h_offset`.
   - `player.gd:147-148` scales `h_offset` by `available = clampf(arm.get_hit_length() / arm.spring_length, 0.0, 1.0)`, which shrinks `h_offset` **only when an obstacle sits behind the player**, never when a wall sits directly to the left or right.
   - In `shophouse_single`, the stairwell is `1.25 m` wide and the interior passage is `1.40 m` wide. Walking near a side wall leaves the rear centerline unobstructed (`available = 1.0`) while `h_offset = ±0.43 m` shoves the camera center and its near plane (`r_corner ≈ 0.133 m` at `near = 0.08 m`, `fov = 66°`, 16:9) directly inside the adjacent wall or stair balustrade.

2. **Oversized collision sphere (`radius = 0.46 m` + `margin = 0.16 m`) and long elevated arm (`4.25 m`) snag on doors, ceilings, and stairwells (`player/player.tscn:10-11, 31-36`).**
   - A `0.46 m` sphere plus `0.16 m` margin gives an effective collision diameter of up to **`1.24 m`** — virtually identical to the `1.25 m` `shophouse_single` stairwell and wider than half of a `1.40 m` doorway.
   - At `spring_length = 4.25 m` and default pitch `-0.24 rad`, the desired camera sits `4.13 m` behind the player (wider than the entire `4.06 m` interior width of `shophouse_single`!) and `1.01 m` above `CameraYaw` (`y = 2.53 m`). Adding the `0.46–0.62 m` probe radius puts the top of the sweep at **`y = 2.99–3.15 m`**, colliding continuously with `2.45 m` doorway lintels, `2.92 m` apartment ceilings, and `2.06–2.08 m` stair soffits.
   - By contrast, the exact mathematical near-plane corner bounding radius at `near = 0.08 m`, `fov = 66°`, aspect `16:9` is:
     $$h_{\text{near}} = 0.08 \cdot \tan(33^\circ) \approx 0.052\text{ m}, \quad w_{\text{near}} = 0.052 \cdot \tfrac{16}{9} \approx 0.092\text{ m}, \quad r_{\text{corner}} = \sqrt{0.08^2 + 0.052^2 + 0.092^2} \approx 0.133\text{ m}$$
     Even at ultrawide `21:9` and `fov = 75°`, $r_{\text{corner}} \approx 0.175\text{ m}$. A `0.20 m` camera probe (`margin = 0.02 m`) is mathematically safe against near-plane clipping while less than half the width of the current `0.46 m` sphere.

3. **Zero asymmetric damping, zero occlusion hysteresis, and physics-step snap jitter (`SpringArm3D`).**
   - Godot's `SpringArm3D` sets its child's `origin.z = current_spring_length` directly every physics tick with no pull-out damping and no minimum occlusion debounce.
   - Walking past thin geometry — `0.26 m` veranda columns (`shophouse_single_plan.json:569`), stair handrail posts, or door frames — snaps the camera from `4.25 m` → `0.6 m` → `4.25 m` in two physics ticks (33 ms).
   - No predictive side/top feelers exist, so orbiting the camera toward a wall slams instantaneously upon centerline impact rather than pre-compressing smoothly.
   - Rotating `camera_yaw` and `arm` inside `_physics_process` (`player/player.gd:89-92`) locks camera look updates to 60 Hz physics ticks, causing micro-stutter on >60 Hz displays unless decoupled with physics interpolation.

4. **Avatar head/body blocks the view on close compression — and `GeometryInstance3D.transparency` does not work in Borderline's renderer.**
   - When compressed inside tight corridors/stairs (`d < 0.9 m`), `player.gd` does nothing to fade or hide `Avatar`, so the back of the character's head fills the viewport.
   - Inspecting `assets/character/casual_walker_godot.glb` reveals a **single skinned mesh (`casual-walker`, 1 primitive, 1 material `casual-walker.001`)** driven by a 55-bone `Skeleton3D` (`head`, `neck`, `eye_L`, `eye_R`, `jaw`, `chest`, `spine1`, `spine`, `hips`, etc.). There is no separate head sub-mesh to toggle independently.
   - `project.godot:80` targets **`gl_compatibility`** (`OpenGL 3.3`). Per Godot's official `GeometryInstance3D` documentation, **`GeometryInstance3D.transparency` is ignored (always treated as `0.0`) in both Compatibility and Mobile renderers** — only Forward+ implements it. Any proximity-fade design relying on `mesh.transparency` will silently fail in Borderline.

5. **Single perspective mode, tight pitch limits, and disjoint vehicle camera (`player.gd`, `drivable_car.gd`).**
   - Pitch is clamped to `[-0.98, 0.52]` rad (`-56°` to `+30°`), which prevents comfortably looking up at 3-story shophouse facades/balconies or down steep staircases, and is unusable in 1P.
   - There is no 1P or 3P-Front mode.
   - `addons/vehicle_system/drivable_car.gd:201-215` constructs its own bare `SpringArm3D` (`spring_length = 6.5`, no shape, no damping) and hard-cuts `cam.current = occupied` (`drivable_car.gd:88`) with zero blend.

---

## 2. Primary-Source Reference Findings

Every design choice below is grounded in first-party engine documentation, source code, or primary GDC/textbook engineering literature.

### 2.1 Godot 4.7 Engine Primitives & Renderer Constraints

- **`SpringArm3D` vs. custom `PhysicsDirectSpaceState3D.cast_motion()`:**
  - `SpringArm3D` sweeps one optional `Shape3D` along local `+Z` each physics tick via `PhysicsDirectSpaceState3D::cast_motion()` and writes the hit length directly onto its children's Z position ([Godot `SpringArm3D` docs](https://docs.godotengine.org/en/4.7/classes/class_springarm3d.html); `scene/3d/physics/spring_arm_3d.cpp`). It cannot perform two-stage lateral-then-longitudinal sweeps, cannot run multi-feeler predictive casts, cannot apply asymmetric pull-in/pull-out damping, and has known `margin` caveats when a `Camera3D` is a direct child ([Godot `PhysicsDirectSpaceState3D` docs](https://docs.godotengine.org/en/4.7/classes/class_physicsdirectspacestate3d.html)).
  - Calling `get_world_3d().direct_space_state.cast_motion(query)` directly (using a cached `PhysicsShapeQueryParameters3D` and `SphereShape3D`) returns `[safe_fraction, unsafe_fraction]` in `[0.0, 1.0]`, ignores already-penetrating start overlaps, and lets us compose lateral sweeps, primary longitudinal sweeps, and auxiliary feelers in one deterministic solver without extra scene-tree `ShapeCast3D` nodes. ([Godot `ShapeCast3D`](https://docs.godotengine.org/en/4.7/classes/class_shapecast3d.html) is useful only when persistent contact-point arrays are needed; `cast_motion()` + `intersect_ray()` is leaner and cleaner for a camera solver.)
- **`Camera3D` transform, frustum, and `cull_mask`:**
  - `Camera3D.h_offset` and `v_offset` translate the final view transform along local X/Y inside `_get_adjusted_camera_transform()` (`scene/3d/camera_3d.cpp`), bypassing parent collision nodes ([Godot `Camera3D` docs](https://docs.godotengine.org/en/4.7/classes/class_camera3d.html)). Over-shoulder offsets must therefore be computed as physical 3D world offsets *inside* the collision solver, leaving `camera.h_offset = 0.0` (reserved only for intentional screen-shake or oblique frustum effects).
  - Objects excluded from `Camera3D.cull_mask` remain invisible to that camera **while still casting shadows** from `DirectionalLight3D` ([Godot 3D lights and shadows docs](https://docs.godotengine.org/en/4.7/tutorials/3d/lights_and_shadows.html)). Similarly, `GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY` hides geometry from primary rendering while keeping shadows ([Godot `GeometryInstance3D` docs](https://docs.godotengine.org/en/4.7/classes/class_geometryinstance3d.html)).
- **GL Compatibility transparency & dither fade:**
  - `GeometryInstance3D.transparency` is **Forward+ only** and silently ignored in GL Compatibility ([Godot `GeometryInstance3D` docs](https://docs.godotengine.org/en/4.7/classes/class_geometryinstance3d.html)).
  - `BaseMaterial3D.distance_fade_mode = BaseMaterial3D.DISTANCE_FADE_PIXEL_DITHER` (with `distance_fade_min_distance` / `distance_fade_max_distance`) compiles standard screen-space discard dithering into the opaque pass, avoids alpha-sorting artifacts, preserves depth writes, and works cleanly in GL Compatibility ([Godot `BaseMaterial3D` docs](https://docs.godotengine.org/en/4.7/classes/class_basematerial3d.html)).
- **Physics interpolation & high-refresh-rate smoothness:**
  - Godot's official physics interpolation guide recommends tracking a physics body's smoothed transform via `Node3D.get_global_transform_interpolated()`, disabling automatic physics interpolation on the camera rig (`PHYSICS_INTERPOLATION_MODE_OFF`) so frame-rate mouse look stays lag-free in `_process()`, and calling `reset_physics_interpolation()` **after** any teleport or hard cut ([Godot Physics Interpolation docs](https://docs.godotengine.org/en/4.7/tutorials/physics/interpolation/advanced_physics_interpolation.html)).

### 2.2 Industry & Cross-Engine Primary Patterns

- **Unity Cinemachine 3 `CinemachineDeoccluder`:**
  - Separates **`DampingWhenOccluded`** (fast pull-in when obstructed) from **`Damping`** (slower, comfortable pull-out once clear), defines **`CameraRadius`** around the near plane, and adds **`MinimumOcclusionTime`** so brief transient hits (thin poles, railing bars, door edges) do not trigger jarring zoom pumps ([Unity Cinemachine 3 `CinemachineDeoccluder`](https://docs.unity3d.com/Packages/com.unity.cinemachine@3.1/manual/CinemachineDeoccluder.html)).
- **Unreal Engine `USpringArmComponent` & Epic Lyra Starter Game (`ULyraCameraMode_ThirdPerson`):**
  - `USpringArmComponent` exposes `TargetArmLength`, `ProbeSize`, `SocketOffset`, `TargetOffset`, and `CameraLag`, but its single centerline sweep shares Godot `SpringArm3D`'s weakness in tight interiors ([Unreal `USpringArmComponent`](https://dev.epicgames.com/documentation/en-us/unreal-engine/API/Runtime/Engine/GameFramework/USpringArmComponent)).
  - Epic's production Lyra sample replaces simple spring-arm collision with `ULyraCameraMode_ThirdPerson::PreventCameraPenetration()` using an array of **`FLyraPenetrationAvoidanceFeeler`** probes (`AdjustmentRot`, `WorldWeight`, `PawnWeight`, `Extent`, `TraceInterval`). The main centerline feeler has `WorldWeight = 1.0` (hard prevention), while angled side/top feelers have lower `WorldWeight` (e.g., `0.35–0.75`) so approaching walls softly pre-compress the arm before impact. It blends distance with asymmetric **`PenetrationBlendInTime`** (fast, ~`0.10 s` with immediate hard clamp on main ray) vs. **`PenetrationBlendOutTime`** (slower, ~`0.15–0.35 s`) ([Unreal Lyra Sample Architecture](https://dev.epicgames.com/documentation/en-us/unreal-engine/lyra-sample-game-in-unreal-engine)).
- **John Nesky (GDC 2014, *"50 Camera Mistakes"*) & Mark Haigh-Hutchinson (*Real-Time Cameras*):**
  - **Whisker / predictive probes:** Anticipate approaching walls and low ceilings before the main probe hits, preventing sudden angular "wall-slam" pops ([John Nesky, GDC 2014](https://www.gdcvault.com/play/1020573/50-Camera-Mistakes); [Mark Haigh-Hutchinson, *Real-Time Cameras*](https://www.routledge.com/Real-Time-Cameras-A-Guide-for-Game-Developers/Haigh-Hutchinson/p/book/9780123116345)).
  - **Ceiling & pitch compensation:** Under low ceilings or stair soffits, decouple vertical rise from pure spherical orbiting — compress arm elevation or lower the pivot slightly instead of crushing the camera straight into the back of the avatar's neck.
  - **Never let the near plane bisect the avatar:** Fade early and cleanly collapse to 1P eye position once compressed below a minimum distance threshold.

---

## 3. Perspective Modes & Look / Movement Semantics

The rig supports three user-selectable modes cycled via `F5` (`cycle_camera_mode`, conflict-free with Borderline's existing bindings — see §5.1), plus optional smooth scroll-wheel zoom between `1P ↔ 3P-Back`.

| Property | `FIRST_PERSON` (1P) | `THIRD_PERSON_BACK` (3P-Back, default) | `THIRD_PERSON_FRONT` (3P-Front / F5) |
| --- | --- | --- | --- |
| **Anchor / Pivot** | Eye height `y = 1.62 m` (centered on capsule XZ) | Chest/neck `y = 1.52 m` (lowers to `1.38 m` under low soffits) | Chest/neck `y = 1.52 m` |
| **Ideal Arm Distance** | `0.00 m` | `3.40 m` outdoor / `2.35 m` enclosed / `1.75 m` ADS | `3.00 m` outdoor / `2.10 m` enclosed |
| **Shoulder Offset** | `0.00 m` (`Q` ignored / reserved for lean) | `±0.40 m` (`Q` swaps; `±0.46 m` ADS; auto-yields near walls) | `0.00 m` (centered framing of character) |
| **Pitch Clamp (rad / deg)** | `[-1.48, +1.48]` (`±85°`) | `[-1.15, +0.75]` (`-66°` to `+43°`) | `[-0.85, +0.95]` (`-49°` to `+54°`) |
| **Camera Look Direction** | Forward along `-camera_yaw.basis.z` | Forward along `-camera_yaw.basis.z` (from behind player) | Backward along `+camera_yaw.basis.z` (from in front of player, facing avatar) |
| **Mouse Look Semantics** | Mouse right = turn right (`-yaw`); mouse up = look up (`+pitch`) | Same: mouse right = orbit clockwise (`-yaw`); mouse up = look up (`+pitch`) | Mouse right = orbit clockwise (`-yaw`, consistent with 3P-Back); mouse up tilts arm downward so view looks upward past character |
| **WASD Movement Semantics** | Camera-relative (`camera_yaw.global_basis * move`) | Camera-relative (`camera_yaw.global_basis * move`) | **Heading-consistent (Minecraft F5):** `camera_yaw` stays the travel heading so `W` walks forward (toward camera) and cycling modes never flips controls mid-stride |
| **Avatar Facing** | Always strafe-aligned to `-camera_yaw.basis.z` | Locomotion-aligned; strafe-aligned when `equipment.should_strafe_facing()` | Same as 3P-Back (facing movement direction, or facing `-camera_yaw.basis.z` so you see the character's face when walking forward) |
| **Avatar Visibility** | Hidden via `cull_mask` (Layer 2 off); shadows preserved | Visible (`d >= 1.05 m`), dithered (`0.42–1.05 m`), auto-1P (`< 0.42 m`) | Visible (`d >= 1.05 m`), dithered (`0.42–1.05 m`), auto-1P (`< 0.42 m`) |
| **Equipment ADS / Scope** | ADS tightens FOV (`50°`/`48°`) at eye; Scope (`22°`) hides prop + shows reticle | ADS pulls arm to `1.75 m` over-shoulder; Scope snaps cleanly to 1P eye + hides avatar & prop | **Temporary override:** Aiming/scoping shifts cleanly to 3P-Back (ADS) or 1P (Scope) and restores 3P-Front on release |

### Smooth Mode Transitions

- **1P ↔ 3P-Back:** Exponential critically damped blend (`half_life ≈ 0.08 s`, ~`0.24 s` to settle) interpolating `arm_length`, `shoulder_offset`, `pivot_y`, and `fov`. Avatar fades in/out smoothly across `[0.42 m, 1.05 m]` via pixel dither so there is no pop.
- **3P-Back ↔ 3P-Front:**
  - *Outdoors / open space* (`lateral clearance >= 1.2 m`): Orbit the arm azimuth smoothly from `0 → π` around the character over `0.26 s` (while collision sweeps stay active at every intermediate angle) so the camera sweeps cinematically around the player instead of slicing through their torso.
  - *Tight indoors* (`lateral clearance < 1.2 m`, e.g., `shophouse_single` stairwell): Collapse radially through `0.0 m` (briefly masking avatar via `cull_mask` below `0.42 m`) and extend out the opposite side over `0.22 s`, preventing the orbiting sweep from scraping walls.
- **Pitch re-clamping:** When leaving 1P (`±85°`) into 3P (`[-66°, +43°]`), smoothly damp excess pitch back into the 3P envelope over `0.15 s` instead of snapping.

---

## 4. Smart Indoor & Tight-Space Collision Algorithm

Replace `SpringArm3D` with a deterministic 6-stage solver (`CameraCollisionSolver`) executing on `PhysicsDirectSpaceState3D` (layer mask `1` = `World`, excluding player RID and occupied vehicle RID).

```
Anchor (Capsule-Safe)
  │
  ├── [Stage 1] Overhead Clearance Probe (+UP 1.4m) ──► Indoor / Low-Ceiling Compression
  │                                                      (lowers pivot, reduces target arm & upward rise)
  ├── [Stage 2] Dual-Side Lateral Sweeps (±Right) ────► Wall-Aware Shoulder Offset
  │                                                      (clips side offset to clearance; biases away from adjacent wall)
  ├── [Stage 3] Primary Sphere Sweep (r=0.20m) ───────► Hard Safe Distance (never penetrates!)
  │             + 5 Predictive Whiskers (rays) ───────► Soft Pre-Compression Distance
  │
  ├── [Stage 4] Asymmetric Damping + Hysteresis ──────► Fast Pull-In / Slow Pull-Out / Thin-Obstacle Hold
  │
  ├── [Stage 5] Near-Collapse & Avatar Visibility ────► Dither Fade (1.05m→0.42m) + Auto-1P (<0.42m)
  │
  └── [Stage 6] Interpolated Render Placement ────────► get_global_transform_interpolated() + Smooth Look
```

### Stage 1: Capsule-Safe Anchor & Ceiling/Stairwell Compensation

- Base anchor sits at `player_origin + Vector3(0, pivot_y, 0)` (well inside the `0.32 m` capsule radius, guaranteed unobstructed on XZ).
- Cast a short upward sphere/ray probe (`r = 0.16 m`) from `y = 1.30 m` to `y = 2.85 m` (`+1.55 m`).
- Compute `overhead_clearance` (distance from `1.52 m` pivot to ceiling/lintel/stair soffit):
  - **Open sky (`>= 2.0 m`):** `enclosure_factor → 0.0`, full outdoor arm length (`3.40 m`), normal pivot `y = 1.52 m`.
  - **Standard room (`1.2–2.0 m`, e.g., `shophouse` `3.22 m` ceiling → `1.70 m` above pivot):** `enclosure_factor ≈ 0.45`, smoothly lowers ideal arm length toward `2.45 m` so the camera comfortably fits inside `4.06 m`-wide rooms before hitting back walls.
  - **Low lintel / stair soffit (`< 1.1 m`, e.g., `2.45 m` door or `2.06 m` apartment stair headroom → `0.54–0.93 m` above pivot):** `enclosure_factor → 1.0`, lowers `pivot_y` smoothly by up to `-0.16 m` (to `1.36 m`), compresses upward pitch arm rise (`effective_arm_pitch = max(pitch, -0.32)` for the arm vector while keeping camera look direction exact via slight pitch-up framing offset), and targets `1.95 m` arm length.
- Result: Walking through `shophouse_single`'s `1.40 m × 2.45 m` doorway or climbing its `1.25 m`-wide, `2.08 m`-headroom stairwell no longer rams the camera into the lintel or upper floor slab.

### Stage 2: Two-Stage Lateral Shoulder Sweep & Wall-Bias Shift

- Before sweeping backward, sweep a `SphereShape3D(radius = 0.16 m, margin = 0.02 m)` sideways from `anchor` to `anchor + right * (target_shoulder_offset * shoulder_sign)`.
- Simultaneously run a lightweight raycast to the opposite side `anchor - right * 0.75 m` and active side `anchor + right * 0.75 m`.
- **Hard lateral clamp:** The shoulder anchor starts at `anchor + right * (safe_lat_fraction * target_shoulder_offset * shoulder_sign)`. `Camera3D.h_offset` stays **`0.0`**, permanently eliminating the sideways wall-clip bug.
- **Smart wall-away lateral shift (corridor / stairwell polish):**
  - If the active shoulder side has `< 0.50 m` clearance while the opposite side has `> 0.85 m` clearance (e.g., walking along the left wall of a `1.25 m` stairwell with the camera on left shoulder), smoothly shift the *effective* shoulder offset away from the wall (toward `0.0` or up to `-0.22 m` opposite) without mutating the user's preferred `_shoulder` toggle.
  - As soon as the wall clears, the camera glides back to the user's chosen shoulder. Manual `Q` swap always remains respected in open space.

### Stage 3: Primary Sphere Sweep + Lyra-Style Predictive Whiskers

- **Primary probe:** `cast_motion()` with `SphereShape3D(radius = 0.20 m, margin = 0.02 m)` from `shoulder_anchor` along `arm_dir * ideal_length`.
  - `safe_dist = safe_fraction * ideal_length`.
  - Why `0.20 m`? At `near = 0.08 m`, `fov = 66°`, 16:9, `r_corner = 0.133 m` (and `0.175 m` even at `fov = 75°`, 21:9). `0.20 m + 0.02 m margin = 0.22 m` guarantees zero near-plane clipping while fitting easily through `1.25 m` stairs (`5.6×` radius) and `1.40 m` doorways.
- **5 Predictive Whiskers** (adapted from Epic's `FLyraPenetrationAvoidanceFeeler` — lightweight `intersect_ray()` casts from `shoulder_anchor` toward fanned offsets):
  1. Left-yaw (`-14°` yaw, `weight = 0.55`)
  2. Right-yaw (`+14°` yaw, `weight = 0.55`)
  3. Wide-left (`-28°` yaw, `weight = 0.25`)
  4. Wide-right (`+28°` yaw, `weight = 0.25`)
  5. Upper-ceiling (`+14°` pitch, `weight = 0.65`)
- For each whisker `i` hitting at fraction `f_i < 1.0`:
  `whisker_target = min(whisker_target, lerpf(ideal_length, f_i * ideal_length, weight_i))`.
- Final desired distance `target_dist = min(safe_dist, whisker_target)`.
- **Performance:** 2 `cast_motion` calls (lateral + primary) + 1 overhead probe + 5 raycasts = **8 fast static queries per tick** (`< 0.08 ms` on GodotPhysics3D, zero per-frame heap allocations by reusing preallocated `PhysicsShapeQueryParameters3D` and `PhysicsRayQueryParameters3D`).

### Stage 4: Asymmetric Damping & Thin-Obstacle Hysteresis

- **Hard safety invariant:** `current_dist = minf(current_dist, safe_dist)` — the rendered camera **never** lags behind a wall even for 1 frame!
- **Soft pull-in (whisker pre-compression or non-penetrating tightening):** Fast exponential decay `lambda_in = 18.0 s⁻¹` (`t_90 ≈ 0.13 s`).
- **Pull-out (recovery after obstruction clears):**
  - **Hold timer (`occlusion_hold = 0.10 s`):** When `target_dist > current_dist + 0.05 m`, wait `0.10 s` before expanding (unless distance grew because of an explicit mode change). This filters out transient spikes when passing `0.26 m` veranda columns, railing balusters, or doorway edges (equivalent to Cinemachine's `MinimumOcclusionTime` + recovery hold).
  - **Smooth expansion:** Critically damped / exponential pull-out `lambda_out = 5.5 s⁻¹` (`t_90 ≈ 0.42 s`), giving calm, non-pumping expansion back to `ideal_length` after exiting a building or corridor.
- **Frame-rate-independent damping formula:** Always use `lerpf(current, target, 1.0 - exp(-lambda * delta))` instead of `minf(delta * k, 1.0)` (currently used in `player/player.gd:148,150`), ensuring identical feel at 30, 60, 120, and 240 FPS.

### Stage 5: Near-Collapse Proximity Fade & Automatic 1P Fallback (GL Compatibility–Safe)

Because `casual_walker_godot.glb` is a single skinned mesh with one material (`casual-walker.001`) and Borderline uses **`gl_compatibility`** (where `GeometryInstance3D.transparency` is ignored):

1. **Assign `Avatar` meshes to Visual Render Layer 2** (`layers = 1 << 1`, bitmask `2`), while world geometry stays on Layer 1 (`layers = 1`). `DirectionalLight3D` illuminates/casts shadows for all layers by default.
2. **Configure `BaseMaterial3D` dither fade once at rig setup** on `Avatar`'s mesh surface material (duplicated per player instance so NPCs sharing the `.glb` are unaffected):
   - `mat.distance_fade_mode = BaseMaterial3D.DISTANCE_FADE_PIXEL_DITHER`
   - `mat.distance_fade_min_distance = 0.42` (fully discarded at `0.42 m`)
   - `mat.distance_fade_max_distance = 1.05` (fully opaque at `1.05 m`)
   - Stays in the opaque pass in GL Compatibility — zero alpha sorting bugs, zero per-frame material shader updates!
3. **Auto-1P collapse hysteresis:**
   - If `current_dist < 0.42 m` (or mode is `FIRST_PERSON`, or `equipment.is_scoped`), set `_is_auto_first_person = true`:
     - Clear bit 1 from `camera.cull_mask` (`camera.cull_mask &= ~(1 << 1)`) — hides the entire avatar mesh immediately with **ground shadow fully preserved**!
     - Snap camera cleanly to eye height `y = 1.62 m` (forward `0.0 m`) so the player never stares at the back of their own neck.
   - Exit auto-1P only when `target_dist > 0.58 m` (`0.16 m` hysteresis band prevents flickering when standing right against a wall).
4. **Future optional 1P body/legs visibility:** If Borderline later wants visible legs/torso in 1P, split `head` into a second surface/mesh in Blender (Layer 3) so `cull_mask` hides only the head while keeping shadows intact; avoid `Skeleton3D` head-bone scaling to zero without a shadow-only duplicate because scaling the head bone produces a headless shadow.

### Stage 6: Physics Interpolation & Look Responsiveness

- Set `SmartCameraRig.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF` (and keep `Player` on default/ON interpolation).
- Process mouse look deltas at render rate (or consume `ControlIntent.look_delta` cleanly) and anchor the camera rig's world origin to `target_node.get_global_transform_interpolated().origin` in `_process(delta)`, while using the latest physics-tick solved `safe_dist` / `shoulder_offset` (or running the lightweight read-only collision query directly against the static world space).
- Expose `SmartCameraRig.snap_to_target()` which calls `camera.reset_physics_interpolation()` and resets damped states immediately on teleports (`developer/tools.gd`) and vehicle transitions.

---

## 5. Borderline Codebase Integration Plan

Following Borderline's standalone module architecture (`docs/module-development.md`), build the camera as a reusable addon under **`addons/smart_camera/`** with zero dependency on Borderline gameplay scripts, plus thin wiring in `control/`, `player/`, `developer/`, and `addons/vehicle_system/`.

### 5.1 Proposed Module Structure (`addons/smart_camera/`)

| File | Class / Type | Responsibility |
| --- | --- | --- |
| `addons/smart_camera/camera_mode_profile.gd` | `SmartCameraProfile` (`Resource`) | Declarative tuning per mode/state: `distance`, `indoor_distance`, `shoulder_offset`, `pivot_height`, `pitch_min`, `pitch_max`, `fov`, `probe_radius`, `lateral_radius`, `damping_in`, `damping_out`, `occlusion_hold`. |
| `addons/smart_camera/camera_collision_solver.gd` | `CameraCollisionSolver` (`RefCounted`) | Pure physics solver over `PhysicsDirectSpaceState3D`: overhead probe, dual lateral shoulder sweeps + wall bias, primary `cast_motion`, 5 predictive whiskers, asymmetric damping + hysteresis. Testable in complete isolation. |
| `addons/smart_camera/smart_camera_rig.gd` | `SmartCameraRig` (`Node3D`) | Owns `Camera3D`, perspective state machine (`FIRST_PERSON`, `THIRD_PERSON_BACK`, `THIRD_PERSON_FRONT`), smooth mode transitions, FOV & sensitivity modulation, avatar `cull_mask`/dither helper, developer-flight collision bypass, and vehicle target handoff. |

### 5.2 Input Map & `ControlIntent` Integration

Checked against all existing keys in `project.godot`, `control/human_input_source.gd`, `developer/tools.gd`, and `addons/vehicle_system/drivable_car.gd`:
- Occupied keys: `WASD`/Arrows, `Shift`, `Ctrl`, `Space`, `E`, `Q`, `M`, `V` (scope toggle), `F` (vehicle exit), `5/6/7/8` (equipment), `F6/F7/F8/F10` (dev tools).
- **Recommended new bindings (zero collisions):**
  - `cycle_camera_mode`: **`F5`** (cycles `3P-Back → 3P-Front → 1P → 3P-Back`, matching standard sandbox muscle memory and sitting cleanly beside `F6–F10`).
  - Optional smooth zoom: Mouse Wheel Up/Down in gameplay (when `world_map` is closed) adjusts `3P-Back` distance `[1.5 m, 4.5 m]` and crosses into `1P` below `0.8 m`.
- **`control/control_intent.gd`:** Add `var cycle_camera_mode: bool = false` (reset in `reset()`, copied in `duplicate_intent()`).
- **`control/human_input_source.gd`:** Queue `_cycle_camera_queued` on `cycle_camera_mode` (`KEY_F5`) just like `_swap_shoulder_queued`, emitting single-tick edge intents and clearing when `locked == true`.

### 5.3 Equipment ADS, Scope & Presentation (`control/equipment_*.gd`)

- **`EquipmentProfile` / `EquipmentComponent`:** Already exposes `get_target_fov()`, `get_sensitivity_scale()`, `should_strafe_facing()`, `is_aiming`, and `is_scoped` (`control/equipment_component.gd:43-61`). Add optional camera-modifier fields (or map in `player.gd`):
  - `is_aiming` (AR `50°` / Sniper `48°`): applies ADS `SmartCameraProfile` delta (`distance = 1.75 m`, `shoulder_offset = 0.46 m`, faster `damping_in`). If user was in `3P-Front`, temporarily switches to `3P-Back` (or `1P` if user was in `1P`).
  - `is_scoped` (Sniper `22°`): temporarily forces `1P` eye alignment, hides avatar via `cull_mask`, and lets `EquipmentPresenter` show `ScopeReticleLayer` and hide the rifle prop (`control/equipment_presenter.gd:31-35`).
- **`EquipmentPresenter` in 1P mode (unscoped):** Currently `_mount` is a child of `Avatar` at local offsets like `Vector3(0.08, 1.32, 0.28)` (`equipment_presenter.gd:40`).
  - Ensure `EquipmentPresenter` props remain on **Render Layer 1** (NOT Layer 2 `Avatar`), so hiding `Avatar` in 1P still renders held items/rifles!
  - In `FIRST_PERSON` mode (when not scoped), pass a `first_person: bool` flag (or eye-relative offset) to `EquipmentPresenter` so held props sit cleanly at lower-right viewmodel coordinates (`z` forward of `near = 0.08 m`, e.g., `0.38–0.50 m` ahead of eye) and never clip the near plane.

### 5.4 Backward Compatibility with `player.gd`, `developer/tools.gd`, and Existing Tests

Existing scripts and headless smoke suites reach into `Player` directly:

| Caller | Current Coupling | Migration / Compatibility Contract |
| --- | --- | --- |
| `tests/world_smoke.gd:82` | `player._shoulder == -1.0` | Keep `_shoulder` property on `Player` synced bidirectionally with `camera_rig.shoulder_sign`. |
| `tests/controller_equipment_smoke.gd:89,102,115` | `player.camera.fov` | Keep `@onready var camera: Camera3D` pointing to `camera_rig.camera`. |
| `tests/interior_smoke.gd:240`, `tests/region_smoke.gd:97`, `tests/road_verge_smoke.gd:106` | `player.get_node("CameraYaw").rotation.y = ...` | Keep a `CameraYaw` `Node3D` on `Player` (or make `SmartCameraRig` read/sync `CameraYaw.rotation.y` as the authoritative yaw source!) so all existing traversal tests work untouched. |
| `developer/tools.gd:110, 164-165` | `_player.camera_yaw.rotation.y`, `_player.arm.rotation.x` | Add `get_look_angles() -> Vector2` and `set_look_angles(look: Vector2)` on `Player` (and keep `camera_yaw` synced + call `camera_rig.snap_to_target()` inside `_apply_pose()` after `reset_physics_interpolation()`). |
| `player.set_developer_flight(enabled)` | Disables body collision (`collision_layer = 0`) | Pass `camera_rig.collision_enabled = not developer_flying` so free-fly camera can pass smoothly through roofs/walls during QA inspection without fighting indoor wall probes. |
| `world/weather/weather.gd:61` | `get_viewport().get_camera_3d()` | Zero changes needed — always reads whichever `Camera3D` is current. |

### 5.5 Vehicle Camera Handoff (`addons/vehicle_system/drivable_car.gd`)

Currently `DrivableCar` owns an internal `SpringArm3D` (`spring_length = 6.5`) and hard-switches `cam.current = occupied` (`drivable_car.gd:88, 206`), which `tests/vehicle_smoke.gd:110-117` asserts against (`adapter_car.cam` alignment & position).

**Recommended dual-compatible handoff pattern:**
1. **Keep `DrivableCar.cam` intact as standalone fallback** so `addons/vehicle_system/` remains self-contained and `tests/vehicle_smoke.gd` continues passing with zero breakage.
2. **Add an optional `SmartCameraRig.attach_to_vehicle(car: DrivableCar, blend_time := 0.35)` handoff API** for live gameplay:
   - When the player boards a car, `SmartCameraRig` remains the single active `Camera3D`, excludes `[player.get_rid(), car.get_rid()]`, smoothly blends its anchor/profile from on-foot to a vehicle profile (`3P-Back` chase `length = 6.2 m`, auto-recenter behind velocity above `3.0 m/s`; `3P-Front` hood/front lookback; `1P` cabin driver eye socket from `car.spec`), and disables `car.cam.current` while attached.
   - When exiting (`exit_requested`), `SmartCameraRig` smoothly blends back to the player's on-foot anchor over `0.30 s` without a jarring cut, clearing stale look/aim state alongside `ControlSession`.

---

## 6. Standalone Test Fixtures & Acceptance Criteria

Following `docs/module-development.md`, validate `addons/smart_camera/` in an isolated headless Godot test (`tests/smart_camera_smoke.gd`) **and** across Borderline's existing 10 smoke suites before merging:

1. **Zero Near-Plane Clipping Fixture:** Walk and orbit `360°` inside a `1.25 m`-wide stairwell corridor (`2.08 m` soffit) and `1.40 m × 2.45 m` doorway in all three modes (`1P`, `3P-Back`, `3P-Front`, left & right shoulder). Assert every frame that all 4 near-plane corners of `Camera3D` remain outside world collision Layer 1 (`intersect_ray` from safe anchor to each near-plane corner returns empty).
2. **Lateral Wall-Shift & Shoulder Swap Fixture:** Hug a wall `0.35 m` to the right with right shoulder active; assert `camera.h_offset == 0.0`, lateral offset yields clear of the wall, and stepping away restores the right shoulder automatically.
3. **Anti-Jitter Column Walk-By Fixture:** Walk past a `0.26 m` veranda column at `2.35 m/s` and `4.2 m/s`. Assert arm length exhibits zero single-frame pull-out snaps (`Δd_out <= max_recovery_step`) and recovers smoothly over `~0.3–0.5 s`.
4. **Avatar Proximity Fade & Auto-1P Collapse Fixture:** Back player into a tight corner (`d < 0.42 m`); assert `camera.cull_mask` masks out Layer 2 (avatar hidden, `cast_shadow` preserved) and exits cleanly once `d > 0.58 m`.
5. **Mode Cycling, Equipment ADS/Scope & Flight Fixture:** Verify `F5` cycles `3P-Back → 3P-Front → 1P → 3P-Back`; aiming in `3P-Front` overrides to `3P-Back`/`1P` and restores on release; `sniper_rifle` scope reaches `fov ≈ 22°` and hides avatar + prop; `developer_flying` disables camera wall collision and restores on landing; all 10 existing Borderline smoke tests remain at `0 failures`.
6. **Performance Budget:** Measure `CameraCollisionSolver.solve()` median/p95 tick time `< 0.15 ms` on Godot 4.7.2 Compatibility headless/desktop.

---

## 7. Primary Sources Cited

1. Godot Engine 4.7 Documentation — [`SpringArm3D`](https://docs.godotengine.org/en/4.7/classes/class_springarm3d.html), [`ShapeCast3D`](https://docs.godotengine.org/en/4.7/classes/class_shapecast3d.html), [`PhysicsDirectSpaceState3D`](https://docs.godotengine.org/en/4.7/classes/class_physicsdirectspacestate3d.html), [`Camera3D`](https://docs.godotengine.org/en/4.7/classes/class_camera3d.html), [`GeometryInstance3D`](https://docs.godotengine.org/en/4.7/classes/class_geometryinstance3d.html), [`BaseMaterial3D`](https://docs.godotengine.org/en/4.7/classes/class_basematerial3d.html), [3D Lights and Shadows](https://docs.godotengine.org/en/4.7/tutorials/3d/lights_and_shadows.html), [Advanced Physics Interpolation](https://docs.godotengine.org/en/4.7/tutorials/physics/interpolation/advanced_physics_interpolation.html).
2. Godot Engine C++ Source — `scene/3d/camera_3d.cpp` (`_get_adjusted_camera_transform`, `get_camera_transform`, `_get_camera_projection`) and `scene/3d/physics/spring_arm_3d.cpp` (`process_spring` / `cast_motion`).
3. Unity Technologies — [Cinemachine 3 `CinemachineDeoccluder` Manual](https://docs.unity3d.com/Packages/com.unity.cinemachine@3.1/manual/CinemachineDeoccluder.html).
4. Epic Games — [Unreal Engine `USpringArmComponent` API](https://dev.epicgames.com/documentation/en-us/unreal-engine/API/Runtime/Engine/GameFramework/USpringArmComponent) and [Lyra Starter Game](https://dev.epicgames.com/documentation/en-us/unreal-engine/lyra-sample-game-in-unreal-engine) (`ULyraCameraMode_ThirdPerson`, `FLyraPenetrationAvoidanceFeeler`).
5. John Nesky (thatgamecompany) — [*50 Camera Mistakes*, GDC 2014](https://www.gdcvault.com/play/1020573/50-Camera-Mistakes).
6. Mark Haigh-Hutchinson — [*Real-Time Cameras: A Guide for Game Designers and Developers*](https://www.routledge.com/Real-Time-Cameras-A-Guide-for-Game-Developers/Haigh-Hutchinson/p/book/9780123116345) (Morgan Kaufmann / Routledge).
7. Borderline Codebase — `player/player.gd`, `player/player.tscn`, `project.godot`, `control/control_intent.gd`, `control/human_input_source.gd`, `control/equipment_component.gd`, `control/equipment_profile.gd`, `control/equipment_presenter.gd`, `developer/tools.gd`, `addons/vehicle_system/drivable_car.gd`, `assets/character/casual_walker_godot.glb`, `assets/buildings/*/*_plan.json`, and `docs/module-development.md`.
