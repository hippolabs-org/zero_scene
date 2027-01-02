import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart' show Vector3;

import 'animals.dart';
import 'controls.dart';

void main() => runApp(const FurApp());

/// Writes pictures to the folder in FUR_CAPTURE and quits.
final _capture = Platform.environment['FUR_CAPTURE'];

class FurApp extends StatefulWidget {
  const FurApp({super.key});

  @override
  State<FurApp> createState() => _FurAppState();
}

class _FurAppState extends State<FurApp> {
  final _scene = Scene();
  final _picture = GlobalKey();
  List<Animal> _animals = const [];
  late Animal _shown;
  double _turn = .6, _distance = 2.3, _height = .6;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    await Scene.initializeStaticResources();
    addStudio(_scene);
    final animals = [await loadDash(), await loadPuppy()];
    for (final animal in animals) {
      _scene.add(animal.stand);
      animal.grow();
    }
    setState(() {
      _animals = animals;
      _show(animals.first);
    });
    if (_capture != null) await _takePictures();
  }

  void _show(Animal animal) {
    _shown = animal;
    for (final other in _animals) {
      other.stand.visible = identical(other, animal);
    }
  }

  Future<void> _takePictures() async {
    while (_picture.currentContext == null) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    // The first frames build the shaders.
    await Future<void>.delayed(const Duration(seconds: 3));
    for (final animal in _animals) {
      for (final (view, turn, distance, height) in [
        ('front', .5, 2.0, .6),
        ('side', 1.7, 2.0, .55),
        ('back', 3.4, 2.0, .7),
        ('close', .5, 1.15, .8),
        ('far', .8, 8.0, .5),
      ]) {
        setState(() {
          _show(animal);
          _turn = turn;
          _distance = distance;
          _height = height;
        });
        await Future<void>.delayed(const Duration(milliseconds: 600));
        final boundary =
            _picture.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        final image = await boundary.toImage(pixelRatio: 2);
        final data = await image.toByteData(format: .png);
        File(
          '$_capture/${animal.name}-$view.png',
        ).writeAsBytesSync(data!.buffer.asUint8List());
      }
    }
    exit(0);
  }

  @override
  Widget build(BuildContext context) {
    if (_animals.isEmpty) return const ColoredBox(color: backdrop);
    return Directionality(
      textDirection: .ltr,
      child: ColoredBox(
        color: backdrop,
        child: Column(
          children: [
            Expanded(
              child: Listener(
                behavior: .opaque,
                onPointerMove: (event) => setState(() {
                  _turn -= event.delta.dx * .008;
                  _height = (_height + event.delta.dy * .004).clamp(.05, 2);
                }),
                onPointerSignal: (event) {
                  if (event is! PointerScrollEvent) return;
                  setState(() {
                    _distance *= math.exp(event.scrollDelta.dy * .002);
                    _distance = _distance.clamp(.7, 12);
                  });
                },
                child: RepaintBoundary(
                  key: _picture,
                  child: ColoredBox(
                    color: backdrop,
                    child: SceneView(
                      _scene,
                      onTick: (elapsed, _) =>
                          _shown.move(elapsed.inMicroseconds / 1e6),
                      camera: PerspectiveCamera(
                        position: Vector3(
                          _distance * math.sin(_turn),
                          _height,
                          _distance * math.cos(_turn),
                        ),
                        target: Vector3(0, .5, 0),
                        fovNear: .02,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            Controls(
              animals: _animals,
              shown: _shown,
              onShow: (animal) => setState(() => _show(animal)),
              onChanged: () => setState(_shown.grow),
            ),
          ],
        ),
      ),
    );
  }
}
