# zero_scene

An experiment that runs [Scene](https://github.com/bdero/flutter_scene), the 3D engine behind `flutter_scene`, on a Mac without the Flutter framework. Plain Dart code draws through Metal straight into a macOS window, or headlessly on the Dart VM for tests and benchmarks.

> [!WARNING]
> **Work in progress.** This is a place to try ideas for Scene, with no releases or stable API. Anything can change or break between commits. It is a personal project and not an official part of `flutter_scene` or Flutter. To build an app, use [flutter_scene](https://github.com/bdero/flutter_scene).

![A puppy in a meadow across the river from Manhattan](examples/macos_standalone/park.jpg)

![Flying between Lower Manhattan towers on Metal](examples/macos_standalone/downtown.jpg)

## What it is for

- Find out how far Scene's public API and a separate graphics backend can go without Flutter.
- Try GPU-driven rendering on Apple Silicon: culling and level of detail in compute shaders, meshlets and indirect draws.
- Compare Flutter GPU with direct Metal on the same scenes.
- Build and test add-ons such as fur, vegetation, character movement and generated sound.

Useful results may be proposed to `flutter_scene` one by one. An early draft, [flutter_scene#790](https://github.com/bdero/flutter_scene/pull/790), showed the experiment to collect feedback and is now closed.

## Status

| Area | State |
| --- | --- |
| Platform | Apple Silicon Macs only. Tested on one M1 Pro with macOS 27, Xcode 27 and Dart 3.14.5. |
| iOS, Intel Macs, Windows, Linux, Android, web | Not supported. |
| Use inside a Flutter app | Not supported. The Metal host runs its own window. Only [scene_fur](packages/scene_fur) and the benchmark control app use Flutter. |
| Scene features | The demos and tests cover part of Scene. Expect gaps elsewhere. |
| Packages | Not on pub.dev. They use local paths, a pinned copy of Scene and a patch on top of it. |
| Demos | The park and Manhattan use their own Metal shaders, written for these two scenes. They are not general Scene features. |
| Tests | Run by hand on a Mac. There is no CI. |

## Run the demos

Use an Apple Silicon Mac with macOS 14 or newer, a recent Xcode selected with `xcode-select`, Git, CMake and the standalone Dart SDK. The example uses precompiled shader bundles. You can run it without installing Flutter or `impellerc`. The first build also downloads the codec sources for SoLoud, which plays the sound.

```sh
git clone https://github.com/flowhorn/zero_scene.git
cd zero_scene
dart run tool/bootstrap.dart
cd examples/macos_standalone
dart pub get
dart run bin/main.dart --downtown
dart run bin/main.dart --park
```

The first windowed launch downloads a checksum-pinned [Flutter Zero](https://github.com/knopp/flutter_zero) runtime. Add `--hot` for the debug runtime with automatic reload on save. Headless rendering uses the installed Dart VM directly.

Both demos play [generated sound](examples/macos_standalone/SOUND.md). Use `--no-sound` to turn it off or `--volume=0.5` to lower it.

The [park](examples/macos_standalone/PARK.md) follows a furry puppy through a meadow across the river. Add `--dash` to walk with Dash instead.

The [downtown flight](examples/macos_standalone/README.md#downtown-flight) descends between Financial District towers and climbs past One World Trade Center. Its experimental Metal renderer streams CityGML geometry, shades the buildings with New York facade photographs and draws visible meshlets with indirect commands. Run `--waterfront` for the [original Hudson view and benchmark](examples/macos_standalone/README.md#lower-manhattan).

From the same directory, try the orrery, the compute-driven field or the original synthetic city with temporal occlusion culling.

```sh
dart run bin/main.dart --hot
dart run bin/main.dart --gpu-driven --stress --fly
dart run bin/main.dart --city --instanced --visibility=temporal
dart run bin/main.dart --city --instanced --headless
```

The last command writes `.dart_tool/instancedcity.png`. See the [example guide](examples/macos_standalone/README.md) for the controls, verification steps and shader build.

## Benchmarks

The figures in the guides come from one Mac, often with other work running. Measure on your own Mac before relying on them.

Run these commands from `examples/macos_standalone`. The comparisons with Flutter GPU also require a Flutter SDK with macOS desktop support. The runners build release binaries and write measurements under `build/`.

| Experiment | Command |
| --- | --- |
| Lower Manhattan with direct drawing, whole parts and meshlets | `dart run tool/compare_meshlets.dart` |
| Scene workloads on Flutter GPU and Metal | `dart run tool/compare.dart` |
| InstancedMesh city with Dart and GPU culling | `dart run tool/compare_instanced_city.dart` |
| Six Metal visibility paths including LOD and Hi-Z, standalone Dart only | `dart run tool/compare_visibility.dart` |
| Heterogeneous city with indirect command buffers | `dart run tool/compare_skyline.dart` |
| Field with compaction and indirect draws | `dart run tool/compare_field.dart` |
| Individual draws from Dart, Flutter GPU, native encoding and pure Metal | `dart run tool/compare_draws.dart --batches` |
| Metal optimization switches | `dart run tool/compare_optimizations.dart` |
| Scene draw packets and rotating terrain | `dart run tool/compare_scene_packets.dart` |

Read the [benchmark methodology](examples/macos_standalone/README.md#compare-backends) before comparing throughput, CPU time and GPU duration. The [shared workloads](examples/stress_scenes/lib) run in the standalone host and the [Flutter control app](examples/stress_bench/lib).

## How this tracks Scene

This experiment started in [flutter_scene#790](https://github.com/bdero/flutter_scene/pull/790) at [1f9905a1](https://github.com/bdero/flutter_scene/commit/1f9905a1a5613aca3ac7cf90f84a057349e94f66). It keeps the upstream checkout clean.

- [third_party/flutter_scene](third_party/flutter_scene) pins upstream master at [fb9ca6e5](https://github.com/bdero/flutter_scene/commit/fb9ca6e57cda9470098c0c94a8011a3fa3346510) using a Git submodule.
- [zero_scene_gpu](packages/zero_scene_gpu) imports the pinned internal GPU interfaces and supplies the experimental indexed draw helpers. These interfaces are internal to Scene and may change between upstream revisions.
- [zero_scene_renderer](packages/zero_scene_renderer) schedules render passes and partitions indexed geometry into meshlets in plain Dart.
- [scene_fur](packages/scene_fur) grows fur on any glTF model, styled with textures. It is the one package here that works in a normal Flutter app. See the [example](examples/fur).
- [scene_groom](packages/scene_groom) defines strands, guides and surface attachments in pure Dart. The [park puppy](examples/macos_standalone/PARK.md) uses it for fur.
- [scene_vegetation](packages/scene_vegetation) builds on those strands for the park meadow and Manhattan grass patches. It also defines the park elm, tree crowns, wind and levels of detail.
- [scene_character](packages/scene_character) mixes gait clips by speed and plants the feet of rigged Scene characters on uneven ground. The park uses it for Dash and for the puppy's legs.
- [scene_audio](packages/scene_audio) generates sounds in Dart and places them around the camera. [scene_audio_soloud](packages/scene_audio_soloud) plays them through SoLoud without Flutter. See [the sound guide](examples/macos_standalone/SOUND.md).
- [scene_formats_groom](packages/scene_formats_groom) reads and writes procedural surface groom recipes. It is an optional dependency for apps that load coat assets.
- [scene_metal](packages/scene_metal/README.md) includes the [Metal bindings](packages/scene_metal/lib/src/metal), backend, native command encoder, macOS host and packaged shaders.
- [Bootstrap](tool/bootstrap.dart) extracts the pinned `scene_3d` into an ignored directory under `packages/` and applies [the renderer patch](patches/scene_3d.patch). Both benchmark hosts use this copy. The patch carries GPU instance culling, indirect draws, LOD and Hi-Z from the experiment. The depth sampling path is enabled only on this Metal backend.

When changing the upstream pin or patch, move the generated `packages/scene_3d` aside, rerun bootstrap and run `dart pub get` in the example. Preserve renderer edits in the patch. [Regenerate the shader bundles](examples/macos_standalone/README.md#updating-the-shaders) when shader inputs change.

## Feedback

Issues with ideas, questions or results from other Macs are welcome. Please report bugs in Scene itself [upstream](https://github.com/bdero/flutter_scene/issues), after checking that they also occur there without this patch.

## License

The project uses the [MIT license](LICENSE) and includes work by Brandon DeRosier and the Scene contributors. The bundled Metal bindings and their tooling retain the [BSD 3-Clause license](packages/scene_metal/LICENSE.metal). The NYC data, photography and rendered city artwork have [separate terms and credits](examples/macos_standalone/assets/SOURCES.md).
