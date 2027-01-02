import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter/widgets.dart' show Color;
import 'package:flutter_scene/scene.dart';
import 'package:scene_fur/scene_fur.dart';
import 'package:vector_math/vector_math.dart';

const backdrop = Color(0xffb9c4cc);

/// A model standing on the floor, and the settings of its coat.
final class Animal {
  Animal(this.name, this.model, {this.furMap, this.combMap, this.move = _still})
    : stand = _stand(model);

  final String name;
  final Node model, stand;
  final FurMap? furMap, combMap;

  /// Poses the model at a time in seconds.
  final void Function(double time) move;

  bool furry = true, mapped = true;
  double length = 1, loft = .45, clump = .35;
  FurComponent? _coat;

  /// Replaces the coat with one for the current settings.
  void grow() {
    if (_coat case final old?) model.removeComponent(old);
    _coat = null;
    if (!furry) return;
    model.addComponent(
      _coat = FurComponent(
        Fur(
          length: .03 * length * _diagonal,
          loft: loft,
          clump: clump,
          furMap: mapped ? furMap : null,
          combMap: mapped ? combMap : null,
        ),
        // The eyes and the nose have no skeleton and stay bare.
        where: (node, _) => node.skin != null,
      ),
    );
  }

  late final double _diagonal = _size(_box(model));
}

void _still(double time) {}

double _size(Aabb3 box) => (box.max - box.min).length;

Aabb3 _box(Node model) {
  final points = model.extractMeshData().positions;
  final first = Vector3(points[0], points[1], points[2]);
  final box = Aabb3.minMax(first, first);
  for (var i = 0; i < points.length; i += 3) {
    box.hullPoint(Vector3(points[i], points[i + 1], points[i + 2]));
  }
  return box;
}

/// Scales a model to a height of one and puts it on the floor.
Node _stand(Node model) {
  final box = _box(model), scale = 1 / (box.max.y - box.min.y);
  return Node(
    localTransform: Matrix4.diagonal3Values(scale, scale, scale)
      ..translateByDouble(-box.center.x, -box.min.y, -box.center.z, 1),
  )..add(model);
}

Future<FurMap> _map(String name) async {
  final data = await rootBundle.load('assets/$name.png');
  return FurMap.decode(Uint8List.sublistView(data));
}

Future<Animal> loadDash() async {
  final model = await Node.fromGlbAsset('assets/dash.glb');
  model.createAnimationClip(model.findAnimationByName('Walk')!)
    ..loop = true
    ..play();
  return Animal('Dash', model, furMap: await _map('dash_fur'));
}

Future<Animal> loadPuppy() async {
  final model = await Node.fromGlbAsset('assets/puppy.glb');
  Node joint(String name) => model.getChildByName(name)!;
  final head = joint('Head');
  void ball(Node on, Vector3 at, Vector3 size, Vector4 color, double rough) {
    on.add(
      Node(
        localTransform: Matrix4.compose(at, Quaternion.identity(), size),
        mesh: Mesh(
          SphereGeometry(radius: 1),
          PhysicallyBasedMaterial()
            ..baseColorFactor = color
            ..metallicFactor = 0
            ..roughnessFactor = rough,
        ),
      ),
    );
  }

  final dark = Vector4(.03, .016, .012, 1);
  for (final side in [-1.0, 1.0]) {
    ball(
      head,
      Vector3(side * .056, .014, .111),
      Vector3(.023, .0215, .012),
      dark,
      .08,
    );
  }
  ball(head, Vector3(0, -.029, .178), Vector3(.034, .024, .021), dark, .35);
  final tail = [for (var i = 0; i < 4; i++) joint('Tail.$i')];
  final ears = [joint('Ear.L'), joint('Ear.R')];
  final rest = {
    for (final node in [head, ...tail, ...ears])
      node: node.localTransform.clone(),
  };
  void turn(Node node, Matrix4 by) =>
      node.localTransform = rest[node]!.clone()..multiply(by);
  return Animal(
    'Puppy',
    model,
    furMap: await _map('puppy_fur'),
    combMap: await _map('puppy_comb'),
    move: (time) {
      for (final (i, node) in tail.indexed) {
        turn(node, Matrix4.rotationY(.28 * math.sin(9 * time - .5 * i)));
      }
      turn(
        head,
        Matrix4.rotationZ(.16 * math.sin(.9 * time))
          ..rotateY(.25 * math.sin(.6 * time)),
      );
      for (final ear in ears) {
        turn(ear, Matrix4.rotationX(.1 * math.sin(2.1 * time)));
      }
    },
  );
}

/// The light and the floor.
void addStudio(Scene scene) {
  scene
    ..environment = EnvironmentMap.studio()
    ..environmentIntensity = .7
    ..directionalLight = DirectionalLight(
      direction: Vector3(-.5, -1, -.6),
      intensity: 2.6,
      castsShadow: true,
      shadowMaxDistance: 12,
    )
    ..add(
      Node(
        mesh: Mesh(
          PlaneGeometry(width: 30, depth: 30),
          PhysicallyBasedMaterial()
            ..baseColorFactor = Vector4(.42, .45, .42, 1)
            ..metallicFactor = 0
            ..roughnessFactor = 1,
        ),
      ),
    );
}
