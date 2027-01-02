import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_3d/scene.dart';
import 'package:scene_3d/src/terrain/terrain_control.dart';
import 'package:scene_3d/src/terrain/terrain_data.dart' show kTerrainPatchQuads;
import 'package:scene_3d/src/terrain/terrain_lod.dart';
import 'package:scene_metal/scene_metal.dart' show MeshletCamera;

const terrainWidth = 1025, terrainHeight = 769;
const patchQuads = kTerrainPatchQuads;
const terrainRange = 160.0, morphStart = .7;

// World metres, matching the retaining walls in harbor.dart.
const maxElevation = 40.0;
double bank(double x) => x < 0
    ? math.min(456.0, 375 - .15 * x)
    : x < 216
    ? 258
    : 380 - .12 * x;

double _ease(double x) {
  final t = x.clamp(0.0, 1.0);
  return t * t * (3 - 2 * t);
}

// Feather the survey into the simplified quay and outer background.
double _grade(double x, double z, double inland, double elevation) {
  if (inland <= 0) return 0;
  final dx = math.max(0.0, math.max(-x, x - 216));
  final dz = math.max(0.0, 258 - z);
  final shore = math.min(inland, math.sqrt(dx * dx + dz * dz));
  return elevation *
      _ease(shore / 9) *
      _ease((1024 - math.max(x.abs(), z.abs())) / 36);
}

final class DowntownTerrain {
  DowntownTerrain(Uint8List ground, Uint8List roofs, Uint16List elevation) {
    if (elevation.length != terrainWidth * terrainHeight ||
        elevation.any((v) => v > maxElevation * 100)) {
      throw const FormatException('Invalid LiDAR DEM');
    }
    final data = component.data;
    final settings = TerrainLodSettings(
      baseRange: component.lodBaseRange,
      morphStartFraction: morphStart,
    );
    final h = Float32List(129 * 129);
    final control = Uint32List(h.length);
    for (var rz = -4; rz < 2; rz++) {
      for (var rx = -4; rx < 4; rx++) {
        for (var row = 0; row <= 128; row++) {
          final z = rz * 256 + row * 2;
          for (var col = 0; col <= 128; col++) {
            final x = rx * 256 + col * 2;
            final inland = bank(x.toDouble()) - z;
            final u = math.min(2047, x + 1024), v = z + 1024;
            final k = (v * 4096 + u) * 8;
            final rgb =
                (ground[k] << 16) | (ground[k + 1] << 8) | ground[k + 2];
            final grass =
                roofs[v * 2048 + u] == 0 &&
                (rgb == 0x475432 || rgb == 0x526239);
            final i = row * 129 + col;
            h[i] = _grade(
              x.toDouble(),
              z.toDouble(),
              inland,
              elevation[((z + 1024) ~/ 2) * terrainWidth + (x + 1024) ~/ 2] *
                  .01,
            );
            control[i] = encodeControl(base: grass ? 1 : 0, hole: inland < 0);
          }
        }
        final region = data.addRegionFromBytes(
          TerrainRegionCoord(rx, rz),
          heights: h.buffer.asUint8List(),
          control: control.buffer.asUint8List(),
        )!;
        regions.add(TerrainLodSelection(data, region, settings));
      }
    }
  }

  final component = TerrainComponent(
    data: TerrainData(regionSize: 256, resolution: 129),
    lodBaseRange: terrainRange,
  );
  final regions = <TerrainLodSelection>[];
  late final _patches = Float32List(
    regions.length * regions.first.visible.length,
  );
  int get capacity => _patches.length ~/ 4;

  // One shared border sample between neighbours. R stores metres, G marks
  // vegetation, B the river cutout, A is reserved.
  Float32List atlas() {
    final pixels = Float32List(terrainWidth * terrainHeight * 4);
    for (final selection in regions) {
      final region = selection.region;
      final start =
          ((region.coord.z + 4) * terrainWidth + region.coord.x + 4) * 128;
      for (var i = 0; i < region.heights.length; i++) {
        final k = (start + (i ~/ 129) * terrainWidth + i % 129) * 4;
        pixels[k] = region.heights[i];
        pixels[k + 1] = controlBase(region.control[i]).toDouble();
        pixels[k + 2] = controlHole(region.control[i]) ? 1 : 0;
      }
    }
    return pixels;
  }

  Float32List select(MeshletCamera camera) {
    var n = 0;
    for (final s in regions) {
      s
        ..select(camera.eye)
        ..cull(camera.viewProjection);
      final origin = s.region.coord;
      for (var i = 0; i < s.visibleCount * 4; i += 4) {
        _patches[n++] =
            origin.x * s.data.regionSize + s.visible[i] * s.data.sampleSpacing;
        _patches[n++] =
            origin.z * s.data.regionSize +
            s.visible[i + 1] * s.data.sampleSpacing;
        _patches[n++] = s.visible[i + 2] * s.data.sampleSpacing;
        _patches[n++] = s.visible[i + 3];
      }
    }
    return Float32List.sublistView(_patches, 0, n);
  }
}
