import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_3d/scene.dart';
import 'package:scene_character/scene_character.dart';
import 'package:scene_metal/scene_metal.dart';
import 'package:vector_math/vector_math.dart';
import 'package:zero_scene_gpu/gpu_backend.dart' as gpu;

/// Metres per model unit. Dash stands about 58 cm tall.
const dashScale = .2;

// Low mounds under the route: X, Z, radius and height in metres.
const _mounds = [
  (.42, -3.02, .38, .095),
  (-.38, -2.46, .34, .08),
  (-1.28, -2.78, .36, .09),
  (-1.22, -3.86, .40, .10),
  (-.12, -4.08, .34, .075),
];

// The route is an ellipse: centre X and Z, then the two radii.
const _route = (-.38, -3.3, 1.0, .8);

double parkGround(double x, double z) {
  var height = 0.0;
  for (final (mx, mz, radius, top) in _mounds) {
    final dx = x - mx, dz = z - mz;
    height += top * math.exp(-(dx * dx + dz * dz) / (radius * radius));
  }
  return height;
}

/// The same ground for the shaders, plus the distance to the worn route.
/// The distance is negative inside the loop.
final parkGroundShader =
    '''
float parkGround(float2 p) {
  const float4 mounds[] = { ${_mounds.map((m) => 'float4(${m.$1}, ${m.$2}, ${m.$3}, ${m.$4})').join(', ')} };
  float height = 0.;
  for (float4 m : mounds) {
    float2 d = p-m.xy;
    height += m.w*exp(-dot(d,d)/(m.z*m.z));
  }
  return height;
}
float parkRoute(float2 p) {
  float2 radii = float2(${_route.$3}, ${_route.$4});
  float2 q = (p-float2(${_route.$1}, ${_route.$2}))/radii;
  float2 slope = 2.*q/radii;
  return (dot(q,q)-1.)/max(length(slope),1e-3);
}
''';

// Seconds and metres per second. Speeds ease from one entry to the next.
const _pace = <(double, double)>[
  (0, 0),
  (2, 0),
  (3.2, .8),
  (8.5, .8),
  (10, 1.8),
  (16, 1.8),
  (17.5, .8),
  (21.5, .8),
  (22.7, 0),
  (25.2, 0),
  (26.4, .8),
  (28, 1.8),
  (31, 1.8),
  (32.5, 1.2),
  (36, .8),
  (37.5, .35),
  (38.6, 0),
  (40, 0),
];
const _laps = 7;
const _hz = 240;

double _rawPace(double seconds) {
  final t = seconds % _pace.last.$1;
  final i = math.min(_pace.lastIndexWhere((p) => p.$1 <= t), _pace.length - 2);
  final (start, from) = _pace[i];
  final (end, to) = _pace[i + 1];
  final u = (t - start) / (end - start);
  return from + (to - from) * u * u * (3 - 2 * u);
}

// Angle around the ellipse for evenly spaced distances.
final _angles = () {
  final (_, _, a, b) = _route;
  const steps = 4096;
  final lengths = Float64List(steps + 1);
  for (var i = 1; i <= steps; i++) {
    final t = 2 * math.pi * (i - .5) / steps;
    final dx = a * math.sin(t), dz = b * math.cos(t);
    lengths[i] =
        lengths[i - 1] + math.sqrt(dx * dx + dz * dz) * 2 * math.pi / steps;
  }
  return lengths;
}();

// Distance covered by each time step. The pace is scaled slightly so the
// camera loop ends after a whole number of laps.
final _travel = () {
  final table = Float64List((_pace.last.$1 * _hz).round() + 1);
  for (var i = 1; i < table.length; i++) {
    table[i] = table[i - 1] + _rawPace((i - .5) / _hz) / _hz;
  }
  final scale = _laps * _angles.last / table.last;
  for (var i = 0; i < table.length; i++) {
    table[i] *= scale;
  }
  return table;
}();

typedef DashRoute = ({double x, double z, double yaw, double speed});

/// Where Dash is, and how fast it moves, at a time in the 40-second loop.
DashRoute dashRoute(double seconds) {
  final sample = (seconds % _pace.last.$1) * _hz;
  final i = math.min(sample.floor(), _travel.length - 2);
  final step = _travel[i + 1] - _travel[i];
  final lap = _angles.last;
  final distance = (_travel[i] + step * (sample - i)) % lap;
  var low = 0, high = _angles.length - 1;
  while (high - low > 1) {
    final middle = (low + high) ~/ 2;
    if (_angles[middle] <= distance) {
      low = middle;
    } else {
      high = middle;
    }
  }
  final f = (distance - _angles[low]) / (_angles[high] - _angles[low]);
  final angle = 2 * math.pi * (low + f) / (_angles.length - 1);
  final (x, z, a, b) = _route;
  return (
    x: x + a * math.cos(angle),
    z: z + b * math.sin(angle),
    yaw: math.atan2(-a * math.sin(angle), b * math.cos(angle)),
    speed: step * _hz,
  );
}

/// Dash's rig and movement. Scene supplies the nodes, clips and skin. The park
/// draws the result itself, so the grass can cover the feet.
final class ParkDash {
  ParkDash._(this.root, this._skin, this._blend, this._feet, this._body);

  /// Loads the rig, with [root] placed and scaled in the park.
  static Future<ParkDash> load(MetalBackend backend) async {
    final bytes = await backend.assets.load('assets/dash.glb');
    final model = await Node.fromGlbBytes(Uint8List.sublistView(bytes));
    Node joint(String name) =>
        model.getChildByName(name) ?? (throw StateError('Dash has no $name'));
    Animation clip(String name) =>
        model.findAnimationByName(name) ??
        (throw StateError('Dash has no $name clip'));
    const contactHeight = .11;
    final toes = [joint('Toes.L'), joint('Toes.R')];
    Gait gait(String name) => (
      animation: clip(name),
      speed: measureGait(
        model,
        clip(name),
        toes: toes,
        contactHeight: contactHeight,
      ),
    );
    final blend = GaitBlend(
      model,
      idle: clip('Idle'),
      gaits: [gait('Walk'), gait('Run')],
    );
    final root = Node(name: 'dash')..add(model);
    final body = joint('Dash');
    return ParkDash._(
      root,
      body.skin!,
      blend,
      FootPlanter(
        root: root,
        pelvis: joint('Body'),
        legs: [
          for (final side in ['L', 'R'])
            Leg(
              hip: joint('LegPivot.$side'),
              knee: joint('Leg.$side'),
              ankle: joint('Foot.$side'),
              toe: joint('Toes.$side'),
            ),
        ],
        ground: parkGround,
        toeHeight: .058,
        contactHeight: contactHeight,
        maxDrift: .5,
      ),
      body.mesh!.primitives.single,
    );
  }

  final Node root;
  final Skin _skin;
  final GaitBlend _blend;
  final FootPlanter _feet;
  final MeshPrimitive _body;
  Geometry get _mesh => _body.geometry;
  double? _time;

  List<Leg> get legs => _feet.legs;
  List<Gait> get gaits => _blend.gaits;

  static const _step = 1 / 120;

  /// Moves to [seconds], simulating the steps in between. Jumping to another
  /// time first plays a short run-up, so the feet have settled on arrival.
  void advance(double seconds) {
    final now = _time;
    if (now == null || seconds < now || seconds - now > 1) {
      _blend.reset();
      _feet.reset();
      _time = math.max(0, seconds - 2);
      _pose(0);
    }
    while (seconds - _time! > _step) {
      _time = _time! + _step;
      _pose(_step);
    }
    final rest = seconds - _time!;
    if (rest > 1e-9) {
      _time = seconds;
      _pose(rest);
    }
  }

  void _pose(double seconds) {
    final at = dashRoute(_time!);
    root.localTransform =
        Matrix4.translationValues(at.x, parkGround(at.x, at.z), at.z)
          ..rotateY(at.yaw)
          ..scaleByDouble(dashScale, dashScale, dashScale, 1);
    _blend.update(seconds, at.speed / dashScale);
    _feet.update(seconds, at.speed);
  }

  /// The park's constants followed by three rows per joint.
  Float32List constants(Float32List park) {
    final at = dashRoute(_time!);
    final joints = _skin.joints;
    final block = Float32List(park.length + 12 * joints.length)
      ..setAll(0, park)
      ..setAll(20, [at.x, at.z, at.yaw]);
    for (var i = 0; i < joints.length; i++) {
      final m = joints[i]!.globalTransform * _skin.inverseBindMatrices[i];
      for (var row = 0; row < 3; row++) {
        for (var column = 0; column < 4; column++) {
          block[park.length + 12 * i + 4 * row + column] = (m as Matrix4).entry(
            row,
            column,
          );
        }
      }
    }
    return block;
  }

  /// The baked colours, uploaded with their mip levels by the importer.
  gpu.Texture get colors => (_body.material as PhysicallyBasedMaterial)
      .baseColorTexture!
      .sampledTexture!;

  int get vertexCount => _mesh.extractMeshData().vertexCount;
  int get triangleCount => _mesh.extractMeshData().indices!.length ~/ 3;

  /// Packed vertices for dash.metal, then the triangle indices.
  ByteData bindings() {
    // Scene's interleaved skinned layout has 26 floats per vertex.
    // ignore: invalid_use_of_internal_member
    final data = _mesh.retainedInterleavedData!;
    final source = Float32List.sublistView(
      Uint8List.fromList(data.vertexBytes),
    );
    final indices = _mesh.extractMeshData().indices!;
    final count = source.length ~/ 26;
    final floats = Float32List(16 * count + indices.length);
    for (var i = 0; i < count; i++) {
      double at(int field) => source[26 * i + field];
      floats.setAll(16 * i, [
        at(0), at(1), at(2), at(6), // position, u
        at(3), at(4), at(5), at(7), // normal, v
        for (var j = 18; j < 26; j++) at(j), // joints, weights
      ]);
    }
    Uint32List.view(floats.buffer).setAll(16 * count, indices);
    return ByteData.sublistView(floats);
  }
}
