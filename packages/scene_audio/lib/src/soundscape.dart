import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_3d/audio.dart';
import 'package:vector_math/vector_math.dart';

import 'mixer.dart';
import 'offline.dart';
import 'synth.dart';

/// Where the listener is. [velocity] only matters for Doppler shift.
typedef Ears = ({
  Vector3 position,
  Vector3 forward,
  Vector3 up,
  Vector3 velocity,
});

/// A background that loops for as long as the scene runs.
final class Ambience {
  Ambience(
    this.sound, {
    required this.level,
    this.position,
    this.pitch,
    this.attenuation,
  });

  /// The name of a recipe.
  final String sound;

  /// The gain at a time in the scene loop.
  final double Function(double seconds, Ears ears) level;

  /// Where it comes from. Null surrounds the listener.
  final Vector3 Function(double seconds, Ears ears)? position;
  final double Function(double seconds, Ears ears)? pitch;
  final AudioAttenuation? attenuation;
}

/// A sound that plays once at a fixed time in every pass of the loop.
typedef Cue = ({
  double time,
  String sound,
  double gain,
  double pitch,
  Vector3 position,
  AudioAttenuation? attenuation,
});

/// Everything there is to hear in a scene that repeats.
final class Soundscape {
  Soundscape({
    required this.seconds,
    required this.recipes,
    required this.ears,
    required this.ambience,
    required List<Cue> cues,
  }) : cues = [...cues]..sort((a, b) => a.time.compareTo(b.time)) {
    for (final name in [
      ...ambience.map((a) => a.sound),
      ...cues.map((c) => c.sound),
    ]) {
      if (!recipes.containsKey(name)) {
        throw ArgumentError.value(name, 'sound', 'Has no recipe');
      }
    }
    if (cues.any((c) => c.time < 0 || c.time >= seconds)) {
      throw ArgumentError('A cue lies outside the loop');
    }
  }

  /// The length of the scene loop.
  final double seconds;

  /// Top-level or static functions, so another isolate can run them.
  final Map<String, Sound Function()> recipes;
  final Ears Function(double seconds) ears;
  final List<Ambience> ambience;
  final List<Cue> cues;
}

/// Follows a [Soundscape] on any [MixingAudioEngine].
final class SoundscapePlayer {
  SoundscapePlayer._(
    this.scape,
    this.engine,
    this._clips,
    this.lead,
    this.fade,
  );

  /// Generates the sounds on another isolate and hands them to [engine].
  /// [lead] starts cues early by that many seconds to make up for the delay
  /// of the audio device. The whole mix rises from silence over [fade].
  static Future<SoundscapePlayer> load(
    Soundscape scape,
    MixingAudioEngine engine, {
    double lead = 0,
    double fade = 1.2,
  }) async {
    final files = await _generate(scape.recipes);
    final clips = {
      for (final MapEntry(:key, :value) in files.entries)
        key: await engine.loadClipFromBytes('$key.wav', value),
    };
    return SoundscapePlayer._(scape, engine, clips, lead, fade);
  }

  // A separate function keeps the closure from capturing the engine.
  static Future<Map<String, Uint8List>> _generate(
    Map<String, Sound Function()> recipes,
  ) => Isolate.run(
    () => {
      for (final MapEntry(:key, :value) in recipes.entries)
        key: value().toWav(),
    },
  );

  final Soundscape scape;
  final MixingAudioEngine engine;
  final Map<String, AudioClip> _clips;
  final double lead, fade;

  /// Gain of the whole mix.
  double volume = 1;
  List<AudioVoice>? _loops;
  double? _last;
  double _heard = 0;

  /// Moves to [seconds], which counts on over several passes of the loop.
  /// Cues that a jump skips stay silent.
  void advance(double seconds) {
    final last = _last, step = last == null ? 0.0 : seconds - last;
    _last = seconds;
    _heard += step.clamp(0, .1);
    final rise = fade <= 0 ? 1.0 : math.min(1.0, _heard / fade);
    engine.masterVolume = volume * rise * rise * (3 - 2 * rise);

    final t = seconds % scape.seconds;
    final ears = scape.ears(t);
    engine.onSyncListener(ears.position, ears.forward, ears.up, ears.velocity);
    _updateLoops(t, ears);
    if (last != null && step > 0 && step < .5) {
      for (final cue in cuesBetween(last + lead, seconds + lead)) {
        engine.playOneShot(
          _clips[cue.sound]!,
          position: cue.position,
          volume: cue.gain,
          pitch: cue.pitch,
          attenuation: cue.attenuation,
        );
      }
    }
    engine.onFrameCommit(step);
  }

  /// The cues after [from], up to and including [to].
  Iterable<Cue> cuesBetween(double from, double to) sync* {
    final length = scape.seconds;
    for (var pass = (from / length).floor(); pass * length <= to; pass++) {
      for (final cue in scape.cues) {
        final at = cue.time + pass * length;
        if (at > from && at <= to) yield cue;
      }
    }
  }

  void _updateLoops(double t, Ears ears) {
    final fresh = _loops == null;
    final loops = _loops ??= [
      for (final a in scape.ambience)
        engine.createVoice(_clips[a.sound]!)
          ..looping = true
          ..priority = AudioPriority.high
          ..setPositional(a.position != null),
    ];
    for (final (i, a) in scape.ambience.indexed) {
      final voice = loops[i]..volume = a.level(t, ears);
      if (a.pitch case final pitch?) voice.pitch = pitch(t, ears);
      if (a.position case final position?) {
        final at = position(t, ears);
        final before = position((t - .01) % scape.seconds, ears);
        final velocity = (at - before) / .01;
        voice.update3d(
          at,
          // A vehicle that returns to its start has not flown there.
          velocity.length > 100 ? Vector3.zero() : velocity,
          a.attenuation ?? AudioAttenuation(),
        );
      }
      if (!fresh) continue;
      // The loops divide the scene, so its second pass sounds like the first.
      final length = _clips[a.sound]!.duration!.inMicroseconds / 1e6;
      voice
        ..start()
        ..seek(Duration(microseconds: (t % length * 1e6).round()));
    }
  }

  void dispose() {
    for (final voice in _loops ?? const <AudioVoice>[]) {
      voice.stop();
    }
    for (final clip in _clips.values) {
      clip.dispose();
    }
  }
}

/// Mixes [duration] seconds of a soundscape in memory, from [start] on. The
/// scene moves on [fps] times a second.
Future<List<Float64List>> renderSoundscape(
  Soundscape scape, {
  double start = 0,
  double? duration,
  double fade = 0,
  int fps = 60,
}) async {
  final engine = OfflineAudioEngine();
  final player = await SoundscapePlayer.load(scape, engine, fade: fade);
  final block = sampleRate ~/ fps;
  final count = ((duration ?? scape.seconds) * fps).round();
  final out = [Float64List(count * block), Float64List(count * block)];
  for (var i = 0; i < count; i++) {
    player.advance(start + i / fps);
    for (final (c, samples) in engine.render(block).indexed) {
      out[c].setAll(i * block, samples);
    }
  }
  player.dispose();
  return out;
}
