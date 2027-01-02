# Scene on macOS

This is experimental and changes often. See the [project status](../../README.md#status).

This example animates a brass orrery using Scene's physically based materials,
shadows and 3D primitives. The [Metal backend](../../packages/scene_metal/README.md)
renders directly into a macOS window. The windowed app embeds the prebuilt
[Flutter Zero](https://github.com/knopp/flutter_zero) runtime for Dart and
AppKit integration. Scene owns the rendering pipeline.

## Run

Use Apple Silicon macOS 14 or newer with Xcode selected, CMake and a
standalone Dart SDK. No Flutter SDK, Flutter CLI, custom VM build or
`impellerc` is needed to run the example. The tested setup used an M1 Pro,
macOS 27, Xcode 27 and Dart 3.14.5. The generated Apple bindings reference
recent SDK types and may require a newer Xcode on older Macs.

The [Metal bindings](../../packages/scene_metal/lib/src/metal) ship with
`scene_metal`. Its Dart build hook compiles the native code with Xcode.

From the repository root, run

```sh
dart run tool/bootstrap.dart
cd examples/macos_standalone
dart pub get
dart run bin/main.dart
```

The example resolves outside the Flutter workspace. The first windowed
build downloads about 19 MB of checksum-pinned Flutter Zero artifacts into
`.dart_tool/flutter_zero/`. The installed SDK stays unchanged. Running
`./tool/run_macos.sh` invokes the same Dart command.

The [packager](../../packages/scene_metal/lib/launcher.dart) compiles
the Dart app ahead of time, links a small AppKit launcher with Xcode and
starts `build/Orrery.app`. This is a release runtime without hot reload.
Run `build/Orrery.app/Contents/MacOS/Orrery` to launch the existing build
immediately. Close the window or press Command-Q to quit.

AppKit and the root Dart isolate share the main thread in one process.
Dart draws the final pass directly into a Metal drawable. The app includes
the [packaged shaders](../../packages/scene_metal/assets/macos) and compiles
them through Metal on demand. Headless mode uses the installed Dart VM
and skips the Flutter Zero download.

## Sound

The park and the downtown flight play [generated sound](SOUND.md). Add
`--no-sound` to turn it off or `--volume=0.5` to lower it.

## Riverside park

Run `dart run bin/main.dart --park` for a ground-level view across the Hudson.
Add `--stats` for the live performance overlay. The [park guide](PARK.md)
covers the windblown meadow, falling leaves and headless captures. Add
`--dash` to watch a rigged character walk and run over uneven ground.

## Downtown flight

![The Financial District rendered on Metal](downtown.jpg)

Run from this directory after bootstrap and `dart pub get`. The assets are bundled locally.

```sh
dart run bin/main.dart --downtown --stats
dart run bin/main.dart --downtown --stats --4k
dart run bin/main.dart --downtown --headless --time=21
dart run tool/record_downtown.dart flight.mp4
dart run tool/record_downtown.dart --4k flight-4k.mp4
```

The [40-second flight](bin/downtown.dart) is a single closed camera path with a fixed lens. It skims the Hudson, accelerates across a ferry wake, crosses the railing, skims a waterfront lawn, climbs over the marina and dives through the Financial District before returning to the river. Try `--time=4` for the ferry, `--time=9` for the elm trees, `--time=10.5` for the grass or `--time=22` for the street run. Headless rendering writes `.dart_tool/downtown.png`.

The camera starts 2.5 m above mean water level. A radial mesh extends about a kilometre ahead. Eleven Gerstner waves and four localized wave groups displace it in world space. Individual crests run through a slower moving group and subside at its edge. Wind patches, shelter near the bank, crest compression and a moving ferry wake vary the surface. The hull and wake use the same motion function. The shader estimates the pixel footprint to fade finer ripples while retaining larger variations in the reflected skyline. This is a procedural approximation. There is no fluid solver.

The window renders at 1920 × 1080 by default or 3840 × 2160 with `--4k`. The main and reflected views use the same resolution. The host fits the window to the screen while keeping the drawable resolution fixed. The optional upper-right overlay samples FPS and frame time from Metal drawable presentation timestamps. It updates roughly twice a second. GPU time measures the scene command buffer. The bars show recent FPS and the tile counter tracks resident detail pages.

### Measuring and replaying the flight

Keep the window visible. Add `--preview` for a floating 384-point window that leaves the drawable size unchanged. Each profile warms up for two seconds and measures one full loop with display sync enabled. The JSON file separates the first eight seconds on the river, 24 seconds through the city and the final eight seconds on the return. It includes per-frame timestamps and overlay samples. A zero presentation timestamp is counted as unpresented. Reuse the release binary after the first launch to skip rebuilding.

```sh
dart run bin/main.dart --downtown --stats --preview --profile=build/1080.json
build/Orrery.app/Contents/MacOS/Orrery --downtown --stats --preview --4k --profile=build/4k.json
dart run tool/record_downtown.dart --replay=build/1080.json live-hd.mp4
dart run tool/record_downtown.dart --master --smooth --replay=build/1080.json flight-stats.mp4
dart run tool/record_downtown.dart --4k --replay=build/4k.json live-4k.mp4
```

The recorder requires FFmpeg and a new output path. To isolate the six-second park pass, run `dart run tool/record_downtown.dart --start=7 park-pass.mp4 360`. Record a fresh profile when the route changes. It uses libx264 for a compact 1080p file. Add `--master` for higher quality 1080p with VideoToolbox. A normal recording renders 2,400 frames at a fixed simulation step. With `--replay`, the recorder re-renders the sampled camera positions and holds them according to their presentation timestamps, quantized to 60 Hz. The overlay displays the original window measurements. Tile loading may differ with streaming enabled. The MP4 playback rate alone says nothing about live rendering speed.

For a continuous camera take, `--smooth` with `--replay` renders all 2,400 camera positions on a fixed clock. The panel reads PROFILE and shows the measured performance at each point along the route. Playback omits live presentation stalls. Omit `--smooth` to see the actual cadence with a REPLAY panel instead.

On an Apple M1 Pro on AC power, two full runs of the earlier route before the elm update at 1920 × 1080 with `--preview --stats` averaged 82.0 and 81.8 presented FPS. The second run measured 12.22 ms per frame on average, 20.83 ms at p95 and 9.20 ms of GPU time on average. Other builds were active. The longest presentation interval was 917 ms, so the mean alone overstates smoothness. Both runs loaded all 89 detail pages before measurement and evicted none.

The following measurements are historical results from the [previous 32-second flight](https://github.com/hippolabs-org/zero_scene/commit/936fe06de4c35c7585b26510af04028698eef328) with streaming enabled. Both Apple M1 Pro runs used AC power and `--preview --stats` with other builds running. Frame times use intervals between presentations. GPU time is the mean Metal execution time.

| Render size | Presented frames | Mean FPS | Hudson FPS | City FPS | Mean frame | p95 frame | GPU |
|---|---:|---:|---:|---:|---:|---:|---:|
| 1920 × 1080 | 3,256 | 101.7 | 108.7 | 99.4 | 9.83 ms | 16.67 ms | 6.74 ms |
| 3840 × 2160 | 1,958 | 61.1 | 75.8 | 56.2 | 16.36 ms | 25.00 ms | 15.21 ms |

The converter triangulates 2,056 surveyed buildings and adds nine approximate newer towers. It packs 32-triangle clusters into 89 tiles, each 200 m across. The default flight keeps both resolutions resident. The original CPU selector uses Scene’s `lodScreenSize` and `blendLodLevels` to fade detail in between 5.25% and 9.75% of viewport height. See the [downtown benchmark](DOWNTOWN.md) for the selectable GPU, geometry, material and occlusion paths. Complementary screen-space dithering lets the two meshes share depth without transparency sorting. Landmarks above 180 m retain the survey geometry. Frustum compaction and indexed indirect drawing cover the main and mirrored views.

[DowntownTerrain](bin/downtown_terrain.dart) fills 48 Scene terrain regions with a two-metre elevation grid from the 2017 NYC LiDAR survey, grass controls and river holes. Scene selects and culls patches each frame. Metal morphs their 32 × 32 grids between 2, 4 and 8 m spacing and shades the surface with the street atlas. Street props sample the grade after motion. Building roofs keep their survey elevations. The offline [LiDAR builder](tool/build_lidar.dart) uses Scene’s LAS reader and NYC land cover to estimate crowns and locate grass. The terrain interpolates gaps and blends into a simplified quay. Rebuild the tiles after changing the planting rules, terrain bounds or shoreline.

Use `--stream` to limit detail residency to 48 tiles. Metal requests tiles within 876 m of each tile center. Dart uses this feedback to load the nearest tiles and pins each submission’s slots until GPU completion. Resident tiles use the same screen-size selection. Missing tiles fall back to coarse geometry, so loading or eviction can still change silhouettes abruptly.

[Waterfront foliage](bin/downtown_foliage.dart) uses [scene_vegetation](../../packages/scene_vegetation) for grass, tree crowns, wind settings and detail levels. Half-metre masks keep roots off roads, roofs and water. Each group keeps a randomly chosen root as the camera moves away, and the remaining blades fade individually. The same wind moves the grass, boughs and individual leaves. The converter writes the roots of the baked trees to `trees.bin.gz`. Within about 130 m the main view draws trees with the [park](PARK.md) elm, with curved limbs, procedural bark and up to 32,768 moving leaves per tree. [Leaves thin out one by one](DOWNTOWN.md#tree-and-ground-detail) with distance, and the baked tree takes over further away. Reflections retain the lighter crown. Adjacent grass patches share border samples to taper blades into the path. The main and reflected cameras independently compact patches into indirect draws. Only the main camera tests building occlusion against its depth pyramid. Use `--no-vegetation` to keep just the original static trees and ground on the same flight.

The [material](bin/downtown_material.dart) samples five facade photographs by bay and floor. It varies trim, glazing, blind positions and the apparent depth of each window. Reflected rays march through a one-metre roof field and refine nearby hits against a cached wall plane before sampling the neighboring facade. This approximation can miss narrow features, overhangs and street objects. The river uses a separate planar pass.

The [street builder](tool/city_detail.dart) converts NYC centerlines into a lookup table so the shader can draw lane markings and crossings in metres. The same geometry pages contain cars, streetlights, trees and leaf clusters. Ten vehicles follow four scripted paths with conservative bounds spanning their movement. The detailed models concentrate along the flight. The 2014 building survey, later street data and illustrative props do not recreate a particular date. See the [data sources, licenses and rebuild instructions](assets/SOURCES.md). Include those credits when sharing footage.

## Lower Manhattan

![The waterfront rendered at 1600 × 900](meshlets.png)

Run these commands from `examples/macos_standalone` after bootstrap and `dart pub get`.

```sh
dart run bin/main.dart --waterfront
dart run bin/main.dart --waterfront --hot
dart run bin/main.dart --waterfront --headless --time=18
dart run tool/compare_meshlets.dart
```

The [city builder](bin/meshlet_city.dart) fits oriented boxes to 3,790 Lower Manhattan footprints. Roof heights, orientation and locations come from NYC Open Data. The facades, setbacks, crowns, shoreline and boats are approximations. A photographed sky lights the glass. The [material](bin/waterfront.dart) traces rays through a two-metre roof grid to estimate shadows and nearby reflections. A separate planar pass mirrors geometry at sea level, then the main pass samples it through moving waves. See [asset sources and regeneration](assets/SOURCES.md).

The default path tests each vertical band and roof separately. Use `--objects` for one bounding box per building part or `--direct` for an unculled instanced draw per view. Both cameras share the union of their visible parts. Add `--stress` for extra rooftop equipment. Headless images go to `.dart_tool/meshlets.png`, `meshlets-objects.png` or `meshlets-direct.png`. The `--time` value selects a time in seconds for headless rendering. Restart after changing shader source or geometry to recreate resident resources.

The benchmark runs the same 16-second flight sampled at 120 fixed positions for each mode in three rotated orders. Each trial warms up for 18 frames and uses three offscreen targets at 1600 × 900. Each frame submits both views in one command buffer. The tool checks compacted IDs and compares three reference frames outside the timed section. It rejects a change affecting over 0.1% of pixels or an average sum of absolute channel differences over 0.01 per pixel on the 8-bit scale. Triangle counts are per view. The runner writes `build/meshlets.json` and reports medians across trials. Headless throughput includes pipeline overlap. The GPU timestamp intervals can overlap across submissions and their reciprocal does not predict display FPS.

## GPU-driven field

From this directory, run any of the following with the same standalone SDK.

```sh
dart run bin/main.dart --gpu-driven
dart run bin/main.dart --gpu-driven --stress --fly
dart run bin/main.dart --city
dart run bin/main.dart --gpu-driven --stress --hot
dart run bin/main.dart --gpu-driven --headless
```

The [field](bin/field.dart) uses Scene's GPU backend API directly. It
uploads bounds for 65,536 animated hexagonal columns once. Add `--stress`
to use 4,000,000 candidates. Add `--fly` to follow a 40-second looping
flight that banks into turns and descends toward the columns. The
default camera orbits the center. Per frame, Dart supplies the camera, its six
frustum planes, time, grid size and mesh index count.

1. [Reset](shaders/reset.comp) initializes the indexed draw arguments.
2. [Cull](shaders/cull.comp) tests one bounding sphere per invocation.
   Each survivor atomically increments the instance count and writes
   one 16-byte record at the returned index. Order can vary.
3. [Column](shaders/column.vert) reads that packed stream by instance ID.
   One indexed indirect draw renders the entire visible field.

The count stays on the GPU in the interactive path. Headless mode reads
it after completion and writes `.dart_tool/field.png`. Counts include
partly visible bounds and columns hidden behind other geometry.

### Night city

`--city` flies over four million lots with illuminated windows and stepped
roofs. Each lot uses two stacked prisms (36 submitted triangles). Buildings
and roads share one mesh and one draw. The road shader collapses the upper
tier, so the submitted count includes degenerate and occluded triangles.

The camera increases its far plane from 100 to 360, 660 and 1050 units
over the first 12.5 seconds, then reverses the sequence on the return
half of the 40-second loop. Both paths test all four million bounds
throughout. As more lots enter the frustum, more instances need animation,
compaction and drawing. The Dart path also uploads 16 bytes per survivor.

Run `dart run tool/compare_field.dart --city` for the uncapped comparison.
It runs each of the three release paths below once at 640 × 480 with one
frame in flight. After warmup and a one-second preroll, each camera follows
elapsed time for 16 seconds. The report groups completions by the four
periods of constant draw distance and skips transitions. FPS counts completed
frames per second. Frame time includes CPU work up to the GPU completion
callback. The camera keeps moving, so the instance count varies within each
period. There is no display synchronization or pixel readback.

### City with Scene's InstancedMesh

The [retained city](../stress_scenes/lib/instanced_city.dart) uses one
`InstancedMesh`, a stepped hexagonal tower and a standard PBR material.
The city shares the night flight's camera and draw-distance ramp. It uses
512 × 512 lots because each lot now has a Dart transform, color and bounds.
The four-million-lot shader demo above keeps its compact procedural layout.

```sh
dart run bin/main.dart --city --instanced
dart run bin/main.dart --city --instanced --cpu
dart run bin/main.dart --city --instanced --headless
dart run tool/compare_instanced_city.dart
```

The first command sets `gpuCullInstances: true`. Scene tests each world
AABB in compute, copies visible instance records into the vertex stream
and issues one indexed indirect draw. The CPU control uses
`cullInstances: true` on the same Metal backend. The example checks the
indirect draw count each frame to catch an unexpected fallback. Headless
mode saves `.dart_tool/instancedcity.png`. Both windowed modes accept `--hot`.

The comparison needs Flutter, Dart and Xcode. It builds the macOS
Flutter app in release mode and the Dart CLI in AOT mode. All three paths
use the same Scene code, geometry, material, transforms and camera positions.

| Backend | Culling | Draw |
| --- | --- | --- |
| Flutter GPU | Dart | Direct |
| Direct Metal | Dart | Direct |
| Direct Metal | Compute | Indirect |

Each path runs in a fresh process in each of the six possible orders. Each
run samples the same 180 camera positions over 16 seconds of flight after
30 warmup frames. Three 960 × 540 targets allow three frames in flight.
The script checks draw counts, matches per-frame instance counts and total
vertex/index counts across both direct paths, and requires one indirect
draw per frame on the compute path. The compute path keeps visibility
counts on the GPU.

FPS measures uncapped offscreen throughput. CPU time includes updates and
submission. Completion latency includes queueing. The GPU column sums
Metal command buffer durations, which may overlap across frames. Flutter
GPU exposes completion without these timestamps. The table reports
medians across six runs per path. Find individual runs in
`build/instanced_city.json`. Use `--no-build` to repeat the measurement
with the same release binaries.

### Per-instance detail and occlusion

Use the same 262,144 lots to compare six GPU paths. All modes disable
multisampling so the visibility and color passes use the same sample locations.

```sh
dart run bin/main.dart --city --instanced --visibility=lodFirst --hot
dart run bin/main.dart --city --instanced --visibility=temporal --hot
dart run tool/compare_visibility.dart
dart run tool/inspect_visibility.dart
```

| `--visibility` | What changes | Indirect draws per frame |
| --- | --- | ---: |
| `packed` | Frustum culling writes the visible 80-byte records | 1 |
| `ids` | Write one 4-byte ID and fetch the transform and tint in the vertex shader | 1 |
| `lod` | Switch from stepped towers to tapered towers below 44 pixels, then four sides below 14 pixels | 3 |
| `hiz` | Draw large full-detail occluders into a separate linear-depth target before culling | 4 |
| `lodFirst` | Shade full detail, reduce the scene depth, test and shade the two cheaper levels | 3 |
| `temporal` | Predict visibility from the previous pyramid, then retest deferred instances against current depth | 6 |

The LOD metric is the larger projected dimension of the world bounds.
All three occlusion modes use those same discrete switches. The split
modes store and reload opaque color and depth around a compute pass,
with no dedicated depth draw. Temporal mode uses the previous camera
matrix and the previous first-phase depth pyramid. On a cold start or
resize it draws everything in the frustum in the first phase. A second
set of indirect commands draws recovered instances in the same frame.
Empty commands still count as draws.

One compute dispatch builds all five levels of the depth pyramid. Each
8 × 8 workgroup reduces one 32 × 32 tile, clamping the last row and
column as needed. Prediction counts one recovery workgroup for each
64 deferred IDs, rounding up. Metal dispatches that count indirectly.
In this city, reset and prediction share one serial encoder, then depth
reduction and recovery share a second encoder.

The [timing runner](tool/compare_visibility.dart) builds the standalone AOT
benchmark and balances the launch order across six runs per mode. It
writes raw timings to `build/visibility.json`. Every frame checks indirect
draws, ID draws and actual depth splits to reject silent fallbacks.
Use `--no-build` for repeat runs. The [inspection tool](tool/inspect_visibility.dart)
reads the GPU commands after each frame and totals color triangles and
instances per level, including recovered instances. These readbacks are
excluded from all timed runs.


## Heterogeneous city

![Frame 89 from the Metal counted draw path](skyline.png)

Run `dart run tool/compare_skyline.dart` here with Flutter and Dart on PATH.
The script builds the macOS Flutter GPU app and the standalone AOT CLI.
It rotates five paths through each launch position and writes batch times
and verification counts to `build/skyline.json`. Use `--no-build` only
when both executables still target `skyline_compare.dart`.

The [shared workload](../stress_scenes/lib/skyline.dart) packs 256 building
styles at three LODs in one vertex buffer and one uint32 index buffer.
A 32-row material uniform table is indexed by the instance stream. Districts
repeat four styles so the active set of mesh and LOD combinations varies
during the flight. All paths use the same camera, frustum planes, distance
thresholds, material shader, depth test and 262,144 candidate buildings.

- Flutter GPU and direct Metal use Dart culling and one instanced draw per
  nonempty bucket. Only visible instances are uploaded.
- The other three paths cull on Metal, scatter into fixed instance segments
  and compact nonempty buckets with the Scene compute kernel. The indirect
  loop encodes 768 draws, including zero-instance padding. The fixed ICB
  consumes the same list in one execution. The counted ICB executes only
  the prefix selected by the GPU. All three clear the tail for comparison.

Each run warms up for 30 frames, then times 180 completed offscreen
frames at 960×540 with up to three submissions in flight. No presentation,
readback or validation is timed. The runner compares captured RGBA bytes
at frames 0, 89 and 179, and checks GPU command records against Dart.
These are low-level rendering paths with frustum culling and LOD. They
exclude Scene traversal, PBR and Hi-Z. Frame time here is the reciprocal
of throughput, not the latency of a single submission.

For just the standalone example, run `dart run bin/skyline_compare.dart counted`
after `dart pub get`. Replace `counted` with `direct`, `loop` or `fixed` to
select a control. Set `SKYLINE_CAPTURE` to an output path prefix to save
the three verification frames as tightly packed RGBA8.

## Compare field culling

Run `dart run tool/compare_field.dart` with Flutter and Dart on PATH and
Metal validation disabled. The script builds two release hosts and runs
all six launch orders of three paths. The Flutter build replaces the
stress benchmark app in its normal build directory. Rebuild when switching
benchmarks.

- Flutter GPU and a direct Metal control use the same [Dart loop](../stress_scenes/lib/column_field.dart)
  to test bounds, animate survivors, compact and upload the instance stream.
  Both issue one indexed instanced draw.
- Direct Metal with compute runs that work on the GPU and draws indirectly.
  All three use the same camera path, geometry, shading and depth state.

Each launch warms up for 30 frames, then measures 120 frames at 1280 × 720
with three offscreen targets and a fixed 1/60 s simulation step. Timing
includes the final drain and excludes startup, presentation and readback.
The report divides 120 by the median batch duration. Raw durations are in
`build/field_times_us.json`.

This synthetic workload scans four million bounds every frame. Only about
8,650 survive. A spatial index or grid-aware culling could avoid most of
that scan. Use the other [benchmarks](#compare-backends) for ordinary Scene
workloads.

## Hot reload

Run `dart run bin/main.dart --hot` from this example. The first debug
launch fetches about 47 MB of pinned Flutter Zero artifacts. It uses a
temporary debug bundle and leaves the release app in `build/` untouched.

Once the terminal says `Hot reload ready`, edit the ring rotation speed
inside `Orrery.animate` in `../stress_scenes/lib/orrery.dart` and save.
The runner automatically reloads changed Dart sources after a short pause.
The animation continues with its existing objects and elapsed time.
A compile error leaves the previous version running. Fix the source and save again.

The watcher tracks Dart files imported by the app and its local packages.
Use `dart run bin/main.dart --hot --no-watch` for manual mode. Press **r**
to reload immediately in either mode.

Press **R** to rebuild the Dart kernel and restart the debug window with
fresh state. Use this for constructor changes or initialization in `main`.
Press **q** or close the window to quit. Restart the entire command after
changing dependencies, build hooks, native code or packaged assets.

## Verify

```sh
dart analyze
MTL_DEBUG_LAYER=1 dart test
dart run bin/main.dart --headless
MTL_DEBUG_LAYER=1 dart run bin/main.dart --frames=120
```

The tests check packaged shaders, 3D textures and command completion.
They compare compacted IDs and pixels against the Dart path, exercise
indirect dispatch and draws, and check pixels and GPU timestamps for three frames in flight.
Headless mode writes
`.dart_tool/orrery.png` using the same Metal renderer. The last command opens
the window and exits after 120 frames. The success message includes the
presented frame count and process ID. Both paths need a Metal device.

For a live hot reload regression test, run
`MTL_DEBUG_LAYER=1 dart run tool/test_hot_reload.dart` after `dart pub get`.
The test opens a temporary copy of the example, saves a syntax error,
then corrects it with an atomic file replacement. It checks that the
original model keeps animating and its frame counter advances.
Pass `--manual` to exercise the reload and restart keys instead. The
benchmark order, image and draw-count tests run independently of the GPU
with `dart test test/comparisons_test.dart`.

## Individual draw calls

To run [pure Metal](native/draw_compare.mm) alone, use the macOS command
line tools from this directory. The executable has its own geometry,
inline Metal shaders, queue, render targets, timers and readback. It runs
without Dart, Flutter, Scene, a shader bundle or the packet encoder.

```sh
mkdir -p build
xcrun clang++ -std=c++17 -fobjc-arc -O3 -framework Foundation -framework Metal \
  native/draw_compare.mm -o build/metal_draws
build/metal_draws
```

For the comparisons, also install Flutter and Dart.
Keep Metal validation off while timing.

```sh
dart run tool/compare_draws.dart
# Add three vertex batch variants to the four controls
dart run tool/compare_draws.dart --batches
# Reuse all release binaries
dart run tool/compare_draws.dart --no-build
# Run correctness checks separately with Metal validation
MTL_DEBUG_LAYER=1 dart test test/command_stream_test.dart
MTL_DEBUG_LAYER=1 build/metal_draws
```

The [Dart workload](../stress_scenes/lib/draw_calls.dart) binds a different
48-byte vertex range and calls `draw(3)` for each triangle. All paths
use a single pipeline and one 1600 × 1000 RGBA8 pass with up to three
submissions in flight. The 400 × 250 grid leaves space for 100,000 visible
triangles. Geometry and pipelines are prepared before timing. Every measured
frame repeats every bind and draw.

| Runner label | What runs |
| --- | --- |
| `flutter` | Flutter GPU through Scene and Impeller in a release macOS app |
| `dart` | Standalone Dart AOT with Scene calling Metal directly |
| `native` | Same Dart AOT binary with the [native encoder](../../packages/scene_metal/README.md#optional-native-command-stream) |
| `metal` | Standalone Objective-C++ directly encoding Metal commands |

With `--batches`, the runner adds three [vertex batch](../../packages/scene_metal/README.md#reusing-draw-packets)
variants to the same experiment.

| Runner label | Packet preparation |
| --- | --- |
| `fixed` | Rebuild per frame with one `add(view)` per draw. Resolve pipeline, depth and buffer state once per batch. |
| `bulk` | Rebuild per frame with one `addRange` over the contiguous geometry. |
| `replay` | Build once with `addRange` before warmup and reuse those packets on every frame. |

All standalone Dart paths enable frame QoS and binding caching. The packet
paths send up to 200,000 packets per frame through the same encoder. The
runner checks for a single packet call per measured frame.
Pure Metal binds the vertex buffer once, updates
the offset for every subsequent draw and issues the same draw commands
directly. It waits for the oldest command buffer before reusing a target.
The Dart paths use completion callbacks. This measures the whole submission
path, including differences in scheduling, validation and state tracking.

The runner uses eight rounds by default and fourteen with `--batches`.
Each path appears twice in each position. Outside the timer the runner
verifies the exact coverage mask and compares
SHA-256 digests of the full RGBA readback at each size across all launches.

The runner saves per-frame samples, warmup and frame counts, run times and
image digests to `build/draws-four.json` or `build/draws-batches.json`.
For the Dart workload, `setupUs` times the per-size preparation hook before
warmup, including the initial packet build for replay. The `fixed` and
`bulk` paths include packet construction in the timed loop.
The table reports the median of run means for wall time including queue
drain. FPS is its reciprocal, without window
presentation. Other columns give the median of within-run medians.
CPU spans command creation through submission, including the draw loop.
The packet interval sits inside that loop. The remainder includes Dart
packing, binding checks and pass setup. GPU times use Metal command buffer
timestamps on the standalone paths. Phases can overlap. The benchmark
isolates draw submission and excludes scene traversal, animation and culling.

## Compare backends

From this example directory run the following on an otherwise idle Mac.
For the comparison you need Flutter with macOS support for the Flutter GPU
build. Use a matching Dart SDK version for the standalone build.

```sh
dart run tool/compare.dart
```

This builds the [Flutter GPU host](../stress_bench/lib/metal_compare.dart)
and the [Dart CLI](bin/benchmark.dart) in release AOT mode. The CLI uses
Metal directly without Flutter Zero. To run just that side, use
`dart build cli -t bin/benchmark.dart -o build/bench` after `dart pub get`
and launch `build/bench/bundle/bin/benchmark` here.

The [shared runner](../stress_scenes/lib/offscreen.dart) animates the orrery
and five stress scenes at a fixed 1/60 s step. Both hosts cycle through
three 960 × 540 offscreen targets, waiting for GPU completion before reusing
a target. Each scene warms up for 30 frames, drains the queue, then measures
180 frames including the final drain. Rendering skips fail the run. The
script checks the frame settings, draw counts and vertex totals before
comparing runs. Keep Metal validation disabled when measuring.

The script alternates launch order over four pairs of fresh processes.
It prints a Markdown table of medians across runs and saves each run's
summary to `build/comparison.json`. Use `--no-build` to reuse the executables
or `--runs 1` for a smoke test.

- Frames/s measures completed offscreen throughput without display sync.
- CPU covers animation, update, encoding and submission in wall-clock ms.
- Frame measures ms from the same start until Dart observes GPU completion,
  including queueing and event-loop delay. The JSON also reports the
  interval from submission return to that callback.
- GPU sums [Metal command buffer durations](../../packages/scene_metal/README.md#timing-a-frame)
  in ms. Overlapping intervals count separately, so the sum can exceed
  frame latency. Flutter GPU exposes completion without these timestamps.
- Startup includes launching the process through the first completed
  offscreen frame. Peak RSS covers the whole process through the last scene.
  Flutter starts its normal macOS host window. The Dart CLI is headless.
  Host overhead affects both metrics.

### Full Scene packet benchmark

Run from this directory on macOS with Flutter, Dart and the Xcode
command line tools. Keep Metal API validation disabled for timing.

```sh
dart run tool/compare_scene_packets.dart
dart run tool/compare_scene_packets.dart --report build/scene-packets.json
```

Use `--no-build` only with the matching release hosts. This benchmark uses
`lib/metal_compare.dart` in the Flutter app. The individual draw benchmark
builds a different entry point in the same app.

The first experiment runs the six standard workloads in all six orders
of Flutter GPU, direct Dart Metal and the general packet stream. Both
standalone modes enable all five Metal frame optimizations. Each Metal
run records non-indexed and indexed draw counts, the maximum number of
non-indexed draws in any pass, encoder calls and the number of draws that
actually used each packet path. A pass with fewer than two non-indexed
draws cannot combine draws using `MetalVertexBatch`.

The second experiment uses a separate [rotating terrain](../stress_scenes/lib/tiled_terrain.dart)
with a physically based material, directional lighting and a shadow map.
It deliberately issues one draw for each of 128 × 128 tiles in both shadow
and color passes, plus a final fullscreen draw. This isolates a case with
two long runs of compatible draws. The same geometry also permits a merged
control with three draws per frame. Each of seven paths occupies every
launch position once.

| Mode | Work performed |
| --- | --- |
| `flutter` | Scene through Flutter GPU |
| `metal` | Scene through Dart Metal |
| `packets` | General stream around all Scene passes, including indexed draws |
| `fixed` | Rebuild one batch per terrain pipeline from individual tile views |
| `bulk` | Rebuild the packets for each contiguous tile range in one call |
| `replay` | Reuse the tile packets while Scene updates transforms and uniforms |
| `merged` | Submit the entire terrain vertex range once per pass on Dart Metal |

The table shows median offscreen FPS, medians of frame CPU and Metal GPU
p50s, and Scene pass CPU time. GPU intervals may overlap. The runner checks
the workload, per-path coverage and the last completed RGBA frame of each
workload after timing. It uses the existing narrow orrery tolerance from
`compare_optimizations.dart` and requires exact matches everywhere else.
Readbacks are inside the Flutter app sandbox and removed after comparison.

### Isolating Metal optimizations

From this directory, run the [comparison](tool/compare_optimizations.dart)
with the general Scene benchmark entry points.

```sh
dart run tool/compare_optimizations.dart
dart run tool/compare_optimizations.dart --report build/optimizations.json
# Or select a subset in an existing AOT build.
build/bench/bundle/bin/benchmark --optimizations=fences,mapped
```

The runner compares Flutter GPU, Metal with `none`, each of the
[five switches](../../packages/scene_metal/README.md#metal-optimizations)
in isolation, and `all`. One AOT binary runs every Metal variant. Eight
rounds balance launch positions and preceding variants. The first round
also compares each Metal path's final RGBA frame for every scene against
the control, after the measured batch drains. Five scenes require byte
equality. Only the orrery varied across repeated control launches. For it
the runner records and bounds changed pixels (0.02%), mean absolute byte
error (0.00025) and peak channel error (32 of 255). Captures are temporary.
Run `--rounds 1` for a smoke test. Use `--no-build` only with the matching
release binaries. `--no-build --resume` restarts an interrupted round.

`build/optimizations.json` contains per-process summaries. The `metrics`
object reports frame p50, p95 and p99. The report computes each FPS ratio
against the control from the same round before taking the median and
counting wins. `waitUs` measures waiting to reuse a
target. `animateUs`, `updateUs` and `renderUs` split time through submission,
including entry and exit of the optional QoS scope. `passesUs` sums render
graph pass times. `traversalUs` measures Scene pass traversal, frustum
testing and submission of visible items for batching before draw flush.
These last two are nested in rendering. Do not add them to total CPU time.
Metal also reports buffer writes, encoder lifetime, commit time and state
counters. Compare the same scene within a round and inspect the spread
across rounds before drawing conclusions about small differences.

## Updating the shaders

Only maintainers changing Scene's GLSL, shader manifests, material definitions
or bundle format need to regenerate the assets. From this example directory,
run:

```sh
dart run tool/generate_metal_shaders.dart
dart test
```

The command runs Scene's existing macOS shader build in a temporary directory.
Commit the refreshed `packages/scene_metal/assets/macos/` files alongside the
source changes. Generating new custom GLSL materials also requires a separate
build step.

To rebuild just the field shaders, run `dart run tool/build_field.dart` and
commit `assets/field.shaderbundle`.

Both commands compile with
[scenec](https://github.com/bdero/flutter_scene/tree/master/tools/scenec),
Scene's own shader compiler, and need no Flutter SDK. The first run downloads
the release that Scene pins (24 MB), checks its checksum and keeps it in
`.dart_tool/scenec/`. Set `FLUTTER_SCENE_SCENEC` to a path to use another build.

Flutter only loads the bundle format of its own version, so the Flutter control
app still needs `impellerc`. Set `IMPELLERC` or have it on PATH, run
`dart run tool/build_field.dart --control` and commit
`../stress_bench/assets/instanced.shaderbundle`.
