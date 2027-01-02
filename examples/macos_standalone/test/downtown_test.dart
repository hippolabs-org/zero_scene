@TestOn('mac-os')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:scene_metal/scene_metal.dart';
import 'package:scene_metal/vegetation.dart' show grassNeighborhood;
import 'package:test/test.dart';
import 'package:vector_math/vector_math.dart';

import '../bin/downtown.dart';
import '../bin/downtown_foliage.dart';
import '../bin/downtown_stats.dart';
import '../bin/downtown_terrain.dart';
import '../bin/traffic.dart';
import '../tool/build_lidar.dart' as survey;

void main() {
  late final backend = installMetal(
    root: Directory.current,
    engine: Directory('../../packages/scene_3d'),
    optimizations: MetalOptimization.values,
  );
  test('downtown switches isolate a variant and can override the defaults', () {
    expect(downtownOptions([]), downtownDefaults);
    expect(downtownOptions(['--baseline']), isEmpty);
    for (final opt in DowntownOptimization.values) {
      expect(downtownOptions(['--baseline', '--${opt.flag}']), [opt]);
      expect(
        downtownOptions(['--all-optimizations', '--no-${opt.flag}']),
        DowntownOptimization.values.where((o) => o != opt),
      );
    }
  });

  test('the river animates with a stationary camera', () async {
    const width = 320, height = 180;
    final scene = await Downtown.load(backend, width: width, height: height);
    addTearDown(scene.dispose);
    final size =
        (jsonDecode(
                  File('assets/downtown/index.json').readAsStringSync(),
                )['tiles']
                as List)
            .length;
    expect(scene.renderer.residentPages, size);
    final target = backend.context.createTexture(.devicePrivate, width, height);
    addTearDown(() => backend.host.releaseTexture(target));
    final camera = downtownCamera(0);
    await scene.warmUp(target, camera);
    final before = await backend.readTextureAsync(target);
    final overlay = FlightOverlay(backend, width, height)..update([]);
    addTearDown(overlay.dispose);
    await scene.renderer.draw(
      target,
      MeshletCamera(
        viewProjection: camera.viewProjection,
        eye: camera.eye,
        seconds: camera.seconds + .5,
      ),
      overlay: overlay.texture,
    );
    final after = await backend.readTextureAsync(target);
    // The panel must draw over the sky regardless of the scene depth.
    final pixel = (width * 18 + 277) * 4;
    expect(after[pixel], lessThan(before[pixel] ~/ 2));
    // Sample only the foreground, clear of the skyline and moving traffic.
    int changed = 0;
    for (int i = 4 * width * 135; i < before.length; i += 4) {
      if ((before[i + 1] - after[i + 1]).abs() > 8) changed++;
    }
    expect(changed, greaterThan(width * 45 ~/ 4));
    // Freeze the low park view. Time alone must move foreground blades.
    final park = downtownCamera(9);
    await scene.renderer.draw(target, park);
    final still = await backend.readTextureAsync(target);
    await scene.renderer.draw(
      target,
      MeshletCamera(
        viewProjection: park.viewProjection,
        eye: park.eye,
        seconds: park.seconds + .67,
      ),
    );
    final wind = await backend.readTextureAsync(target);
    int blades = 0;
    for (int i = 4 * width * 135; i < still.length; i += 4) {
      if ((still[i + 1] - wind[i + 1]).abs() > 6) blades++;
    }
    expect(blades, greaterThan(width));
    await scene.renderer.draw(target, downtownCamera(21));
    expect(scene.renderer.pageUploads, size);
    expect(scene.renderer.pageEvictions, 0);
  }, timeout: const Timeout(Duration(minutes: 2)));

  test(
    'display cadence counts presentation intervals separately from GPU work',
    () {
      final stats = DisplayStats();
      for (int i = 0; i < 32; i++) {
        final elapsed = Duration(milliseconds: 20 * i);
        stats.complete(elapsed, const Duration(milliseconds: 7), 18);
        stats.presented(elapsed, i == 27 ? 0 : 100 + i * .02);
      }
      expect(stats.dropped, 1);
      expect(stats.snapshots.single[1], closeTo(50, .001));
      final all = stats.summary(0, 640000);
      expect(all['frames'], 31);
      expect(all['fps'], closeTo(30 / .62, .001));
      expect(all['gpuMs'], 7);
      expect(stats.summary(0, 200000)['frames'], 10);
    },
  );

  test('the camera and lens stay continuous through the entire loop', () {
    var previous = downtownCamera(0);
    final start = previous;
    double peak = 0;
    for (int i = 1; i <= 60 * flightSeconds; i++) {
      final camera = downtownCamera(i / 60);
      final speed = (camera.eye - previous.eye).length * 60;
      if (speed > peak) peak = speed;
      expect(speed, lessThan(220), reason: 'cut at frame $i');
      for (final row in [0, 1, 3]) {
        final a = previous.viewProjection.getRow(row).xyz;
        final b = camera.viewProjection.getRow(row).xyz;
        expect(
          (a - b).length,
          lessThan(.04),
          reason: 'lens or rotation jump at frame $i',
        );
      }
      expect(camera.seconds - previous.seconds, closeTo(1 / 60, 1e-8));
      previous = camera;
    }
    expect(peak, greaterThan(140));
    expect(previous.eye, start.eye);
    expect(previous.viewProjection, start.viewProjection);
  });
  Uint8List asset(String name) => Uint8List.fromList(
    gzip.decode(File('assets/downtown/$name.bin.gz').readAsBytesSync()),
  );

  test(
    'terrain shares borders, excludes the river and refines nearby ground',
    () {
      final land = DowntownTerrain(
        asset('ground'),
        asset('roofs'),
        Uint16List.sublistView(asset('elevation')),
      );
      final data = land.component;
      expect(land.regions.length, 48);
      expect(data.heightAt(260, 336), closeTo(3.07, .03));
      expect(land.regions.any((s) => s.region.maxHeight > 10), isTrue);
      expect(data.heightAt(100, 300), isNull);
      expect(data.heightAt(100, 258), closeTo(0, .01));
      expect(data.heightAt(100, 0), greaterThan(1));
      expect(data.heightAt(100, 257), isNotNull);
      expect(data.heightAt(300, 300), isNotNull);
      final atlas = land.atlas();
      var grass = 0;
      for (final s in land.regions) {
        final r = s.region;
        expect(r.maxHeight, lessThanOrEqualTo(maxElevation));
        for (var i = 0; i < 129; i++) {
          for (final v in [i, i * 129, i * 129 + 128, 128 * 129 + i]) {
            final x = (r.coord.x + 4) * 128 + v % 129;
            final z = (r.coord.z + 4) * 128 + v ~/ 129;
            expect(atlas[(z * terrainWidth + x) * 4], r.heights[v]);
          }
        }
      }
      for (var i = 1; i < atlas.length; i += 4) {
        if (atlas[i] > 0) grass++;
      }
      expect(grass, greaterThan(1000));
      final patches = land.select(downtownCamera(20));
      expect(patches.length, lessThan(land.capacity * 4));
      final levels = {for (var k = 3; k < patches.length; k += 4) patches[k]};
      expect(levels, containsAll([0, 1, 2]));
    },
  );

  test(
    'building coverage follows projected diameter and blends across the threshold',
    () {
      final lod = buildingLod(
        Uint32List.fromList([1, 1]),
        Float32List.fromList([0, 0, 0, 7.5]),
      );
      double at(double distance, {double fov = 1.57079632679}) => lod
          .coverage(
            MeshletCamera(
              viewProjection: makePerspectiveMatrix(fov, 16 / 9, .5, 4500),
              eye: Vector3(0, 0, distance),
              seconds: 0,
            ),
          )
          .single;
      expect(at(0), 1);
      expect(at(100), closeTo(.5, .001));
      expect(at(200), 0);
      expect(at(200, fov: .5), 1);
      expect(at(101), lessThan(at(99)));
    },
  );

  test('every fading building has complete base and detail groups', () {
    final bounds = Float32List.sublistView(asset('bounds'));
    final groups = Uint32List.sublistView(asset('groups'));
    final spheres = Float32List.sublistView(asset('spheres'));
    expect(groups.length, bounds.length ~/ 8);
    final mask = Uint8List(1 + spheres.length ~/ 4);
    for (var i = 0; i < groups.length; i++) {
      mask[groups[i]] |= bounds[i * 8 + 6] > 0 ? 1 : 2;
    }
    expect(mask.length, greaterThan(1000));
    expect(mask.skip(1), everyElement(3));
  });

  test(
    'the smaller proxies preserve all cluster offsets and conservative bounds',
    () {
      final base = asset('base'), simple = asset('simple');
      final bounds = Float32List.sublistView(asset('bounds'));
      final groups = Uint32List.sublistView(asset('groups'));
      expect(simple.length, base.length);
      final vertices = ByteData.sublistView(simple);
      var changed = 0;
      for (int i = 0; i < groups.length; i++) {
        final at = i * 8;
        if (bounds[at + 6] > 0) continue;
        final start = bounds[at + 7].toInt() * 12;
        var different = false;
        for (int k = start; k < start + 96 * 12; k++) {
          if (simple[k] != base[k]) {
            different = true;
            break;
          }
        }
        if (!different) continue;
        changed++;
        expect(groups[i], greaterThan(0));
        final center = Vector3(bounds[at], bounds[at + 1], bounds[at + 2]);
        for (int k = start; k < start + 96 * 12; k += 12) {
          final p = Vector3(
            vertices.getInt16(k, Endian.little) * .05,
            vertices.getInt16(k + 2, Endian.little) * .05,
            vertices.getInt16(k + 4, Endian.little) * .05,
          );
          if (center.distanceTo(p) > bounds[at + 3]) {
            fail('Proxy outside cluster $i');
          }
        }
      }
      expect(changed, greaterThan(300));
    },
  );

  test('street index only references normalized, finite road segments', () {
    final ground = asset('ground'),
        segments = Float32List.sublistView(asset('segments'));
    expect(ground.length, 4096 * 4096 * 4);
    expect(segments.length, 128 * 128 * 4);
    expect(asset('light').length, 2048 * 2048);
    expect(asset('surfaces').length, 2048 * 2048 * 4);
    final ids = <int>{};
    for (int k = 0; k < ground.length; k += 4) {
      if (ground[k] == 0) ids.add(ground[k + 1] * 256 + ground[k + 2]);
    }
    expect(ids, isNotEmpty);
    for (final id in ids) {
      final k = id * 8;
      expect(id, inInclusiveRange(1, segments.length ~/ 8 - 1));
      final x = segments[k + 2], z = segments[k + 3];
      expect(x * x + z * z, closeTo(1, .00001));
      expect(segments[k + 6], greaterThan(0));
      expect(segments[k + 7].abs(), greaterThanOrEqualTo(1));
    }
  });

  test(
    'traffic paths stay inside the streamed cluster bounds and clear buildings',
    () {
      final bounds = Float32List.sublistView(asset('bounds'));
      final heights = asset('roofs');
      final index = jsonDecode(
        File('assets/downtown/index.json').readAsStringSync(),
      );
      final count = (index['batch'] as int) * 3;
      final routes = <int>{};
      int current = -1;
      late ByteData page;
      for (int i = 0; i < bounds.length; i += 8) {
        final tile = bounds[i + 6].toInt() - 1;
        if (tile < 0) continue;
        if (tile != current) {
          current = tile;
          page = ByteData.sublistView(asset('$tile'));
        }
        final center = Vector3(bounds[i], bounds[i + 1], bounds[i + 2]);
        for (int j = 0; j < count; j++) {
          final k = (bounds[i + 7].toInt() + j) * 12;
          final path = page.getUint8(k + 6) >> 4;
          if (path == 0) continue;
          routes.add(path);
          final route = trafficMotion[path - 1];
          final pos = Vector3(
            page.getInt16(k, Endian.little) / 20,
            page.getInt16(k + 2, Endian.little) / 20,
            page.getInt16(k + 4, Endian.little) / 20,
          );
          final delta = Vector3(route.$1, 0, route.$2);
          if (center.distanceTo(pos) > bounds[i + 3] ||
              center.distanceTo(pos + delta) > bounds[i + 3]) {
            fail('Tile $tile culls path $path too early');
          }
          for (int step = 0; step <= 128; step++) {
            final x = (pos.x + delta.x * step / 128).floor(),
                z = (pos.z + delta.z * step / 128).floor();
            if (heights[(z + 1024) * 2048 + x + 1024] > 1) {
              fail('Path $path hits ($x, $z)');
            }
          }
        }
      }
      expect(
        routes,
        unorderedEquals(List.generate(trafficMotion.length, (i) => i + 1)),
      );
    },
  );
  test('survey aligns with CityGML and rejects truncated inputs', () {
    final (x, z) = survey.local(583352.6466784091, 4507366.360675876);
    expect(x, closeTo(0, .001));
    expect(z, closeTo(0, .001));
    // One thousand US survey feet east of the scene origin.
    final (eastX, eastZ) = survey.local(583657.33246533, 4507369.82975728);
    expect(eastX, closeTo(-87.48, .01));
    expect(eastZ, closeTo(-292.0, .01));
    final dir = Directory.systemTemp.createTempSync('downtown-las-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/short.las')..writeAsBytesSync([0]);
    expect(() => survey.accumulate(file, Uint8List(0)), throwsFormatException);
    expect(() => survey.coverGrid(Uint8List(0)), throwsFormatException);
  });

  test(
    'grass filter samples agree across edges and corners of adjacent patches',
    () {
      final masks = Uint16List.fromList([0xc3b9, 0x9101, 0x5341, 0x14e7]);
      for (int z = 0; z < 2; z++) {
        for (int x = 0; x < 2; x++) {
          final (top, bottom) = grassNeighborhood(masks, 2, x, z);
          final data = Float32List.fromList([
            top.toDouble(),
            bottom.toDouble(),
          ]);
          for (int j = 0; j < 6; j++) {
            for (int i = 0; i < 6; i++) {
              final u = x * 4 + i - 1, v = z * 4 + j - 1;
              final expected = u < 0 || u >= 8 || v < 0 || v >= 8
                  ? 0
                  : (masks[(v ~/ 4) * 2 + u ~/ 4] >> (v % 4 * 4 + u % 4)) & 1;
              expect((data[j ~/ 3].toInt() >> (j % 3 * 6 + i)) & 1, expected);
            }
          }
        }
      }
      expect(() => grassNeighborhood(masks, 3, 0, 0), throwsArgumentError);
    },
  );

  test('park roots respect surveyed vegetation, paths and terrain', () {
    final cover = asset('cover'), crowns = asset('crowns');
    expect(cover.length, 4096 * 3072);
    expect(crowns.length, 2048 * 1536);
    final streets = asset('ground'), roofs = asset('roofs');
    final land = DowntownTerrain(
      streets,
      roofs,
      Uint16List.sublistView(asset('elevation')),
    );
    final trees = Float32List.sublistView(asset('trees'));
    final field = downtownFoliage(land.atlas(), streets, roofs, trees);
    expect(field.multiBand, isTrue);
    expect(field.bands.length, 12);
    expect(field.bands[4], (strips: 480, vertices: 42));
    expect(field.bands[5], (strips: 1344, vertices: 8));
    expect(field.bands[6], (strips: 32768, vertices: 8));
    // Coarser versions of the same scaffold, shoots and leaves.
    expect(field.bands[7].strips, lessThan(field.bands[4].strips));
    expect(field.bands[8].strips, lessThan(field.bands[5].strips));
    expect(field.bands[9], (strips: 8192, vertices: 8));
    expect(field.bands[10], (strips: 2048, vertices: 4));
    expect(field.bands[11], (strips: 512, vertices: 4));
    expect(field.bands[0].strips, greaterThan(field.bands[1].strips));
    expect(field.bands[2].strips, greaterThan(field.bands[3].strips));
    int lawns = 0, clipped = 0, count = 0;
    final p = field.patches;
    for (int i = 0; i < p.length; i += 8) {
      final x = p[i], z = p[i + 2];
      if (p[i + 4] > 0) {
        if (trees[4 * count] != x ||
            trees[4 * count + 1] != z ||
            trees[4 * count + 2] != p[i + 4]) {
          fail('Tree anchor does not match the mesh at $x, $z');
        }
        // A census trunk can be two metres from the chosen crown centre.
        final k = (z.floor() + 1024) * 2048 + x.floor() + 1024;
        int support = 0;
        for (int dz = -3; dz <= 3; dz++) {
          for (int dx = -3; dx <= 3; dx++) {
            if (crowns[k + dz * 2048 + dx] > 0) support++;
          }
        }
        if (support < 5) fail('No measured canopy near $x, $z');
        count++;
        continue;
      }
      lawns++;
      final mask = p[i + 5].toInt();
      if (mask != 65535) clipped++;
      for (int j = 0; j < 16; j++) {
        if ((mask & (1 << j)) == 0) continue;
        final u = (x.toInt() + 1023) * 2 + j % 4,
            v = (z.toInt() + 1023) * 2 + j ~/ 4;
        final k = (v * 4096 + u) * 4;
        final rgb = (streets[k] << 16) | (streets[k + 1] << 8) | streets[k + 2];
        final category = cover[v * 4096 + u];
        if ((category != 1 && category != 2) ||
            (rgb != 0x475432 && rgb != 0x526239) ||
            roofs[(v ~/ 2) * 2048 + u ~/ 2] != 0 ||
            v * .5 - 1024 + .5 > bank(u * .5 - 1024)) {
          fail('Invalid blade root at $u, $v');
        }
      }
    }
    expect(count, trees.length ~/ 4);
    expect(lawns, greaterThan(1000));
    expect(clipped, greaterThan(100));
    var lowest = double.infinity;
    for (int i = 7 * 60; i <= 13 * 60; i++) {
      final eye = downtownCamera(i / 60).eye;
      final floor = land.component.heightAt(eye.x, eye.z);
      if (floor == null) continue;
      final clearance = eye.y - floor;
      if (clearance < lowest) lowest = clearance;
      for (int j = 0; j < trees.length; j += 4) {
        final dx = eye.x - trees[j], dz = eye.z - trees[j + 1];
        if (dx * dx + dz * dz < 4) fail('Camera brushes a trunk at $eye');
      }
    }
    expect(lowest, inInclusiveRange(.85, 1.3));
    expect(downtownCamera(8, park: false).eye, Vector3(208, 45, 324));
  });

  test(
    'a tall tree keeps its leaves while the camera passes its trunk',
    () async {
      const w = 480, h = 270;
      final city = await Downtown.load(backend, width: w, height: h);
      addTearDown(city.dispose);
      final target = backend.context.createTexture(.devicePrivate, w, h);
      addTearDown(() => backend.host.releaseTexture(target));
      await city.warmUp(target, downtownCamera(9.25));
      final pixels = await backend.readTextureAsync(target);
      // The crown fills the top of the frame. Its center is far above the eye.
      var leaves = 0, total = 0;
      for (var y = 0; y < h ~/ 4; y++) {
        for (var x = w ~/ 4; x < w * 3 ~/ 4; x++, total++) {
          final i = 4 * (y * w + x);
          final g = pixels[i + 1];
          if (g > pixels[i] + 8 && g > pixels[i + 2] + 20) leaves++;
        }
      }
      expect(leaves / total, greaterThan(.32));
    },
  );

  test('the complete flight clears the roof field', () {
    final heights = gzip.decode(
      File('assets/downtown/roofs.bin.gz').readAsBytesSync(),
    );
    expect(heights.length, 2048 * 2048);
    for (int frame = 0; frame < 60 * flightSeconds; frame++) {
      final eye = downtownCamera(frame / 60).eye;
      expect(eye.y, greaterThan(2));
      for (int dx = -5; dx <= 5; dx++) {
        for (int dz = -5; dz <= 5; dz++) {
          final i =
              (1024 + eye.z.floor() + dz) * 2048 + 1024 + eye.x.floor() + dx;
          if (heights[i] != 0 && heights[i] * 2 + 4 >= eye.y) {
            fail('Obstacle near $eye at frame $frame');
          }
        }
      }
    }
  });

  // One coarse and one fine cluster per tile. The orthographic test
  // frustum covers both so that only LOD selection affects the visible IDs.
  MetalMeshletPages pages({
    int offset = 0,
    MetalMeshletLod? lod,
    bool pinDetail = false,
    required Future<Uint8List> Function(int) read,
  }) => MetalMeshletPages(
    pinDetail: pinDetail,
    lod: lod,
    bounds: Float32List.fromList([
      0,
      0,
      0,
      1,
      0,
      0,
      -1,
      0,
      0,
      0,
      0,
      1,
      0,
      0,
      1,
      offset.toDouble(),
      0,
      0,
      0,
      1,
      600,
      0,
      -2,
      3,
      0,
      0,
      0,
      1,
      600,
      0,
      2,
      0,
    ]),
    base: Uint8List(72),
    pageSizes: [36, 36],
    triangles: 1,
    capacity: 1,
    readPage: read,
  );
  test(
    'GPU selects each LOD group independently and keeps both while fading',
    () async {
      final weights = Float32List.fromList([0, 1]);
      final data = pages(
        pinDetail: true,
        read: (id) async => Uint8List(36),
        lod: MetalMeshletLod(
          groups: Uint32List.fromList([1, 1, 2, 2]),
          count: 2,
          coverage: (_) => weights,
        ),
      );
      final renderer = MetalMeshletRenderer(
        backend,
        data.scene,
        width: 32,
        height: 32,
        pages: data,
      );
      addTearDown(renderer.dispose);
      final target = backend.context.createTexture(.devicePrivate, 32, 32);
      addTearDown(() => backend.host.releaseTexture(target));
      Future<void> check(List<int> ids) => renderer.draw(
        target,
        MeshletCamera(
          viewProjection: Matrix4.identity(),
          eye: Vector3.zero(),
          seconds: 0,
        ),
        inspect: (groups) => expect(groups.single, unorderedEquals(ids)),
      );
      await check([0, 3]);
      weights[0] = .5;
      await check([0, 1, 3]);
      weights.setAll(0, [1, 0]);
      await check([1, 2]);
    },
  );

  test(
    'hysteresis holds coverage under jitter and releases outside the band',
    () {
      double at(double last, double ratio) =>
          stableCoverage(last, ratio, .09, .025);
      final half = at(-1, 1);
      expect(half, closeTo(.5, .0001));
      expect(at(half, 1.02), half);
      expect(at(half, .98), half);
      expect(at(half, 1.16), 1);
      expect(at(half, .84), 0);
      expect(at(half, double.infinity), 1);
    },
  );

  test(
    'GPU sphere selection bypasses Dart and reacts to a moving camera',
    () async {
      final data = pages(
        pinDetail: true,
        read: (_) async => Uint8List(36),
        lod: MetalMeshletLod(
          groups: Uint32List.fromList([1, 1, 2, 2]),
          count: 2,
          coverage: (_) => throw StateError('Unexpected CPU selection'),
          gpu: MetalScreenLod(
            spheres: Float32List.fromList([0, 0, 0, 1, 0, 0, 0, 4]),
            threshold: .1,
            blend: .09,
            hysteresis: .025,
          ),
        ),
      );
      final renderer = MetalMeshletRenderer(
        backend,
        data.scene,
        width: 32,
        height: 32,
        pages: data,
      );
      addTearDown(renderer.dispose);
      final target = backend.context.createTexture(.devicePrivate, 32, 32);
      addTearDown(() => backend.host.releaseTexture(target));
      Future<void> check(double distance, List<int> ids) => renderer.draw(
        target,
        MeshletCamera(
          viewProjection: Matrix4.identity(),
          eye: Vector3(0, 0, distance),
          seconds: 0,
        ),
        inspect: (groups) => expect(groups.single, unorderedEquals(ids)),
      );
      await check(20, [0, 3]);
      await check(10, [0, 1, 3]);
      await check(1, [1, 3]);
      await check(80, [0, 2]);
    },
  );

  test(
    'current-frame Hi-Z only culls behind opaque buildings at odd target sizes',
    () async {
      Uint8List triangle(int size, int z, int tag) {
        final bytes = ByteData(36);
        for (final (i, (x, y)) in [
          (-size, -size),
          (size, -size),
          (0, size),
        ].indexed) {
          bytes
            ..setInt16(12 * i, x, Endian.little)
            ..setInt16(12 * i + 2, y, Endian.little)
            ..setInt16(12 * i + 4, z, Endian.little)
            ..setUint16(12 * i + 6, tag, Endian.little);
        }
        return bytes.buffer.asUint8List();
      }

      for (final tag in [1, 8]) {
        final data = MetalMeshletPages(
          bounds: Float32List.fromList([
            0,
            0,
            0,
            2,
            0,
            0,
            -1,
            0,
            0,
            0,
            -.5,
            1.5,
            0,
            0,
            1,
            0,
            0,
            0,
            .5,
            .08,
            0,
            0,
            1,
            3,
          ]),
          base: Uint8List(36),
          pageSizes: [72],
          pinDetail: true,
          triangles: 1,
          readPage: (_) async => Uint8List.fromList([
            ...triangle(20, -10, tag),
            ...triangle(1, 10, 1),
          ]),
        );
        final renderer = MetalMeshletRenderer(
          backend,
          data.scene,
          width: 197,
          height: 117,
          pages: data,
          hiZ: true,
        );
        addTearDown(renderer.dispose);
        final target = backend.context.createTexture(.devicePrivate, 197, 117);
        addTearDown(() => backend.host.releaseTexture(target));
        for (final z in [1.0, -1.0, 1.0]) {
          await renderer.draw(
            target,
            MeshletCamera(
              viewProjection: Matrix4.diagonal3Values(1, 1, z),
              eye: Vector3.zero(),
              seconds: 0,
            ),
            inspect: (groups) => expect(
              groups.single,
              unorderedEquals(z > 0 && tag == 1 ? [1] : [1, 2]),
            ),
          );
        }
      }
    },
  );

  test('rejects clusters extending past the page', () {
    expect(
      () => pages(offset: 3, read: (id) async => Uint8List(36)),
      throwsArgumentError,
    );
  });

  test(
    'pinned detail uses fixed offsets and never switches to coarse geometry',
    () async {
      final reads = <int>[];
      final data = pages(
        pinDetail: true,
        read: (id) async {
          reads.add(id);
          return Uint8List(36);
        },
      );
      final renderer = MetalMeshletRenderer(
        backend,
        data.scene,
        width: 32,
        height: 32,
        pages: data,
      );
      addTearDown(renderer.dispose);
      final target = backend.context.createTexture(.devicePrivate, 32, 32);
      addTearDown(() => backend.host.releaseTexture(target));
      for (final x in [0.0, 1300.0, 0.0]) {
        await renderer.draw(
          target,
          MeshletCamera(
            viewProjection: Matrix4.identity(),
            eye: Vector3(x, 0, 1),
            seconds: 0,
          ),
          inspect: (groups) => expect(groups.single, unorderedEquals([1, 3])),
        );
      }
      expect(reads, [0, 1]);
      expect(renderer.pageEvictions, 0);
    },
  );

  test(
    'GPU requests change LOD, evict and fall back on missing geometry',
    () async {
      final requests = <int>[];
      final data = pages(
        read: (id) async {
          requests.add(id);
          return Uint8List(requests.length == 3 ? 0 : 36);
        },
      );
      final renderer = MetalMeshletRenderer(
        backend,
        data.scene,
        width: 32,
        height: 32,
        pages: data,
      );
      addTearDown(renderer.dispose);
      final target = backend.context.createTexture(.devicePrivate, 32, 32);
      addTearDown(() => backend.host.releaseTexture(target));
      Future<void> check(double x, List<int> ids) async {
        await renderer.draw(
          target,
          MeshletCamera(
            viewProjection: Matrix4.identity(),
            eye: Vector3(x, 0, 1),
            seconds: 0,
          ),
          inspect: (groups) => expect(groups.single, unorderedEquals(ids)),
        );
        await renderer.waitForPages();
      }

      await check(0, [0, 2]);
      await check(0, [0, 2]);
      await check(0, [1, 2]);
      await check(600, [1, 2]);
      await check(600, [0, 2]);
      await check(600, [0, 3]);
      expect(renderer.residentPages, 1);
      expect(renderer.pageEvictions, 1);
      expect(renderer.pageUploads, 2);
      await check(0, [0, 3]);
      await check(0, [0, 2]);
      await check(0, [0, 2]);
      expect(requests, [0, 1, 0]);
      expect(renderer.residentPages, 0);
    },
  );
}
