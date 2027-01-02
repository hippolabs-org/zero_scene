import 'dart:math' as math;

import 'package:scene_3d/audio.dart';
import 'package:vector_math/vector_math.dart';

/// What a backend needs to play one voice: a gain, a left-right position from
/// -1 to 1, and a playback rate.
typedef VoiceMix = ({double gain, double pan, double rate});

/// Gain of the left and right channel for a pan, at constant power. This is
/// SoLoud's pan law, which plays a centred sound at .707 on both sides.
(double, double) panGains(double pan) {
  final a = (pan.clamp(-1.0, 1.0) + 1) * math.pi / 4;
  return (math.cos(a), math.sin(a));
}

/// An [AudioEngine] that works out distance, direction and Doppler shift
/// itself and leaves a backend with plain voices. Every backend then places a
/// sound in the same way, including the one that renders files.
///
/// Mount it in a Scene like any other engine, or call [follow] once per frame
/// in a renderer that has no Scene.
abstract class MixingAudioEngine extends AudioEngine {
  @override
  final AudioBus masterBus = MixBus('master', null);

  final _ear = Vector3.zero(), _velocity = Vector3.zero();
  final _right = Vector3(1, 0, 0);

  @override
  AudioBus onCreateBus(String name, AudioBus parent) => MixBus(name, parent);

  /// Every live voice. A finished voice leaves the list on the next commit.
  final List<MixVoice> voices = [];

  void follow({
    required Vector3 position,
    required Vector3 forward,
    required Vector3 up,
    required Vector3 velocity,
    double deltaSeconds = 0,
  }) {
    onSyncListener(position, forward, up, velocity);
    onFrameCommit(deltaSeconds);
  }

  @override
  void onSyncListener(
    Vector3 position,
    Vector3 forward,
    Vector3 up,
    Vector3 velocity,
  ) {
    _ear.setFrom(position);
    _velocity.setFrom(velocity);
    _right.setFrom(forward.cross(up)..normalize());
  }

  @override
  void onFrameCommit(double deltaSeconds) {
    voices.removeWhere((voice) => !voice.isPlaying);
    for (final voice in voices) {
      voice.commit(mix(voice));
    }
  }

  VoiceMix mix(MixVoice voice) {
    var gain = voice.volume;
    for (
      AudioBus? bus = voice.bus ?? masterBus;
      bus != null;
      bus = bus.parent
    ) {
      gain *= bus.volume;
    }
    if (!voice.positional) {
      return (gain: gain, pan: voice.pan, rate: voice.pitch);
    }
    final a = voice.attenuation;
    final offset = voice.position3d - _ear;
    final distance = offset.length;
    final direction = distance > 1e-6 ? offset / distance : Vector3.zero();
    // A source closer than its minimum distance surrounds the listener.
    final width = math.min(1, distance / a.minDistance);
    return (
      gain: gain * attenuate(a, distance),
      pan: .9 * width * direction.dot(_right),
      rate: voice.pitch * _doppler(voice, direction),
    );
  }

  double _doppler(MixVoice voice, Vector3 direction) {
    final factor = voice.attenuation.dopplerFactor;
    if (factor == 0) return 1;
    // Positive towards each other.
    final listener = factor * _velocity.dot(direction);
    final source = -factor * voice.velocity.dot(direction);
    final limit = .8 * soundSpeed;
    return ((soundSpeed + listener.clamp(-limit, limit)) /
            (soundSpeed - source.clamp(-limit, limit)))
        .clamp(.5, 2);
  }
}

/// Volume left at [distance], following SoLoud's models.
double attenuate(AudioAttenuation a, double distance) {
  final d = distance.clamp(a.minDistance, a.maxDistance);
  return switch (a.rolloff) {
    AudioRolloff.none => 1,
    AudioRolloff.inverse =>
      a.minDistance / (a.minDistance + a.rolloffFactor * (d - a.minDistance)),
    AudioRolloff.linear =>
      1 -
          a.rolloffFactor *
              (d - a.minDistance) /
              (a.maxDistance - a.minDistance),
    AudioRolloff.exponential => math.pow(d / a.minDistance, -a.rolloffFactor),
  }.toDouble().clamp(0, 1);
}

final class MixBus extends AudioBus {
  MixBus(this.name, this.parent);

  @override
  final String name;
  @override
  final AudioBus? parent;
  @override
  double volume = 1;
}

abstract class MixVoice extends AudioVoice {
  @override
  double volume = 1;
  @override
  double pitch = 1;
  @override
  double pan = 0;

  bool isLooping = false;
  @override
  set looping(bool value) => isLooping = value;

  AudioBus? bus;
  @override
  void setBus(AudioBus? bus) => this.bus = bus;

  bool positional = false;
  @override
  void setPositional(bool positional) => this.positional = positional;

  final position3d = Vector3.zero(), velocity = Vector3.zero();
  AudioAttenuation attenuation = AudioAttenuation();

  @override
  void update3d(
    Vector3 position,
    Vector3 velocity,
    AudioAttenuation attenuation,
  ) {
    position3d.setFrom(position);
    this.velocity.setFrom(velocity);
    this.attenuation = attenuation;
  }

  /// Applies this frame's mix.
  void commit(VoiceMix mix);
}
