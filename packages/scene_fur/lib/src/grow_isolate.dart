import 'dart:isolate';

import 'fur.dart';
import 'growth.dart';

/// Grows the hair beside the app.
Future<Hair> grow(Skin skin, Fur fur) => Isolate.run(() => growHair(skin, fur));
