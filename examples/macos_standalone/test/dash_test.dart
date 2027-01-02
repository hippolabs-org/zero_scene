@TestOn('mac-os')
library;

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_3d/scene.dart' show Node;
import 'package:scene_character/scene_character.dart';
import 'package:scene_metal/scene_metal.dart';
import 'package:test/test.dart';
import 'package:vector_math/vector_math.dart';

import '../bin/downtown.dart' show flightSeconds;
import '../bin/park.dart';
import '../bin/park_dash.dart';

Vector3 _position(Node node) => node.globalTransform.getTranslation();

double _slide(Vector3 a, Vector3 b) =>
    math.sqrt(math.pow(a.x - b.x, 2) + math.pow(a.z - b.z, 2));

void main() {
  late final MetalBackend backend;
  late final ParkDash dash;

  setUpAll(() async {
    backend = installMetal(
      root: Directory.current,
      engine: Directory('../../packages/scene_3d'),
      optimizations: MetalOptimization.values,
    );
    dash = await ParkDash.load(backend);
  });

  test('walk and run get their speeds from the clips', () {
    final [walk, run] = dash.gaits;
    expect(walk.speed * dashScale, inInclusiveRange(.8, 1.1));
    expect(run.speed * dashScale, inInclusiveRange(1.8, 2.5));
  });

  test('the route closes its loop and stays in view', () {
    final start = dashRoute(0), end = dashRoute(flightSeconds - 1e-4);
    expect(end.x, closeTo(start.x, 1e-3));
    expect(end.z, closeTo(start.z, 1e-3));
    for (var i = 0; i < flightSeconds * 30; i++) {
      final at = dashRoute(i / 30);
      final vp = Matrix4.fromFloat32List(
        Float32List.sublistView(parkCamera(i / 30, puppy: false).lawn, 0, 16),
      );
      final clip = vp.transform(
        Vector4(at.x, parkGround(at.x, at.z) + .3, at.z, 1),
      );
      expect(clip.w, greaterThan(0));
      expect((clip.x / clip.w).abs(), lessThan(.9), reason: 'time ${i / 30}');
    }
  });

  test('standing feet hold their place on the mounds', () async {
    // The same clips and speeds without foot placement, for comparison.
    final plain = await ParkDash.load(backend);
    final model = plain.root.children.single;
    final blend = GaitBlend(
      model,
      idle: model.findAnimationByName('Idle')!,
      gaits: plain.gaits,
    );
    final slides = <double>[], plainSlides = <double>[];
    final body = dash.root.getChildByName('Body')!;
    final plainBody = plain.root.getChildByName('Body')!;
    List<(bool, Vector3, Vector3)>? before;
    const hz = 120;
    for (var i = 0; i <= flightSeconds * hz; i++) {
      final seconds = i / hz;
      dash.advance(seconds);
      plain.root.localTransform = dash.root.localTransform.clone();
      blend.update(i == 0 ? 0 : 1 / hz, dashRoute(seconds).speed / dashScale);
      expect(
        (_position(body).y - _position(plainBody).y).abs(),
        lessThan(.045),
        reason: 'body at $seconds',
      );
      final now = [
        for (final (j, leg) in dash.legs.indexed)
          (leg.planted, _position(leg.toe), _position(plain.legs[j].toe)),
      ];
      for (final (j, (planted, toe, plainToe)) in now.indexed) {
        // The toe joint sits 12 mm above the sole.
        final height = toe.y - parkGround(toe.x, toe.z);
        expect(height, greaterThan(.006), reason: 'foot $j at $seconds');
        if (!planted) continue;
        expect(height, lessThan(.03), reason: 'foot $j at $seconds');
        if (before?[j] case (true, final last, final plainLast)?) {
          slides.add(_slide(toe, last) * hz);
          plainSlides.add(_slide(plainToe, plainLast) * hz);
        }
      }
      before = now;
    }
    expect(slides.length, greaterThan(flightSeconds * hz * .5));
    double p95(List<double> v) => (v..sort())[(v.length * .95).floor()];
    expect(p95(slides), lessThan(.04));
    expect(p95(plainSlides), greaterThan(.2));
  });

  test('jumping to a time gives a settled, repeatable pose', () {
    dash.advance(24);
    final park = Float32List(48);
    final pose = dash.constants(park);
    expect(pose.length, 48 + 12 * 35);
    expect(pose.every((v) => v.isFinite), isTrue);
    expect(dash.legs.every((leg) => leg.planted), isTrue);
    dash.advance(3);
    expect(dash.constants(park), isNot(pose));
    dash.advance(24);
    expect(dash.constants(park), pose);
  });

  test('Dash renders with its own colours and moves with its pose', () async {
    const w = 384, h = 216;
    final target = backend.context.createTexture(.devicePrivate, w, h);
    final sky = backend.context.createTexture(.devicePrivate, 1, 1)
      ..overwrite(ByteData(4)..setUint32(0, 0x709bd0ff));
    final layer = await meadow(backend, w, h, dash: dash);
    addTearDown(() {
      layer.dispose();
      backend.host.releaseTexture(target);
      backend.host.releaseTexture(sky);
    });
    final camera = parkCamera(24, puppy: false).lawn;
    Future<Uint8List> render(double seconds) async {
      dash.advance(seconds);
      // Keep the camera and wind fixed, so only Dash changes.
      await layer.draw(target, sky, dash.constants(camera));
      return backend.readTextureAsync(target);
    }

    final standing = await render(24);
    var purple = 0;
    for (var i = 0; i < standing.length; i += 4) {
      // Dash's shaded side. Neither the sky nor the plants have this hue.
      if (standing[i + 2] > 110 && standing[i + 2] > 1.5 * standing[i + 1]) {
        purple++;
      }
    }
    expect(purple, greaterThan(w * h * .01));
    final running = await render(29.5);
    var changed = 0;
    for (var i = 0; i < standing.length; i += 4) {
      if ((standing[i] - running[i]).abs() > 25) changed++;
    }
    expect(changed, greaterThan(w * h * .02));
  });
}
