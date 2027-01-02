@TestOn('mac-os')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_formats_groom/groom.dart';
import 'package:scene_metal/scene_metal.dart';
import 'package:test/test.dart';
import 'package:vector_math/vector_math.dart' show Matrix4, Vector3, Vector4;

import '../bin/downtown.dart' show flightSeconds;
import '../bin/park.dart';
import '../bin/park_grass.dart';
import '../bin/park_puppy.dart';
import '../bin/park_puppy_rig.dart';
import '../bin/park_skin.dart';

void main() {
  late final backend = installMetal(
    root: Directory.current,
    engine: Directory('../../packages/scene_3d'),
    optimizations: MetalOptimization.values,
  );
  late final ParkPuppy dog;
  setUpAll(() async => dog = await ParkPuppy.load(backend));

  test(
    'the two lawn fields meet at the seam and keep the original draw budget',
    () {
      final near = parkGrass['nearGrass']!;
      final far = parkGrass['farGrass']!;
      expect(far.roots.z + far.roots.depth, near.roots.z);
      expect(
        far.roots.firstSeed,
        greaterThanOrEqualTo(near.roots.firstSeed + near.count),
      );
      expect((near.count, near.verticesPerStrip), (201600, 10));
      expect((far.count, far.verticesPerStrip), (115200, 6));
      expect(far.rootRadius, greaterThan(near.rootRadius));
    },
  );

  test('the camera loops continuously above the lawn', () {
    for (var i = 0; i < flightSeconds; i++) {
      final camera = parkCamera(i.toDouble());
      final next = parkCamera(i + flightSeconds.toDouble());
      expect(camera.lawn[17], inInclusiveRange(.18, .6));
      expect(
        camera.city.viewProjection.storage,
        orderedEquals(next.city.viewProjection.storage),
      );
      expect(camera.lawn.every((e) => e.isFinite), isTrue);
    }
  });

  test('the coat round-trips and matches the mesh it was made for', () {
    final bytes = File('assets/puppy.groom.json').readAsBytesSync();
    final coat = readGroom(bytes);
    expect(
      jsonDecode(utf8.decode(writeGroom(coat))),
      jsonDecode(utf8.decode(bytes)),
    );
    expect(coat.regions.length, 23);
    expect(coat.count, 82944);
    expect(coat.topology, dog.skin.topology);
    expect(coat.regions.expand((r) => r.guides).length, 48);
    expect(coat.regions.fold<int>(0, (n, r) => n + r.undercoatLayers), 5);
    expect(coat.rootAt(0).region.surface, 'back');
    expect(coat.rootAt(coat.count - 1).region.surface, 'bridge');
    // Every region exists on the mesh. Only the mouth has no fur.
    expect(
      {for (final r in coat.regions) r.surface, 'mouth'},
      {for (final id in dog.skin.regions) puppyRegionNames[id]},
    );
  });

  test('a coat for another mesh or an unknown surface is rejected', () {
    final text = File('assets/puppy.groom.json').readAsStringSync();
    final guide = RegExp(r'"triangle":\s*\[\d+, \d+, \d+\]');
    for (final stale in [
      text.replaceFirst(dog.skin.topology, 'another-layout'),
      text.replaceFirst('"back"', '"mane"'),
      text.replaceFirst('"back"', '"mouth"'),
      text.replaceFirst(guide, '"triangle": [0, 1, ${dog.vertexCount - 1}]'),
    ]) {
      expect(stale, isNot(text));
      expect(
        () => bindPuppyCoat(
          dog.skin,
          readGroom(utf8.encode(stale)),
          head: Vector3.zero(),
          collar: Vector3.zero(),
        ),
        throwsFormatException,
      );
    }
  });

  test('the skin is one closed surface', () {
    final triangles = dog.skin.triangles;
    final edges = <(int, int)>{};
    final next = List.generate(dog.vertexCount, (_) => <int>[]);
    for (final (a, b, c) in triangles) {
      for (final (i, j) in [(a, b), (b, c), (c, a)]) {
        expect(edges.add((i, j)), isTrue, reason: 'edge $i-$j is used twice');
        next[i].add(j);
      }
    }
    expect(edges.every((e) => edges.contains((e.$2, e.$1))), isTrue);
    final seen = {0}, queue = [0];
    while (queue.isNotEmpty) {
      queue.addAll(next[queue.removeLast()].where(seen.add));
    }
    expect(seen.length, dog.vertexCount);
    // No holes through the body either, such as fused legs or a pierced cheek.
    expect(dog.vertexCount - triangles.length ~/ 2, 2);
  });

  test('the packed skin and hair roots are valid', () {
    final data = dog.bindings();
    final words = Uint32List.sublistView(data);
    final floats = Float32List.sublistView(data);
    final bytes = Uint8List.sublistView(data);
    final vertices = dog.vertexCount, coat = dog.groom;
    final first = 16 * vertices + 3 * dog.triangleCount;
    expect(words.length, first + 24 * (coat.count + whiskerCount));
    final joints = (dog.constants(parkCamera(0).lawn).length - 48) ~/ 12;
    expect(joints, 27);
    for (var i = 0; i < vertices; i++) {
      final influences = bytes.sublist(64 * i + 48, 64 * i + 56);
      if (influences.skip(4).fold<int>(0, (a, b) => a + b) != 255 ||
          influences.take(4).any((joint) => joint >= joints) ||
          !floats.sublist(16 * i, 16 * i + 12).every((e) => e.isFinite)) {
        fail('Invalid skin at vertex $i: $influences');
      }
    }

    final faces = dog.skin.triangles.toSet();
    final softLayers = [
      for (final r in coat.regions)
        for (var j = 0; j < r.layers; j++) j < r.undercoatLayers,
    ];
    final perLayer = coat.profile.roots.count;
    for (var i = 0; i < coat.count + whiskerCount; i++) {
      final j = first + 24 * i, clump = words[j + 3];
      final u = floats[j + 4], v = floats[j + 5];
      final soft = i < coat.count && softLayers[i ~/ perLayer];
      if (!faces.contains((words[j], words[j + 1], words[j + 2])) ||
          clump & 0x7fffffff >= vertices ||
          clump >> 31 != (soft ? 1 : 0) ||
          u < 0 ||
          v < 0 ||
          u + v > 1 + 1e-6 ||
          !floats.sublist(j + 4, j + 24).every((e) => e.isFinite) ||
          (i < coat.count && floats[j + 18] <= 0)) {
        fail('Invalid record for root $i');
      }
    }
  });

  test('puppy stays in view, rests and closes its loop', () {
    expect(puppyPose(0), puppyPose(flightSeconds.toDouble()));
    expect(puppyPose(-.25), puppyPose(flightSeconds - .25));
    final a = puppyPose(.2), b = puppyPose(1.4);
    expect((a.x, a.z, a.stride), (b.x, b.z, b.stride));
    expect(b.run, 0);
    expect(b.attention, 1);
    var previous = puppyPose(0);
    for (var i = 0; i <= flightSeconds * 30; i++) {
      final time = i / 30;
      final dog = puppyPose(time);
      final camera = parkCamera(time);
      final vp = Matrix4.fromFloat32List(
        Float32List.sublistView(camera.lawn, 0, 16),
      );
      for (final offset in [-.38, .38]) {
        final clip = vp.transform(
          Vector4(
            dog.x + math.sin(dog.yaw) * offset,
            .32,
            dog.z + math.cos(dog.yaw) * offset,
            1,
          ),
        );
        expect(clip.w, greaterThan(0));
        expect((clip.x / clip.w).abs(), lessThan(.9), reason: 'time $time');
      }
      expect(
        math.cos(dog.yaw - previous.yaw),
        greaterThan(.9),
        reason: 'time $time',
      );
      expect(dog.run, inInclusiveRange(0, 1));
      previous = dog;
    }
  });

  test('the skeleton closes its loop', () {
    final start = dog.constants(parkCamera(0).lawn);
    final end = dog.constants(parkCamera(flightSeconds.toDouble()).lawn);
    expect(start, orderedEquals(end));
    final before = dog.constants(parkCamera(flightSeconds - .0001).lawn);
    for (var i = 48; i < start.length; i++) {
      expect(before[i], closeTo(start[i], .002));
    }
  });

  test('running paws stay planted through each ground contact', () {
    final block = Float32List(48);
    final planted = List<math.Point<double>?>.filled(4, null);
    final counts = List<int>.filled(4, 0);
    // The puppy rests at 0 s with bent legs of their natural length.
    final bind = List<double?>.filled(4, null);
    var longest = 1.0;
    for (var i = 0; i < flightSeconds * 60; i++) {
      writePuppyPose(block, i / 60);
      dog.pose(block);
      for (var leg = 0; leg < 4; leg++) {
        final k = 32 + 4 * leg;
        final name = '${leg < 2 ? 'Front' : 'Hind'}.${leg.isOdd ? 'R' : 'L'}';
        final [hip, knee, paw] = [
          for (final part in ['Upper', 'Lower', 'Paw'])
            dog.joint('$part$name').globalTransform.getTranslation(),
        ];
        // The bones stretch a little to reach the farthest footprints.
        final length = hip.distanceTo(knee) + knee.distanceTo(paw);
        bind[leg] ??= length;
        longest = math.max(longest, length / bind[leg]!);
        if (block[27] == 0) {
          final target = dog.root.globalTransform.transform3(
            Vector3(block[k], block[k + 1], block[k + 2]),
          );
          expect(paw.distanceTo(target), lessThan(.0001));
        }
        // Only the stance phase at full speed, outside a jump.
        if (block[24] != 1 || block[27] > 0 || block[k + 1] > .041001) {
          planted[leg] = null;
          continue;
        }
        final point = math.Point(paw.x, paw.z);
        if (planted[leg] case final previous?) {
          expect(point.distanceTo(previous), lessThan(.0001));
          counts[leg]++;
        } else {
          planted[leg] = point;
        }
      }
    }
    expect(counts, everyElement(greaterThan(100)));
    expect(longest, lessThan(1.31));
    expect(parkCamera(1.2).lawn[28], 1); // Play bow
    expect(parkCamera(12.9).lawn[29], 1); // Sniff
    expect(parkCamera(6.67).lawn[27], 1); // Leap
    expect(parkCamera(6.67, puppy: false).lawn.skip(20), everyElement(0));
  });

  test(
    'the moving coat renders in front of the lawn and can be disabled',
    () async {
      const w = 384, h = 216;
      final target = backend.context.createTexture(.devicePrivate, w, h);
      final sky = backend.context.createTexture(.devicePrivate, 1, 1)
        ..overwrite(ByteData(4)..setUint32(0, 0x709bd0ff));
      addTearDown(() {
        backend.host.releaseTexture(target);
        backend.host.releaseTexture(sky);
      });
      final empty = await meadow(backend, w, h);
      addTearDown(empty.dispose);
      final park = await meadow(backend, w, h, puppy: dog);
      addTearDown(park.dispose);
      final constants = parkCamera(0).lawn;
      Future<Uint8List> render(MetalStrandLayer layer) async {
        await layer.draw(
          target,
          sky,
          layer == park ? dog.constants(constants) : constants,
        );
        return backend.readTextureAsync(target);
      }

      final lawn = await render(empty);
      final resting = await render(park);
      // Keep the eye, wind and foliage fixed while advancing only the dog.
      constants.setAll(20, parkCamera(2.4).lawn.skip(20));
      final running = await render(park);
      int changed(Uint8List a, Uint8List b) {
        var pixels = 0;
        for (var i = 0; i < a.length; i += 4) {
          if ((a[i] - b[i]).abs() > 25) pixels++;
        }
        return pixels;
      }

      expect(changed(resting, lawn), greaterThan(w * h * .02));
      expect(changed(resting, running), greaterThan(w * h * .03));
      expect(changed(lawn, await render(empty)), 0);
    },
  );

  test('the meadow and canopy move repeatably under a fixed camera', () async {
    const w = 384, h = 216;
    final grass = await meadow(backend, w, h);
    addTearDown(grass.dispose);
    final target = backend.context.createTexture(.devicePrivate, w, h);
    final sky = backend.context.createTexture(.devicePrivate, 1, 1)
      ..overwrite(ByteData(4)..setUint32(0, 0x709bd0ff));
    addTearDown(() {
      backend.host.releaseTexture(target);
      backend.host.releaseTexture(sky);
    });
    final constants = parkCamera(0).lawn;
    Future<Uint8List> frame(double t) async {
      constants[19] = t;
      await grass.draw(target, sky, constants);
      return backend.readTextureAsync(target);
    }

    final before = await frame(0);
    final after = await frame(.8);
    var green = 0, moved = 0;
    for (int i = w * h * 3; i < w * h * 4; i += 4) {
      if (before[i + 1] > before[i] + 10 &&
          before[i + 1] > before[i + 2] + 10) {
        green++;
      }
      if ((before[i + 1] - after[i + 1]).abs() > 6) moved++;
    }
    expect(green, greaterThan(w * h * .15));
    expect(moved, greaterThan(w * h * .04));
    // At the start of the loop the crown frames the upper left. Check
    // movement separately so the much larger lawn cannot mask a static tree.
    var fluttering = 0;
    for (var y = 0; y < h ~/ 4; y++) {
      for (var x = 0; x < w ~/ 3; x++) {
        final g = 4 * (y * w + x) + 1;
        if ((before[g] - after[g]).abs() > 6) fluttering++;
      }
    }
    expect(fluttering, greaterThan(w * h * .005));

    // A leaf crosses the otherwise static blue sky beyond the crown.
    var drifting = 0;
    for (var y = 0; y < h * .41; y++) {
      for (var x = (w * .41).ceil(); x < w; x++) {
        final r = 4 * (y * w + x);
        if ((before[r] - after[r]).abs() > 25) drifting++;
      }
    }
    expect(drifting, greaterThan(0));

    // The overlay should stay sharp and bypass the photographic effects.
    final panel = backend.context.createTexture(.devicePrivate, 1, 1)
      ..overwrite(ByteData(4)..setUint32(0, 0xff0000ff));
    addTearDown(() => backend.host.releaseTexture(panel));
    await grass.draw(target, sky, constants, overlay: panel);
    final overlaid = await backend.readTextureAsync(target);
    final pixel = (w * 15 + (w * .9).round()) * 4;
    expect(overlaid.sublist(pixel, pixel + 4), [255, 0, 0, 255]);

    // A multisample resolve may round a channel up or down by one.
    final repeated = await frame(0);
    var difference = 0;
    for (int i = 0; i < before.length; i++) {
      difference += (before[i] - repeated[i]).abs();
    }
    expect(difference / before.length, lessThan(.01));
  });
}
