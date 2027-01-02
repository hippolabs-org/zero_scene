import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_3d/gpu.dart' as gpu;
import 'package:scene_3d/scene.dart' hide Skin;
import 'package:vector_math/vector_math.dart';

import 'fur.dart';
import 'grow_here.dart' if (dart.library.io) 'grow_isolate.dart';
import 'growth.dart';

/// Grows [fur] on the meshes below its node, for example a model loaded with
/// `Node.fromGlbAsset`. The hair moves with the skeleton of the model and
/// takes its color from the skin.
///
/// Models that share their meshes and a [Fur], like the ones `Node.clone`
/// makes, also share the grown hair.
///
/// Changing the meshes or the materials afterwards does not change the coat.
/// Remove this component and add a new one for that.
final class FurComponent extends Component {
  FurComponent(this.fur, {this.where});

  final Fur fur;

  /// Picks the mesh parts that get a coat. By default all of them do.
  final bool Function(Node node, MeshPrimitive part)? where;

  final List<_Coat> _coats = [];

  /// The number of hairs on all meshes.
  int get strands => _coats.fold(0, (sum, coat) => sum + coat.hair.strands);

  @override
  Future<void> onLoad() async {
    final parts = <(Node, MeshPrimitive)>[];
    void visit(Node node) {
      for (final part in node.mesh?.primitives ?? const <MeshPrimitive>[]) {
        if (part.geometry.isReadable && (where?.call(node, part) ?? true)) {
          parts.add((node, part));
        }
      }
      node.children.forEach(visit);
    }

    visit(node);
    if (parts.isEmpty) {
      throw StateError('"${node.name}" has no readable mesh to grow fur on');
    }
    for (final (node, part) in parts) {
      final hair = await _growOn(part, fur);
      final coat = _Coat(node, part.material, fur, hair);
      await coat.material.whenLoaded;
      _coats.add(coat);
      if (isAttached) node.addComponent(coat.mesh);
    }
  }

  @override
  Component cloneFor(Node cloneOwner) => FurComponent(fur, where: where);

  @override
  void onAttach() {
    for (final coat in _coats) {
      coat.node.addComponent(coat.mesh);
    }
  }

  @override
  void update(double deltaSeconds) {
    for (final coat in _coats) {
      coat.fitToWorld();
    }
  }

  @override
  void onDetach() {
    for (final coat in _coats) {
      if (coat.mesh.isAttached) coat.node.removeComponent(coat.mesh);
    }
  }
}

final _furMaterial = FmatMaterial.define(
  const FmatSource<FmatFeature>('packages/scene_fur/assets/fur.fmat'),
);

/// The share of hairs to draw at a distance. Keep it in step with fur.fmat.
double furShare(double distance, double full) =>
    (full / math.max(distance, 1e-4)).clamp(.125, 1).toDouble();

/// Grown hair for each skin and fur, for as long as both are in use.
final _grown = Expando<Expando<Future<_Hair>>>();

typedef _Hair = ({Hair hair, Geometry geometry});

Future<_Hair> _growOn(MeshPrimitive part, Fur fur) =>
    (_grown[part.geometry] ??= Expando())[fur] ??= _growNew(part, fur);

Future<_Hair> _growNew(MeshPrimitive part, Fur fur) async {
  final source = part.geometry;
  final hair = await grow(_skinOf(source, part.material), fur);
  final geometry = source is SkinnedGeometry
      ? SkinnedGeometry()
      : UnskinnedGeometry();
  geometry.uploadVertexData(
    hair.vertices,
    hair.vertexCount,
    hair.indices,
    indexType: gpu.IndexType.int32,
  );
  final box = source.localBounds;
  if (box != null) {
    final margin = Vector3.all(1.5 * hair.length);
    final wide = Aabb3.minMax(box.min - margin, box.max + margin);
    geometry.setLocalBounds(
      wide,
      Sphere.centerRadius(wide.center, (wide.max - wide.center).length),
    );
  }
  return (hair: hair, geometry: geometry);
}

/// The component that draws a coat. [FurComponent] clones it.
final class _CoatMesh extends MeshComponent {
  _CoatMesh(super.mesh);

  @override
  Component? cloneFor(Node cloneOwner) => null;
}

final class _Coat {
  _Coat(this.node, Material skin, Fur fur, _Hair grown) : hair = grown.hair {
    final texture = skin is PhysicallyBasedMaterial
        ? skin.baseColorTexture
        : null;
    final color = skin is PhysicallyBasedMaterial
        ? skin.baseColorFactor
        : Vector4.all(1);
    if (texture != null) {
      material.parameters.setTextureSource('base_color_texture', texture);
    }
    material.parameters
      ..setVec4('base_color', color.clone()..multiply(fur.tint))
      ..setFloat('root_shade', fur.rootShade)
      ..setFloat('roughness', fur.roughness)
      ..setFloat('variation', fur.variation);
    mesh = _CoatMesh(
      Mesh.primitives(
        primitives: [
          MeshPrimitive(grown.geometry, material)..drawSelector = _select,
        ],
      ),
    );
    fitToWorld();
  }

  final Node node;
  final FmatMaterial material = FmatMaterial(_furMaterial);
  final Hair hair;
  late final MeshComponent mesh;
  double _scale = 0, _full = 1;
  Vector3 _center = Vector3.zero();

  /// The hair width follows the size of the model in the world. Scene exposes
  /// the skinned position, but not how much it was scaled.
  void fitToWorld() {
    final place = node.globalTransform.clone();
    final skin = node.skin;
    if (skin != null) {
      for (final (i, joint) in skin.joints.indexed) {
        if (joint == null) continue;
        place
          ..setFrom(joint.globalTransform)
          ..multiply(skin.inverseBindMatrices[i]);
        break;
      }
    }
    _center = place.transformed3(hair.center);
    final scale = math.pow(place.determinant().abs(), 1 / 3).toDouble();
    if ((scale - _scale).abs() <= 1e-3 * scale) return;
    _scale = scale;
    _full = 2.2 * hair.size * scale;
    material.parameters
      ..setFloat('width', hair.width * scale)
      ..setFloat('full_distance', _full);
  }

  MeshDrawSelection _select(MeshDrawContext context) {
    // The nearest hair decides, and steps avoid a new index range every frame.
    final distance =
        context.cameraPosition.distanceTo(_center) - hair.size * _scale / 2;
    final share = (furShare(distance, _full) * 16).ceil() / 16;
    return MeshDrawSelection(
      indexCount: (hair.strands * share).ceil() * hair.indicesPerStrand,
    );
  }
}

Skin _skinOf(Geometry geometry, Material material) {
  final skinned = geometry is SkinnedGeometry;
  final data = geometry.extractMeshData();
  final indices =
      data.indices ?? [for (var i = 0; i < data.vertexCount; i++) i];
  final Float32List vertices;
  if (skinned) {
    // extractMeshData leaves out the joints and weights.
    // ignore: invalid_use_of_internal_member
    final raw = geometry.retainedInterleavedData!.vertexBytes;
    vertices = raw.offsetInBytes % 4 == 0
        ? Float32List.sublistView(raw)
        : Float32List.sublistView(Uint8List.fromList(raw));
  } else {
    vertices = Float32List(data.vertexCount * plainFloats);
    void copy(Float32List? from, int size, int offset, double missing) {
      for (var i = 0; i < data.vertexCount; i++) {
        for (var j = 0; j < size; j++) {
          vertices[i * plainFloats + offset + j] =
              from?[i * size + j] ?? missing;
        }
      }
    }

    copy(data.positions, 3, 0, 0);
    copy(data.normals, 3, 3, 0);
    copy(data.texCoords, 2, 6, 0);
    copy(data.texCoords1, 2, 8, 0);
    copy(data.colors, 4, 10, 1);
  }
  ColorUv? colorUv;
  if (material is PhysicallyBasedMaterial) {
    final transform = material.baseColorTextureTransform;
    final second = material.baseColorTextureTexCoord == 1;
    if (second || !transform.isIdentity) {
      colorUv = ColorUv(
        second,
        transform.offset.clone(),
        transform.scale.clone(),
        transform.rotation,
      );
    }
  }
  return Skin(
    vertices,
    indices,
    stride: skinned ? skinnedFloats : plainFloats,
    colorUv: colorUv,
  );
}
