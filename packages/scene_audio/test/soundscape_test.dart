import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_3d/audio.dart';
import 'package:scene_audio/scene_audio.dart';
import 'package:test/test.dart';
import 'package:vector_math/vector_math.dart';

// A constant signal shows the gain of a channel directly.
Sound _steady() =>
    Sound([Float64List(sampleRate)..fillRange(0, sampleRate, .5)]);
Sound _tick() => Sound([Float64List(480)..fillRange(0, 480, .5)]);

Ears _ears([Vector3? position]) => (
  position: position ?? Vector3.zero(),
  forward: Vector3(0, 0, -1),
  up: Vector3(0, 1, 0),
  velocity: Vector3.zero(),
);

Cue _cue(double time, [Vector3? position]) => (
  time: time,
  sound: 'tick',
  gain: 1,
  pitch: 1,
  position: position ?? Vector3(0, 0, -1),
  attenuation: null,
);

Soundscape _scape(List<Cue> cues, [List<Ambience> ambience = const []]) =>
    Soundscape(
      seconds: 4,
      recipes: {'tick': _tick, 'steady': _steady},
      ears: (_) => _ears(),
      ambience: ambience,
      cues: cues,
    );

List<double> _onsets(Float64List channel) => [
  for (var i = 1; i < channel.length; i++)
    if (channel[i].abs() > .01 && channel[i - 1].abs() <= .01) i / sampleRate,
];

void main() {
  test('cues play on time in every pass of the loop', () async {
    final mix = await renderSoundscape(
      _scape([_cue(3.5), _cue(.5), _cue(1.25)]),
      duration: 8,
    );
    final heard = _onsets(mix.first);
    const expected = [.5, 1.25, 3.5, 4.5, 5.25, 7.5];
    expect(heard, hasLength(expected.length));
    for (final (i, time) in expected.indexed) {
      expect(heard[i], closeTo(time, 1 / 60 + 1e-3));
    }
  });

  test('a start time skips what came before', () async {
    final mix = await renderSoundscape(
      _scape([_cue(.5), _cue(3)]),
      start: 2.5,
      duration: 1,
    );
    expect(_onsets(mix.first).single, closeTo(.5, 1 / 60 + 1e-3));
  });

  test('the lead starts cues early, across the loop end too', () async {
    final player = await SoundscapePlayer.load(
      _scape([_cue(.05), _cue(2)]),
      OfflineAudioEngine(),
      lead: .1,
    );
    expect(player.cuesBetween(3.99, 4.06).single.time, .05);
    expect(player.cuesBetween(1, 1.99), isEmpty);
  });

  test('a jump in time stays silent', () async {
    final engine = OfflineAudioEngine();
    final player = await SoundscapePlayer.load(
      _scape([for (var i = 0; i < 40; i++) _cue(i / 10)]),
      engine,
    );
    player
      ..advance(0)
      ..advance(3)
      ..advance(1);
    expect(engine.voices, isEmpty);
    player.advance(1.15);
    expect(engine.voices, hasLength(1));
  });

  test('the mix fades in from silence', () async {
    final scape = _scape([], [Ambience('steady', level: (_, _) => 1)]);
    final mix = await renderSoundscape(scape, duration: 2, fade: 1);
    expect(mix.first.first, 0);
    expect(mix.first[sampleRate ~/ 2], closeTo(.5 * .5 * math.sqrt1_2, .02));
    expect(mix.first.last, closeTo(.5 * math.sqrt1_2, 1e-4));
  });

  group('placement', () {
    final engine = OfflineAudioEngine();
    late AudioClip clip;
    setUpAll(() async {
      clip = await engine.loadClipFromBytes('steady', _steady().toWav());
    });
    setUp(() => engine.masterVolume = 1);

    VoiceMix hear(Vector3 at, {Vector3? velocity, AudioAttenuation? a}) {
      final e = _ears();
      engine.onSyncListener(e.position, e.forward, e.up, e.velocity);
      final voice = engine.createVoice(clip) as MixVoice
        ..setPositional(true)
        ..update3d(at, velocity ?? Vector3.zero(), a ?? AudioAttenuation());
      final mix = engine.mix(voice);
      voice.stop();
      return mix;
    }

    test('left and right follow the camera', () {
      expect(hear(Vector3(5, 0, 0)).pan, closeTo(.9, 1e-9));
      expect(hear(Vector3(-5, 0, 0)).pan, closeTo(-.9, 1e-9));
      expect(hear(Vector3(0, 3, -5)).pan, closeTo(0, 1e-9));
      final (left, right) = panGains(.9);
      expect(left * left + right * right, closeTo(1, 1e-12));
    });

    test('distance lowers the gain', () {
      expect(hear(Vector3(0, 0, -.5)).gain, 1);
      expect(hear(Vector3(0, 0, -4)).gain, closeTo(.25, 1e-6));
      final linear = AudioAttenuation(
        maxDistance: 11,
        rolloff: AudioRolloff.linear,
      );
      expect(hear(Vector3(0, 0, -6), a: linear).gain, closeTo(.5, 1e-6));
      expect(hear(Vector3(0, 0, -20), a: linear).gain, 0);
    });

    test('an approaching source sounds higher', () {
      final at = Vector3(0, 0, -50);
      expect(
        hear(at, velocity: Vector3(0, 0, 34.3)).rate,
        closeTo(1 / .9, 1e-6),
      );
      expect(hear(at, velocity: Vector3(0, 0, -34.3)).rate, lessThan(1));
      final off = AudioAttenuation(dopplerFactor: 0);
      expect(hear(at, velocity: Vector3(0, 0, 34.3), a: off).rate, 1);
    });

    test('buses multiply', () {
      final outer = engine.createBus('outer')..volume = .5;
      final inner = engine.createBus('inner', parent: outer)..volume = .5;
      engine.masterVolume = .5;
      final voice = engine.createVoice(clip) as MixVoice..setBus(inner);
      expect(engine.mix(voice).gain, .125);
      voice.stop();
    });
  });
}
