import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_3d/scene.dart';
import 'package:scene_character/scene_character.dart';
import 'package:scene_formats_groom/groom.dart';
import 'package:scene_groom/scene_groom.dart';
import 'package:scene_metal/scene_metal.dart';
import 'package:vector_math/vector_math.dart';

import 'park_skin.dart';

/// The puppy's skeleton, skin and coat. Scene supplies the nodes and the skin.
/// The park draws the result itself, so the grass can cover the paws.
final class ParkPuppy {
  ParkPuppy._(this.root, this._skin, this._geometry, this.groom) {
    for (final (i, joint) in _skin.joints.indexed) {
      final bind = Matrix4.inverted(_skin.inverseBindMatrices[i]);
      _joints[joint!.name] = (joint, bind.getTranslation());
    }
  }

  static Future<ParkPuppy> load(MetalBackend backend) async {
    final [model, coat] = await Future.wait([
      for (final name in ['puppy.glb', 'puppy.groom.json'])
        backend.assets.load('assets/$name'),
    ]);
    final node = await Node.fromGlbBytes(Uint8List.sublistView(model));
    final body =
        node.getChildByName('Puppy') ?? (throw StateError('Missing Puppy'));
    return ParkPuppy._(
      Node(name: 'puppy')..add(node),
      body.skin!,
      body.mesh!.primitives.single.geometry,
      readGroom(Uint8List.sublistView(coat)),
    );
  }

  final Node root;
  final Skin _skin;
  final Geometry _geometry;
  final SurfaceGroom groom;

  // Each joint with its bind position. Bind rotations are all identity.
  final _joints = <String, (Node, Vector3)>{};

  Node joint(String name) => _joints[name]!.$1;
  Vector3 _bind(String name) => _joints[name]!.$2;

  late final _data = _geometry.extractMeshData();
  int get vertexCount => _data.vertexCount;
  int get triangleCount => _data.indices!.length ~/ 3;

  /// Poses the skeleton from the park's constants. See [writePuppyPose] for
  /// the route, the paw targets and the gesture weights.
  void pose(Float32List park) {
    final seconds = park[19];
    final [x, z, heading, step, run, attention, turn, jump, bow, sniff] = park
        .sublist(20, 30);
    final t = 2 * math.pi * seconds / 40;
    final sin = math.sin, cos = math.cos;
    Matrix4 turnX(double a) => Matrix4.rotationX(a);
    Matrix4 turnY(double a) => Matrix4.rotationY(a);
    Matrix4 turnZ(double a) => Matrix4.rotationZ(a);

    root.localTransform = Matrix4.translationValues(x, 0, z)..rotateY(heading);
    final placed = <String, Matrix4>{};
    // Sets a joint from its position and rotation in the puppy's own space.
    void place(String name, Vector3 at, Matrix4 rotation) {
      final node = joint(name);
      final global = placed[name] = rotation.clone()..setTranslation(at);
      final parent = placed[node.parent?.name];
      node.localTransform = parent == null
          ? global
          : Matrix4.inverted(parent) * global as Matrix4;
    }

    // A pause in panting coincides with a head tilt and a small ear lift.
    final pant = .5 + .5 * sin(71 * t + .9 * sin(17 * t));
    final listen = attention * _smooth(.04, .77, sin(t * 16 + .21));
    final open = (1 - sniff) * (1 - .95 * listen);

    // Trunk. Hips and shoulders rock and roll against each other.
    final breath = .005 * sin(t * 21) + .003 * pant;
    final bounce =
        run * (.031 - .017 * cos(step * 2 - .54)) + .14 * jump + breath;
    final rock = .031 * run * cos(step - .23);
    final chest = Vector3(
      .053 * turn,
      .296 + bounce - rock - .138 * bow - .08 * sniff,
      .145 + .04 * bow,
    );
    final rump = Vector3(
      -.022 * turn,
      .288 + bounce + rock + .022 * bow,
      -.155 + .025 * run * cos(step),
    );
    final along = chest - rump;
    final rest = _bind('Chest') - _bind('Pelvis');
    final back = turnY(math.atan2(along.x, along.z))
      ..multiply(
        turnX(math.atan2(rest.y, rest.z) - math.atan2(along.y, along.z)),
      );
    final roll = .115 * run * sin(step - .28), bend = .22 * turn;
    place('Pelvis', rump, back * turnY(-bend) * turnZ(-roll) as Matrix4);
    place('Spine', (rump + chest) * .5, back);
    place('Chest', chest, back * turnY(bend) * turnZ(roll) as Matrix4);

    // Look at the camera while resting, otherwise along the route.
    final toEye = math.atan2(park[16] - x, park[18] - z) - heading;
    final look = math.atan2(sin(toEye), cos(toEye));
    final calm = attention * (1 - sniff);
    final glance = .41 * turn + .073 * sin(look);
    final yaw =
        glance +
        (look.clamp(-1.29, 1.29) - glance) * calm +
        .085 * sin(17 * t) +
        .19 * sniff * sin(43 * t) +
        .048 * listen;
    final tilt =
        .084 * listen +
        calm * (.243 * sin(t * 19) + .074 * sin(t * 33)) +
        .042 * sin(step - .38) * run -
        .24 * turn;
    final pitch =
        .047 +
        .046 * listen +
        .04 * sin(29 * t) -
        .071 * run * cos(step - .75) +
        sniff * (.89 + .06 * sin(110 * t)) -
        .16 * bow;
    final facing = turnY(yaw);
    final head = facing * turnZ(tilt) * turnX(pitch) as Matrix4;
    final neck =
        chest + Vector3(0, .089 - .029 * bow - .056 * sniff, .045 + .038 * bow);
    final skull =
        neck +
        facing.transform3(
          Vector3(
            0,
            .083 + .019 * run * cos(step - .53) - .089 * sniff,
            .069 + .058 * sniff + .033 * run,
          ),
        );
    const nape = (.028, .027), sternum = .026;
    final top = skull - head.transform3(Vector3(0, nape.$1, nape.$2));
    final bottom = chest - Vector3(0, sternum, 0);
    final bindAxis =
        _bind('Head') -
        Vector3(0, nape.$1, nape.$2) -
        (_bind('Chest') - Vector3(0, sternum, 0));
    place(
      'Neck',
      (top + bottom) * .5,
      swing(bindAxis.normalized(), (top - bottom).normalized()) *
              turnY(yaw * .5)
          as Matrix4,
    );
    place(
      'Collar',
      neck + facing.transform3(Vector3(0, -.004, .003)),
      turnY(yaw * .72) * turnX(.49 + .76 * sniff) as Matrix4,
    );
    place('Head', skull, head);

    // A child's position that only follows its parent.
    Vector3 carried(String parent, String child) =>
        placed[parent]!.transform3(_bind(child) - _bind(parent));

    // The bind pose has an open mouth, so closing it turns the jaw up.
    final shut = 1 - open * (.65 + .45 * pant);
    place(
      'Jaw',
      carried('Head', 'Jaw') + head.transform3(Vector3(0, .009 * shut, 0)),
      head * turnX(-.17 * shut) as Matrix4,
    );

    for (final (name, side) in const [('L', -1.0), ('R', 1.0)]) {
      final flap =
          .088 * listen * (1 + .38 * side) +
          run * (.16 + .21 * cos(step * 2 - 1.7 + side * .4) + .17 * jump) +
          .045 * sin(t * 25 + side);
      final ear =
          head *
                  turnZ(side * (.15 + flap + .09 * bow)) *
                  turnX(.11 + .27 * run + .1 * run * sin(step) - .51 * sniff)
              as Matrix4;
      final curl = turnX(.19 * run * cos(2 * step - 2.35 + side * .4));
      // The ears stick out sideways in the bind pose.
      final hinge = _bind('Ear.$name'), tip = _bind('EarTip.$name');
      final lift = swing((tip - hinge).normalized(), Vector3(0, -1, 0));
      place('Ear.$name', carried('Head', 'Ear.$name'), ear * lift as Matrix4);
      place(
        'EarTip.$name',
        carried('Ear.$name', 'EarTip.$name'),
        ear * curl * lift as Matrix4,
      );
    }

    final wag =
        (.32 + .51 * calm) * sin(77 * t + .72 * sin(11 * t)) - .33 * turn;
    final tail =
        turnY(wag) *
                turnX(.31 + .23 * calm + .14 * sin(38 * t) + .15 * bow - .4)
            as Matrix4;
    for (var i = 0; i < 4; i++) {
      final s = i / 4;
      final sway = .42 * s * sin(77 * t - 2.4 * s);
      place(
        'Tail.$i',
        i == 0
            ? rump + Vector3(0, .047, -.075)
            : carried('Tail.${i - 1}', 'Tail.$i'),
        tail * turnY(-math.atan(sway)) as Matrix4,
      );
    }

    for (var leg = 0; leg < 4; leg++) {
      final front = leg < 2, side = leg.isOdd ? 1.0 : -1.0;
      final name = '${front ? 'Front' : 'Hind'}.${leg.isOdd ? 'R' : 'L'}';
      final foot = park.sublist(32 + 4 * leg, 36 + 4 * leg);
      final paw =
          Vector3(foot[0], foot[1], foot[2]) +
          Vector3(0, .152, front ? .066 : -.05) * jump;
      final hip =
          (front ? chest : rump) +
          Vector3(.056 * side, .018 * turn * side, front ? .006 : -.004);
      final a = _bind('Upper$name');
      final upper = _bind('Lower$name') - a, whole = _bind('Paw$name') - a;
      // A little stretch keeps the paw on its footprint at the longest reach.
      final length = upper.length + (whole - upper).length;
      final stretch = math.max(1.0, (paw - hip).length / (.998 * length));
      final knee = solveTwoBone(
        root: hip,
        middle: hip + upper * stretch,
        end: hip + whole * stretch,
        target: paw,
      ).middle;
      place(
        'Upper$name',
        hip,
        swing(upper.normalized(), (knee - hip).normalized()),
      );
      place(
        'Lower$name',
        knee,
        swing((whole - upper).normalized(), (paw - knee).normalized()),
      );
      place('Paw$name', paw, turnX(foot[3] + .3 * jump));
    }
  }

  /// The park's constants followed by three rows per joint.
  Float32List constants(Float32List park) {
    pose(park);
    final joints = _skin.joints;
    final block = Float32List(park.length + 12 * joints.length)
      ..setAll(0, park);
    for (var i = 0; i < joints.length; i++) {
      final m =
          joints[i]!.globalTransform * _skin.inverseBindMatrices[i] as Matrix4;
      for (var row = 0; row < 3; row++) {
        for (var column = 0; column < 4; column++) {
          block[park.length + 12 * i + 4 * row + column] = m.entry(row, column);
        }
      }
    }
    return block;
  }

  /// Sizes and bind positions for puppy.metal.
  String get shaderConstants {
    String vector(String joint) {
      final p = _bind(joint);
      return 'float3(${p.x}, ${p.y}, ${p.z})';
    }

    int index(String name) => _skin.joints.indexWhere((n) => n!.name == name);
    return '''
constant uint puppyVertices = ${vertexCount}u, puppyTriangles = ${triangleCount}u;
constant uint puppyJoints = ${_skin.joints.length}u;
constant uint headJoint = ${index('Head')}u, collarJoint = ${index('Collar')}u;
constant float3 headBind = ${vector('Head')}, collarBind = ${vector('Collar')};
''';
  }

  /// Scene's interleaved skinned layout has 26 floats per vertex.
  late final Float32List _source = Float32List.sublistView(
    // ignore: invalid_use_of_internal_member
    Uint8List.fromList(_geometry.retainedInterleavedData!.vertexBytes),
  );

  late final skin = PuppySkin(
    positions: [
      for (var i = 0; i < vertexCount; i++) Vector3.array(_source, 26 * i),
    ],
    regions: [
      for (var i = 0; i < vertexCount; i++) _source[26 * i + 6].round(),
    ],
    triangles: [
      for (var i = 0; i < triangleCount; i++)
        (
          _data.indices![3 * i],
          _data.indices![3 * i + 1],
          _data.indices![3 * i + 2],
        ),
    ],
  );

  /// Packed vertices for puppy.metal, the triangle indices, then the coat.
  ByteData bindings() {
    final strands = bindPuppyCoat(
      skin,
      groom,
      head: _bind('Head'),
      collar: _bind('Collar'),
    );
    final count = vertexCount, indices = _data.indices!;
    final words = Uint32List(16 * count + indices.length + strands.length);
    final floats = Float32List.view(words.buffer);
    final bytes = Uint8List.view(words.buffer);
    for (var i = 0; i < count; i++) {
      double at(int field) => _source[26 * i + field];
      floats.setAll(16 * i, [
        at(0), at(1), at(2), // position
        at(3), at(4), at(5), // normal
        for (var j = 14; j < 17; j++) at(j) * at(7), // comb
        at(10), at(11), at(12), // colour
      ]);
      for (var j = 0; j < 4; j++) {
        bytes[64 * i + 48 + j] = at(18 + j).round();
        bytes[64 * i + 52 + j] = (at(22 + j) * 255).round();
      }
      floats[16 * i + 14] = skin.trunk(i);
    }
    words
      ..setAll(16 * count, indices)
      ..setAll(16 * count + indices.length, strands);
    return ByteData.sublistView(words);
  }
}

double _smooth(double a, double b, double x) {
  final t = ((x - a) / (b - a)).clamp(0.0, 1.0);
  return t * t * (3 - 2 * t);
}
