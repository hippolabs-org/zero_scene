import 'dart:convert';
import 'dart:io';
import 'dart:math' show sin, cos, atan;
import 'package:scene_3d/src/render/lod.dart'
    show lodScreenSize, blendLodLevels;
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:scene_metal/scene_metal.dart';
import 'package:vector_math/vector_math.dart';
import 'package:zero_scene_gpu/gpu_backend.dart' as gpu;

import 'downtown_foliage.dart';
import 'downtown_material.dart';
import 'downtown_sound.dart';
import 'downtown_stats.dart';
import 'downtown_terrain.dart';
import 'meshlet_city.dart' show decodeSky;
import 'scene_sound.dart';
import 'traffic.dart';

export 'traffic.dart' show flightSeconds, riverSeconds;

const downtownWidth = 1920, downtownHeight = 1080;

// One closed Catmull-Rom spline. Position is south, altitude, west in metres.
// Yaw and pitch (degrees) let the camera look through a bend before entering
// it, and track the skyline while flying back out over the Hudson.
final _route = <(Vector3, double, double)>[
  (Vector3(600, 2.5, 820), -33, 1),
  (Vector3(580, 2.7, 800), -34, 1),
  (Vector3(507, 4.7, 730), -29, -1),
  (Vector3(389, 8, 602), -30, -1),
  (Vector3(289, 11, 461), -21, -3),
  // Cross the railing, skim the lawn between the trees, then climb out
  // over the north side of the inlet before rejoining the tower run.
  (Vector3(281, 7, 377), -18, -4),
  (Vector3(274.4, 5.8, 350), -13, 4),
  (Vector3(269, 4.85, 343), -3, 1.5),
  (Vector3(269.55, 4.75, 335), -9, -8),
  (Vector3(273.8, 6.35, 327), -29, 12),
  (Vector3(261, 27, 315), -31, 16),
  (Vector3(207, 48, 278), -23, 12),
  (Vector3(184, 86, 201), -19, 3),
  (Vector3(119, 86, 82), -8, 6),
  (Vector3(77, 54, -38), 0, 0),
  (Vector3(73, 67, -153), 24, -4),
  (Vector3(125, 78, -259), 72, -14),
  (Vector3(219, 55, -254), 94, -13),
  (Vector3(304, 32, -236), 53, -5),
  (Vector3(340, 28, -290), 14, 3),
  (Vector3(358, 47, -365), 20, 10),
  (Vector3(379, 89, -442), 71, 9),
  (Vector3(446, 158, -444), 99, 1),
  (Vector3(520, 230, -356), 68, -11),
  (Vector3(652, 251, -244), 11, -16),
  (Vector3(792, 244, -75), -54, -16),
  (Vector3(885, 218, 122), -83, -12),
  (Vector3(914, 146, 340), -71, -9),
  (Vector3(860, 74, 560), -56, -6),
  (Vector3(751, 27, 734), -43, -4),
  (Vector3(645, 6.8, 805), -36, -3),
];

// Preserve the poses embedded in profiles recorded before the park pass.
final _originalRoute = [
  ..._route.take(4),
  (Vector3(258, 22, 455), -27.0, 1.0),
  (Vector3(208, 45, 324), -22.0, 2.0),
  ..._route.skip(12),
];

MeshletCamera downtownCamera(double seconds, {bool park = true}) {
  final route = park ? _route : _originalRoute;
  final clock = seconds % flightSeconds * route.length / flightSeconds;
  // Ease down to skimming speed at the loop seam, then surge across the
  // wake. The correction and its first two derivatives vanish at both ends.
  final phase = clock > route.length / 2 ? clock - route.length : clock;
  // A shorter return ramp keeps the dive under the flight speed limit.
  final ramp = (1 - phase * phase / (park && phase < 0 ? 8 : 16)).clamp(
    0.0,
    1.0,
  );
  final t = clock - .82 * phase * ramp * ramp * ramp;
  final i = t.floor(), u = t - i;
  final a = route[(i - 1) % route.length];
  final b = route[i % route.length];
  final c = route[(i + 1) % route.length];
  final d = route[(i + 2) % route.length];
  final wa = -.5 * u * (1 - u) * (1 - u);
  final wb = 1 - u * u * (2.5 - 1.5 * u);
  final wc = u * (.5 + u * (2 - 1.5 * u));
  final wd = -.5 * u * u * (1 - u);
  final eye = a.$1 * wa + b.$1 * wb + c.$1 * wc + d.$1 * wd;
  final yaw = radians(a.$2 * wa + b.$2 * wb + c.$2 * wc + d.$2 * wd);
  final pitch = radians(a.$3 * wa + b.$3 * wb + c.$3 * wc + d.$3 * wd);
  final look = Vector3(
    sin(yaw) * cos(pitch),
    sin(pitch),
    -cos(yaw) * cos(pitch),
  );
  final yawRate =
      (b.$2 - a.$2) * (.5 - 2 * u + 1.5 * u * u) +
      (c.$2 - b.$2) * (.5 + 3 * u - 3 * u * u) +
      (d.$2 - c.$2) * (1.5 * u * u - u);
  final bank = radians(yawRate * .094);
  final up = Vector3(sin(bank) * cos(yaw), cos(bank), sin(bank) * sin(yaw));
  final vp = makePerspectiveMatrix(
    .98,
    downtownWidth / downtownHeight,
    .5,
    4500,
  )..multiply(makeViewMatrix(eye, eye + look, up));
  return MeshletCamera(
    viewProjection: vp,
    eye: eye,
    seconds: seconds - riverSeconds,
  );
}

enum DowntownOptimization {
  gpuLod('gpu-lod'),
  narrowFade('narrow-fade'),
  simpleGeometry('simple-geometry'),
  materialLod('material-lod'),
  hiZ('hi-z');

  const DowntownOptimization(this.flag);
  final String flag;
}

List<DowntownOptimization> downtownOptions(List<String> args) {
  final defaults = args.contains('--baseline')
      ? const <DowntownOptimization>[]
      : args.contains('--all-optimizations')
      ? DowntownOptimization.values
      : downtownDefaults;
  return [
    for (final o in DowntownOptimization.values)
      if ((defaults.contains(o) || args.contains('--${o.flag}')) &&
          !args.contains('--no-${o.flag}'))
        o,
  ];
}

const downtownDefaults = DowntownOptimization.values;

// A bounded dead band around the fade curve prevents camera jitter from
// reversing a transition. Mirror this function in selectBuildingLod.
double stableCoverage(
  double previous,
  double ratio,
  double blend,
  double hysteresis,
) {
  final value = (ratio - 1) / (2 * blend) + .5;
  final margin = previous < 0 ? 0.0 : hysteresis / (2 * blend);
  return previous.clamp(value - margin, value + margin).clamp(0.0, 1.0);
}

// The same screen-size and blend functions as Scene's LodSelection, with
// meshlet page groups taking the place of per-node Geometry objects.
MetalMeshletLod buildingLod(
  Uint32List groups,
  Float32List spheres, {
  Iterable<DowntownOptimization> options = const [],
}) {
  if (spheres.length % 4 != 0 || spheres.any((v) => !v.isFinite)) {
    throw const FormatException('Invalid building spheres');
  }
  final centers = [
    for (var i = 0; i < spheres.length; i += 4)
      Vector3(spheres[i], spheres[i + 1], spheres[i + 2]),
  ];
  final weights = Float32List(centers.length)..fillRange(0, centers.length, -1);
  final narrow = options.contains(DowntownOptimization.narrowFade);
  final threshold = options.contains(DowntownOptimization.simpleGeometry)
      ? .115
      : .075;
  final blend = narrow ? .09 : .30;
  final hysteresis = narrow ? .025 : 0.0;
  final thresholds = [threshold, 0.0];
  return MetalMeshletLod(
    groups: groups,
    count: centers.length,
    gpu: options.contains(DowntownOptimization.gpuLod)
        ? MetalScreenLod(
            spheres: spheres,
            threshold: threshold,
            blend: blend,
            hysteresis: hysteresis,
          )
        : null,
    coverage: (camera) {
      // For a rigid view the length of the vertical projection row is cot(fov/2).
      final fov = 2 * atan(1 / camera.viewProjection.getRow(1).xyz.length);
      for (var i = 0; i < weights.length; i++) {
        final size = lodScreenSize(
          center: centers[i],
          radius: spheres[i * 4 + 3],
          cameraPosition: camera.eye,
          fovRadiansY: fov,
        );
        if (narrow) {
          weights[i] = stableCoverage(
            weights[i],
            size / threshold,
            blend,
            hysteresis,
          );
          continue;
        }
        final level = blendLodLevels(size, thresholds, blendRange: blend).first;
        weights[i] = level.level == 0 ? level.fade : 0;
      }
      return weights;
    },
  );
}

class Downtown {
  Downtown._(this.backend, this.textures, this.renderer);
  final MetalBackend backend;
  final List<gpu.Texture> textures;
  final MetalMeshletRenderer renderer;

  static Future<Downtown> load(
    MetalBackend backend, {
    int width = downtownWidth,
    int height = downtownHeight,
    bool stream = false,
    bool vegetation = true,
    Iterable<DowntownOptimization> options = downtownDefaults,
  }) async {
    if (width * 9 != height * 16) {
      throw ArgumentError('The flight camera requires a 16:9 target');
    }
    final assets = backend.assets;
    Future<Uint8List> inflate(String name) async => Uint8List.fromList(
      gzip.decode(Uint8List.sublistView(await assets.load('assets/$name.gz'))),
    );
    final index =
        jsonDecode(
              utf8.decode(
                Uint8List.sublistView(
                  await assets.load('assets/downtown/index.json'),
                ),
              ),
            )
            as Map<String, dynamic>;
    final pages = MetalMeshletPages(
      bounds: Float32List.sublistView(await inflate('downtown/bounds.bin')),
      base: await inflate(
        options.contains(DowntownOptimization.simpleGeometry)
            ? 'downtown/simple.bin'
            : 'downtown/base.bin',
      ),
      pageSizes: [for (final tile in index['tiles'] as List) tile[3] as int],
      readPage: (id) => inflate('downtown/$id.bin'),
      triangles: index['batch'] as int,
      pinDetail: !stream,
      lod: buildingLod(
        Uint32List.sublistView(await inflate('downtown/groups.bin')),
        Float32List.sublistView(await inflate('downtown/spheres.bin')),
        options: options,
      ),
    );
    final ctx = backend.context;
    final sky =
        ctx.createTexture(
          .devicePrivate,
          2048,
          1024,
          enableRenderTargetUsage: false,
        )..overwrite(
          ByteData.sublistView(
            decodeSky(
              await assets.load('assets/kloppenheim_06_puresky_2k.hdr'),
            ),
          ),
        );
    final roofBytes = await inflate('downtown/roofs.bin');
    final groundBytes = await inflate('downtown/ground.bin');
    final terrain = DowntownTerrain(
      groundBytes,
      roofBytes,
      Uint16List.sublistView(await inflate('downtown/elevation.bin')),
    );
    final elevations = terrain.atlas();
    final foliage = vegetation
        ? downtownFoliage(
            elevations,
            groundBytes,
            roofBytes,
            Float32List.sublistView(await inflate('downtown/trees.bin')),
          )
        : null;
    final atlas = ctx.createTexture(
      .devicePrivate,
      terrainWidth,
      terrainHeight,
      format: .r32g32b32a32Float,
      enableRenderTargetUsage: false,
    )..overwrite(ByteData.sublistView(elevations));
    final roofs = ctx.createTexture(
      .devicePrivate,
      2048,
      2048,
      format: .r8UNormInt,
      enableRenderTargetUsage: false,
    )..overwrite(ByteData.sublistView(roofBytes));
    final facades = ctx.createTexture(
      .devicePrivate,
      512,
      512,
      textureType: .texture2DArray,
      layerCount: 5,
      mipLevelCount: 10,
      enableRenderTargetUsage: false,
    );
    final pixels = await inflate('facades.rgba');
    int offset = 0;
    for (int i = 0; i < 5; i++) {
      for (int mip = 0; mip < 10; mip++) {
        final size = 512 >> mip;
        final end = offset + size * size * 4;
        facades.overwrite(
          ByteData.sublistView(pixels, offset, end),
          slice: i,
          mipLevel: mip,
        );
        offset = end;
      }
    }
    final walls = ctx.createTexture(
      .devicePrivate,
      2048,
      2048,
      enableRenderTargetUsage: false,
    )..overwrite(ByteData.sublistView(await inflate('downtown/surfaces.bin')));
    final ground = ctx.createTexture(
      .devicePrivate,
      4096,
      4096,
      enableRenderTargetUsage: false,
    )..overwrite(ByteData.sublistView(groundBytes));
    final segments = ctx.createTexture(
      .devicePrivate,
      128,
      128,
      format: .r32g32b32a32Float,
      enableRenderTargetUsage: false,
    )..overwrite(ByteData.sublistView(await inflate('downtown/segments.bin')));
    final light = ctx.createTexture(
      .devicePrivate,
      2048,
      2048,
      format: .r8UNormInt,
      enableRenderTargetUsage: false,
    )..overwrite(ByteData.sublistView(await inflate('downtown/light.bin')));
    final textures = [
      sky,
      roofs,
      facades,
      walls,
      ground,
      segments,
      light,
      atlas,
    ];
    final renderer = MetalMeshletRenderer(
      backend,
      pages.scene,
      width: width,
      height: height,
      pages: pages,
      foliage: foliage,
      terrain: MetalMeshletTerrain(
        heights: atlas,
        maxPatches: terrain.capacity,
        verticesPerPatch: patchQuads * patchQuads * 6,
        select: terrain.select,
      ),
      pageVertexSource: vegetation
          ? '$parkWind\n$trafficSource'
          : trafficSource,
      surfaceVertices: waterVertices,
      planarReflection: true,
      hiZ: options.contains(DowntownOptimization.hiZ),
      materialSource: [
        if (options.contains(DowntownOptimization.materialLod))
          '#define MATERIAL_LOD 1',
        downtownMaterial,
        if (vegetation) foliageShader,
      ].join('\n'),
      materialTextures: textures,
    );
    final city = Downtown._(backend, textures, renderer);
    try {
      await renderer.waitForPages();
      return city;
    } catch (_) {
      city.dispose();
      rethrow;
    }
  }

  Future<void> warmUp(gpu.Texture color, MeshletCamera camera) async {
    await renderer.draw(color, camera);
    await renderer.waitForPages();
    await renderer.draw(color, camera);
  }

  void dispose() {
    renderer.dispose();
    for (final texture in textures) {
      backend.host.releaseTexture(texture);
    }
  }
}

Future<void> runDowntown(MetalBackend backend, List<String> args) async {
  final uhd = args.contains('--4k');
  final width = uhd ? 3840 : downtownWidth,
      height = uhd ? 2160 : downtownHeight;
  final options = downtownOptions(args);
  final city = await Downtown.load(
    backend,
    width: width,
    height: height,
    stream: args.contains('--stream'),
    vegetation: !args.contains('--no-vegetation'),
    options: options,
  );
  final renderer = city.renderer;
  String? option(String key) =>
      args.where((a) => a.startsWith('--$key=')).firstOrNull?.split('=').last;
  final start = double.parse(option('time') ?? '0');
  final profile = option('profile');
  final stats = DisplayStats();
  final hud = args.contains('--stats')
      ? FlightOverlay(backend, width, height)
      : null;
  const warm = Duration(seconds: 2);
  final measured = profile != null;
  SceneSound? sound;
  try {
    sound = await SceneSound.open(args, downtownSoundscape);
    if (args.contains('--headless')) {
      final color = backend.context.createTexture(
        .devicePrivate,
        width,
        height,
      );
      try {
        final camera = downtownCamera(start);
        await city.warmUp(color, camera);
        await renderer.draw(color, camera);
        final bytes = await backend.readTextureAsync(color);
        final image = img.Image.fromBytes(
          width: width,
          height: height,
          bytes: bytes.buffer,
          numChannels: 4,
        );
        final file = File('.dart_tool/downtown.png');
        await file.writeAsBytes(img.encodePng(image));
        print('Rendered ${file.path}');
      } finally {
        backend.host.releaseTexture(color);
      }
    } else {
      await runMetalWindow(
        backend: backend,
        title: 'Lower Manhattan',
        width: width,
        height: height,
        frameLimit: int.tryParse(option('frames') ?? ''),
        durationLimit: measured
            ? warm + const Duration(seconds: flightSeconds)
            : null,
        onPresented: hud != null || measured ? stats.presented : null,
        draw: (color, elapsed) async {
          final time = measured
              ? ((elapsed - warm).inMicroseconds / 1e6).clamp(
                  0.0,
                  flightSeconds - .00001,
                )
              : start + elapsed.inMicroseconds / 1e6;
          sound?.advance(time);
          final camera = downtownCamera(time);
          if (hud == null && !measured) return renderer.draw(color, camera);
          hud?.update(stats.snapshots);
          final tiles = renderer.residentPages;
          final task = backend.timeGpuWork(
            () => renderer.draw(color, camera, overlay: hud?.texture),
          );
          await task.result;
          stats.complete(elapsed, task.timing.elapsed, tiles);
        },
      );
      if (profile != null) {
        print(
          'Drawable timestamps: ${stats.frames.length} valid, ${stats.dropped} missing.',
        );
        stats.save(
          profile,
          backend.deviceName,
          width,
          height,
          warm.inMicroseconds,
          warm.inMicroseconds + riverSeconds * 1000000,
          warm.inMicroseconds + (flightSeconds - riverSeconds) * 1000000,
          warm.inMicroseconds + flightSeconds * 1000000,
          stream: args.contains('--stream'),
          vegetation: city.renderer.foliage != null,
          optimizations: options.map((o) => o.name).toList(),
        );
      }
    }
    print(
      '${renderer.residentPages} tiles resident, ${renderer.pageUploads} uploads, ${renderer.pageEvictions} evictions',
    );
  } finally {
    await sound?.close();
    hud?.dispose();
    city.dispose();
  }
}
