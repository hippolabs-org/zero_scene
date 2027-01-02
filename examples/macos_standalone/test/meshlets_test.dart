@TestOn('mac-os')
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:scene_metal/scene_metal.dart';
import 'package:test/test.dart';
import 'package:vector_math/vector_math.dart';
import 'package:zero_scene_renderer/zero_scene_renderer.dart';

void main() {
  late MetalBackend backend;
  late MeshletScene scene;
  setUpAll(() {
    backend = installMetal(
      root: Directory.current,
      engine: Directory('../../packages/scene_3d'),
      optimizations: MetalOptimization.values,
    );
    scene = MeshletScene(
      geometry: MeshletGeometry(
        positions: Float32List.fromList([
          -.8,
          -.4,
          0,
          -.2,
          -.4,
          0,
          -.5,
          .4,
          0,
          1.8,
          -.4,
          0,
          2.4,
          -.4,
          0,
          2.1,
          .4,
          0,
        ]),
        indices: Uint32List.fromList([0, 1, 2, 3, 4, 5]),
        maxTriangles: 1,
      ),
      instances: Float32List.fromList([
        for (var i = 0; i < 67; i++) ...[
          i == 0
              ? 0
              : i == 66
              ? -1.6
              : 20,
          0,
          0,
          1,
          1,
          0,
          i == 0 ? 0 : 1,
          .2,
        ],
      ]),
      materials: Float32List.fromList([1, 0, 0, 1, 0, 1, 0, 1]),
    );
  });
  MeshletCamera camera(double seconds, {double x = 0}) => MeshletCamera(
    viewProjection: Matrix4.translationValues(x, 0, 0),
    eye: Vector3(0, 0, 3),
    seconds: seconds,
  );
  MetalMeshletRenderer create({bool direct = false}) {
    final r = MetalMeshletRenderer(
      backend,
      scene,
      width: 128,
      height: 96,
      direct: direct,
    );
    addTearDown(r.dispose);
    return r;
  }

  test(
    'partial workgroups compact separate IDs and match unculled indexed pixels',
    () async {
      final r = create(), control = create(direct: true);
      expect(backend.host.capabilities.compute, isTrue);
      expect(r.passes, [
        'transform',
        'cull and compact',
        'encode ICB',
        'meshlets',
      ]);
      expect(control.passes, ['transform', 'direct']);
      final texture = backend.context.createTexture(.devicePrivate, 128, 96);
      addTearDown(() => backend.host.releaseTexture(texture));
      for (final seconds in [0.0, 1.0, 4.0]) {
        late List<Uint32List> ids;
        final timed = backend.timeGpuWork(
          () => r.draw(texture, camera(seconds), inspect: (list) => ids = list),
        );
        await timed.result;
        expect(
          timed.timing.metrics['uploadBytes'],
          MetalMeshletRenderer.frameBytes,
        );
        expect(timed.timing.submissionCount, 1);
        expect(ids, [
          [0],
          [66],
        ]);
        final bytes = await backend.readTextureAsync(texture);
        expect(bytes[(48 * 128 + 32) * 4], greaterThan(30));
        expect(bytes[(48 * 128 + 96) * 4 + 1], greaterThan(30));
        await control.draw(texture, camera(seconds));
        expect(await backend.readTextureAsync(texture), bytes);
      }
      await r.draw(
        texture,
        camera(0, x: 100),
        inspect: (ids) => expect(ids, [[], []]),
      );
      final empty = await backend.readTextureAsync(texture);
      expect(Uint32List.sublistView(empty).toSet(), hasLength(1));
    },
  );
  test('reflection keeps objects outside the main camera frustum', () async {
    final target = backend.context.createTexture(.devicePrivate, 128, 96);
    addTearDown(() => backend.host.releaseTexture(target));
    // The part sits at y=2 and the camera sees y=-3..-1.
    final positive = MeshletScene(
      geometry: scene.geometry,
      instances: Float32List.fromList([0, 2, 0, 1, 1, 0, 0, 0]),
      materials: scene.materials,
    );
    final below = MeshletCamera(
      viewProjection: Matrix4.translationValues(0, 2, 0),
      eye: Vector3(0, -2, 3),
      seconds: 0,
    );
    for (final mirror in [false, true]) {
      final r = MetalMeshletRenderer(
        backend,
        positive,
        width: 128,
        height: 96,
        planarReflection: mirror,
      );
      addTearDown(r.dispose);
      expect(r.passes.contains('planar reflection'), mirror);
      await r.draw(
        target,
        below,
        inspect: (ids) => expect(ids, [
          if (mirror) [0] else [],
          [],
        ]),
      );
    }
  });

  test('bound in-flight scratch and reject reuse until completion', () async {
    final renderer = create();
    final targets = List.generate(
      3,
      (_) => backend.context.createTexture(.devicePrivate, 128, 96),
    );
    addTearDown(() => targets.forEach(backend.host.releaseTexture));
    final jobs = [
      for (final (i, color) in targets.indexed)
        renderer.draw(
          color,
          camera(0, x: i == 1 ? 100 : 0),
          inspect: (ids) => expect(ids.first, i == 1 ? [] : [0]),
        ),
    ];
    expect(renderer.dispose, throwsStateError);
    await expectLater(
      renderer.draw(targets.first, camera(1)),
      throwsStateError,
    );
    await Future.wait(jobs);
    renderer.dispose();
    await expectLater(
      renderer.draw(targets.first, camera(1)),
      throwsStateError,
    );
  });
}
