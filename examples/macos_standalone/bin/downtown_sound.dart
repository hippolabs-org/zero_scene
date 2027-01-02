import 'dart:math' as math;

import 'package:scene_3d/audio.dart' show AudioAttenuation;
import 'package:scene_audio/scene_audio.dart';
import 'package:scene_vegetation/scene_vegetation.dart';
import 'package:vector_math/vector_math.dart';

import 'downtown.dart';
import 'downtown_terrain.dart' show bank;
import 'scene_sound.dart';
import 'traffic.dart';

/// Where the lead vehicle of each route starts, as placed by
/// tool/city_detail.dart.
const _cars = [
  (293.0, -232.5),
  (262.0, -233.1),
  (340.0, -324.0),
  (324.0, -248.0),
];

// Junctions below the flight.
const _streets = [
  (150.0, 70.0),
  (60.0, -120.0),
  (290.0, -236.0),
  (352.0, -400.0),
];

/// The centre of a vehicle at a time in the flight.
Vector3 vehicleAt(int route, double seconds) {
  final u = trafficProgress(route, seconds - riverSeconds);
  final (dx, dz, _, _) = trafficMotion[route - 1];
  final (x, z) = route == ferryRoute
      ? (ferryStart, ferryLane)
      : _cars[route - 1];
  return Vector3(x + dx * u, route == ferryRoute ? 5 : .7, z + dz * u);
}

double _ease(double x) {
  final t = x.clamp(0.0, 1.0);
  return t * t * (3 - 2 * t);
}

/// Metres per second along the flight.
Vector3 _velocity(double t) =>
    (downtownCamera(t + .02).eye - downtownCamera(t - .02).eye) / .04;

final _wind = MeadowWind(strength: 2);

/// The sounds of the Manhattan flight in world metres.
Soundscape downtownSoundscape() {
  final still = AudioAttenuation(minDistance: 14, dopplerFactor: 0);
  final street = AudioAttenuation(minDistance: 32, dopplerFactor: 0);
  final wide = AudioAttenuation(minDistance: 60, dopplerFactor: .25);
  // The camera passes far faster than anything that could carry ears.
  final car = AudioAttenuation(minDistance: 16, dopplerFactor: .35);

  // 1 over the river, 0 once the promenade is behind.
  double river(Vector3 p) => _ease((p.z - bank(p.x)) / 70 + .35);
  double low(double y, double scale) => scale / (scale + math.max(0, y));
  double speed(Ears e) => math.min(1, e.velocity.length / 200);

  Cue cue(
    double time,
    String sound,
    Vector3 position,
    double gain, {
    double pitch = 1,
    AudioAttenuation? attenuation,
  }) => (
    time: time,
    sound: sound,
    gain: gain,
    pitch: pitch,
    position: position,
    attenuation: attenuation ?? street,
  );
  // Gulls keep up with the camera for a moment.
  Vector3 beside(double time, double x, double y, double z) =>
      downtownCamera(time + .8).eye + Vector3(x, y, z);

  return Soundscape(
    seconds: flightSeconds.toDouble(),
    recipes: {
      'wind': Sounds.wind,
      'water': Sounds.water,
      'lapping': Sounds.lapping,
      'city': Sounds.city,
      'street': Sounds.street,
      'car': Sounds.car,
      'ferry': Sounds.ferry,
      'leaves': Sounds.leaves,
      'gull': Sounds.gull,
      'sparrow': Sounds.sparrow,
      'horn': Sounds.horn,
      'siren': Sounds.siren,
      'shipHorn': Sounds.shipHorn,
    },
    ears: (t) {
      final camera = downtownCamera(t);
      return cameraEars(camera.viewProjection, camera.eye, _velocity(t));
    },
    ambience: [
      Ambience(
        'wind',
        // Calm at walking pace, strong at speed and above the roofs.
        level: (t, e) => .04 + .22 * speed(e) + .05 * _ease(e.position.y / 200),
        pitch: (t, e) => .88 + .42 * speed(e),
      ),
      Ambience(
        'water',
        level: (t, e) => .5 * river(e.position) * low(e.position.y, 14),
      ),
      Ambience(
        'lapping',
        level: (_, _) => .28,
        // The nearest point of the sea wall.
        position: (_, e) => Vector3(e.position.x, .5, bank(e.position.x) + 1),
        attenuation: still,
      ),
      Ambience(
        'city',
        level: (t, e) =>
            (.08 + .2 * _ease((bank(e.position.x) + 60 - e.position.z) / 260)) *
            (.45 + .55 * low(e.position.y, 90)),
      ),
      for (final (i, (x, z)) in _streets.indexed)
        Ambience(
          'street',
          level: (_, _) => .8,
          pitch: (_, _) => 1 + .05 * i,
          position: (_, _) => Vector3(x, 1, z),
          attenuation: street,
        ),
      for (var route = 1; route < ferryRoute; route++)
        Ambience(
          'car',
          level: (t, _) {
            final u = trafficProgress(route, t - riverSeconds);
            return .1 + .7 * _ease(8 * u) * _ease(8 * (1 - u));
          },
          pitch: (_, _) => .92 + .06 * route,
          position: (t, _) => vehicleAt(route, t),
          attenuation: car,
        ),
      Ambience(
        'ferry',
        level: (_, _) => .5,
        position: (t, _) => vehicleAt(ferryRoute, t),
        attenuation: wide,
      ),
      // The trees and the lawn of the waterfront park.
      for (final (sound, x, y, z, gain) in [
        ('leaves', 262.0, 10.0, 328.0, .9),
        ('leaves', 284.0, 10.0, 334.0, .7),
      ])
        Ambience(
          sound,
          level: (t, _) =>
              gain *
              (.3 +
                  1.4 *
                      meadowGust(
                        _wind,
                        x,
                        z,
                        2 * math.pi * (t - riverSeconds) / flightSeconds,
                      ).$1),
          position: (_, _) => Vector3(x, y, z),
          attenuation: AudioAttenuation(minDistance: 7, dopplerFactor: 0),
        ),
    ],
    cues: [
      cue(.9, 'gull', beside(.9, -14, 11, -24), .2),
      cue(
        2.1,
        'shipHorn',
        vehicleAt(ferryRoute, 3),
        .2,
        attenuation: AudioAttenuation(minDistance: 190, dopplerFactor: 0),
      ),
      cue(6.4, 'gull', Vector3(300, 24, 380), .2, pitch: 1.05),
      cue(8.4, 'sparrow', Vector3(262, 11, 328), .15),
      cue(15.6, 'horn', Vector3(150, 2, 60), .45),
      cue(
        18.2,
        'siren',
        Vector3(-60, 4, -420),
        .22,
        attenuation: AudioAttenuation(minDistance: 110, dopplerFactor: 0),
      ),
      cue(21.3, 'horn', Vector3(236, 2, -238), .4, pitch: .93),
      cue(36.6, 'gull', Vector3(740, 30, 740), .22, pitch: .96),
      cue(38.9, 'gull', beside(38.9, 18, 13, -20), .16, pitch: 1.03),
    ],
  );
}
