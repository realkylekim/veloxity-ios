# Yuna in Companion

## Asset boundary

Yuna is the CC5 character in `Features/Companion/SourceAssets/Yuna`. The two FBX exports are complementary. The version with hair supplies the render geometry and the second export provides a reference for the common skeleton and body. The inventory includes two JSON sidecars, two private keys, a CC project and supporting image maps. Keep the licensed sources, keys and generated payload local. Never embed the source directory or either key in the app. No character download is needed after installation.

Neither export provides a garment. The runtime uses a separate opaque burgundy knit dress, fitted in the bind pose. The converter excludes covered skin triangles from the draw list. It leaves the original source files intact. A new outfit requires its own fit, weights, collision checks and visibility selection. Turning off the knit draw alone is unsupported.

From the iOS project directory, use Python with NumPy, SciPy and Pillow on the asset workstation.

```sh
cd Features/Companion
python3 Avatar/package_yuna.py
python3 Avatar/yuna_maps.py
python3 Avatar/test_yuna.py
```

The FBX reader resolves object connections, triangulates the original polygons and splits corners at UV and normal discontinuities. It converts the bind data and shape positions into a common coordinate system. Lengths for runtime simulation are metres. The manifest contains the hierarchy, bind matrices, world-space pivots, shape dictionary, indexed draw ranges and simulation guides. The vertex ABI uses 84 bytes per corner, with six joint slots, four guide bindings and a range into the sparse shape buffer. Position changes occupy eight bytes per record, including the channel index. The frequently used records precede the rest of the range. Activating a less common channel switches to the full range.

The generated runtime has 101 named joints, 489 distinct morph names, 26 draws including the knit and 60 deduplicated texture files. The main head colour map remains 4096 pixels wide. The converter preserves full mip chains and uses sRGB for colour and linear sampling for data. Constant compressed swatches must occupy at least a 4 by 4 block. MetalKit loaded four 1 by 1 swatches as 1D textures during initial validation, which was incompatible with the fragment signature. They have been repacked as constant 2D blocks.

## Pose, dialogue and timing

The root, pelvis, spine, clavicles, neck and head use the CC_Base hierarchy. The solver composes additive transforms about their rest pivots. Left and right arms, fingers, eyes and legs have independent controls. Foot contact is solved relative to the resting stance. Motion combines respiratory drive, balance, attention, blink timing and speech accents. The FBX calibration take is not an idle clip. The runtime implements standing interaction rather than general locomotion or an arbitrary clip retargeter.

A structured reply contains speech, emotion and intensity. The dialogue layer bounds intensity, filters model metadata and keeps spoken text separate from control fields. Persona affects expression and prosody. Continuous facial weights drive the separate left and right brow, eyelid, cheek and mouth channels. Kokoro phone durations are normalized to the decoded audio duration. Stress, length and tone tokens share adjacent vowel time. The viseme sampler evaluates overlapping segments at the player's current time, so dropped video frames do not stretch speech. This timing requires actual phone metadata. A provider that returns only audio cannot supply equivalent phoneme alignment through this path.

## Simulation and deformation

1. Evaluate the base pose, attention, facial weights and leg constraints.
2. Transform the collision proxies and sample the driving bones at fixed-step times.
3. Advance local inertial offsets with bounded integration, damping, tether, bending and contact constraints. Interpolate offsets between completed simulation steps.
4. Accumulate active shape deltas, skin with the joint palette and apply guide offsets in the Metal deformation kernel.
5. Reuse that surface for shadowing, optional ray queries and material shading.

Eight paired soft-tissue guides cover the chest, abdomen, shoulder girdle and pelvis. Their spatial weights are evaluated in bind space, with a reduced excursion under the fitted garment. Hair uses 215 separate guides derived from the authored cards. Each chain has six stations. The root is attached to the moving skeleton. Mobility increases with distance along a strand and varies with the underlying hair data. The dress follows nearby skin weights diffused across sewn seams. The skirt has its own chains attached at the waist. The fitted upper fabric shares respiratory motion and soft-tissue offsets.

Capsule distances are calibrated against the resting shape to limit artificial repulsion. Local neighbour constraints approximate contact between guides. This is a reduced model. It cannot guarantee zero intersection between individual triangles or simulate a full volumetric continuum. Two Metal state buffers hold the previous and current solutions. Frame discontinuities, invalid time deltas and long pauses reset history. Simulation cadence and solver iteration count are distinct from display refresh.

## Rendering

The portrait uses a Metal compute and raster pipeline. A sparse morph and skin pass supplies a single posed surface. The shader evaluates roughness-dependent direct reflection, wrapped diffuse skin transmission, normal detail, occlusion and environment bounce in linear light. Hair flow textures orient the anisotropic highlight. The card core writes depth and a later premultiplied pass blends fine edges. The iris uses a finite refractive offset, with separate tearline, eye occlusion and corneal response. Knit detail fades at the sampling limit.

The background is a procedural light field. Window penumbrae, warm spill and out-of-focus highlights share the character's lighting direction. The final pass grades the HDR image and preserves foreground focus. No room geometry, decorative particles or background photographs are required. The optional acceleration structure uses eligible opaque draws only. Raster shadows remain the fallback.

## Quality and diagnostics

Automatic, Low, Medium, High, Ultra, Cinematic and Custom feed the live renderer. Display scale and frame cap are independent of physics cadence. Per-domain controls affect guide integration, contact work, solver passes, animation detail, texture sampling, shadow filtering, diffusion, hair highlights, focus and antialiasing. Adaptive decisions account for render time, memory, thermal state, voice and inference activity. The audio player remains the timing authority at lower quality levels.

The overlay samples completed frames and process memory. GPU busy time is the ratio of the command buffer timestamp interval to the wall frame interval. It is not device-wide utilization. In a DEBUG build, use `-yuna-gpu-times` for split-command timing and `-companion-metal-trace` with capture enabled for an isolated trace. Separate capture and performance runs. A split command stream changes synchronization cost. Treat simulator timings as development measurements only.

