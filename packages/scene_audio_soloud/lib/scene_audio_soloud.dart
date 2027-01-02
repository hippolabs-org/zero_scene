/// Plays Scene audio through SoLoud on the Dart VM.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:scene_3d/audio.dart';
import 'package:scene_audio/scene_audio.dart';
import 'package:termui_audio/termui_audio.dart' as soloud;

/// A [MixingAudioEngine] on SoLoud. Uses the build of SoLoud from
/// `termui_audio`, which needs no Flutter.
final class SoloudVmEngine extends MixingAudioEngine {
  SoloudVmEngine._(this._device);

  /// Opens the default output. Throws when there is none.
  static Future<SoloudVmEngine> open() async {
    final device = soloud.createAudioEngine();
    await device.init(enableVisualization: false);
    return SoloudVmEngine._(device);
  }

  final soloud.TermuiAudioEngine _device;

  /// Seconds from starting a sound to hearing it, roughly: half a buffer of
  /// waiting plus the two that are queued. `termui_audio` fixes the buffer at
  /// 2,048 samples.
  static const latency = 2.5 * 2048 / sampleRate;

  @override
  String get backendName => 'soloud';

  @override
  Future<AudioClip> loadClip(String assetKey) =>
      throw UnsupportedError('Read the asset and use loadClipFromBytes');

  @override
  Future<AudioClip> loadClipFromBytes(String key, Uint8List bytes) async =>
      _Clip(_device, await _device.loadMem(key, bytes));

  @override
  AudioVoice createVoice(AudioClip clip) {
    if (clip is! _Clip || clip.isDisposed) {
      throw StateError('The clip is not available');
    }
    final voice = _Voice(this, clip);
    voices.add(voice);
    return voice;
  }

  /// SoLoud plays this many voices at once. The package can't raise it.
  static const maxVoices = 16;

  /// Voices that SoLoud is playing. The others are too quiet to get one.
  int get activeVoices => _active.length;

  Iterable<_Voice> get _active =>
      voices.cast<_Voice>().where((v) => v._voice != null && !v._done);

  /// Gives SoLoud's voices to the loudest loops. Single sounds keep theirs.
  /// A loop without a voice keeps its place and returns when it is louder.
  @override
  void onFrameCommit(double deltaSeconds) {
    super.onFrameCommit(deltaSeconds);
    final loops = [
      for (final v in voices.cast<_Voice>())
        if (v.isLooping && !v.isPaused) v,
    ];
    final free = maxVoices - _active.where((v) => !v.isLooping).length;
    // The bonus stops two loops of similar level from taking turns.
    double rank(_Voice v) => v._mix.gain * (v._voice == null ? 1 : 1.5);
    loops.sort((a, b) => rank(b).compareTo(rank(a)));
    final heard = loops.take(free).where((v) => v._mix.gain > 1e-5).toSet();
    for (final v in loops) {
      if (!heard.contains(v)) v._park();
    }
    for (final v in heard) {
      v._unpark();
    }
  }

  /// Frees a voice for a single sound by parking a quieter loop.
  bool _makeRoom(double gain) {
    if (activeVoices < maxVoices) return true;
    final loops = _active.where((v) => v.isLooping).toList()
      ..sort((a, b) => a._mix.gain.compareTo(b._mix.gain));
    if (loops.isEmpty || loops.first._mix.gain > gain) return false;
    loops.first._park();
    return true;
  }

  /// Stops everything and closes the output.
  Future<void> close() => _device.dispose();
}

final class _Clip extends AudioClip {
  _Clip(this._device, this.buffer)
    : duration = _device.getBufferDuration(buffer);

  final soloud.TermuiAudioEngine _device;
  final soloud.AudioBuffer buffer;
  @override
  final Duration duration;
  @override
  bool isDisposed = false;

  @override
  void dispose() {
    if (isDisposed) return;
    isDisposed = true;
    unawaited(_device.disposeBuffer(buffer));
  }
}

final class _Voice extends MixVoice {
  _Voice(this._engine, this._clip);

  final SoloudVmEngine _engine;
  final _Clip _clip;
  soloud.AudioVoice? _voice;
  bool _started = false, _done = false;
  VoiceMix _mix = (gain: 0, pan: 0, rate: 1);
  VoiceMix? _sent;

  // Where a parked loop was, and for how long it has been parked.
  Duration _parkedAt = Duration.zero;
  final _parked = Stopwatch();

  soloud.TermuiAudioEngine get _device => _engine._device;

  @override
  bool get isPlaying => !_done;
  @override
  bool isPaused = true;

  @override
  void start() {
    if (_started || _done) return;
    _started = true;
    isPaused = false;
    _mix = _engine.mix(this);
    // Without a voice a loop waits for its turn. A single sound is dropped.
    if (_engine._makeRoom(_mix.gain)) {
      _unpark();
    } else if (isLooping) {
      _parked.start();
    } else {
      _done = true;
    }
  }

  void _unpark() {
    if (_voice != null || _done) return;
    final at = position;
    final voice = _device.play(_clip.buffer, loop: isLooping, paused: true);
    _voice = voice;
    unawaited(
      voice.completed.then((_) {
        // Parking also ends the SoLoud voice, but not this one.
        if (identical(_voice, voice)) _done = true;
      }),
    );
    _parked.reset();
    _parked.stop();
    _sent = null;
    _send();
    if (at > Duration.zero) _device.seek(voice, at);
    _device.setPaused(voice, isPaused);
  }

  void _park() {
    final voice = _voice;
    if (voice == null || _done) return;
    _parkedAt = position;
    _voice = null;
    _device.stop(voice);
    _parked.start();
  }

  @override
  void pause() => _pause(true);
  @override
  void resume() => _pause(false);

  void _pause(bool value) {
    if (!_started || _done) return;
    isPaused = value;
    if (_voice case final voice?) {
      _device.setPaused(voice, value);
    } else {
      value ? _parked.stop() : _parked.start();
    }
  }

  @override
  void stop() {
    if (_voice case final voice? when !_done) _device.stop(voice);
    _done = true;
  }

  @override
  Duration get position {
    if (_done) return Duration.zero;
    if (_voice case final voice?) return _device.getVoicePosition(voice);
    final length = _clip.duration.inMicroseconds;
    if (length == 0) return Duration.zero;
    return Duration(
      microseconds: (_parkedAt + _parked.elapsed).inMicroseconds % length,
    );
  }

  @override
  void seek(Duration position) {
    if (_done) return;
    if (_voice case final voice?) {
      _device.seek(voice, position);
    } else {
      _parkedAt = position;
      _parked.reset();
    }
  }

  @override
  void commit(VoiceMix mix) {
    _mix = mix;
    if (_voice != null && !_done) _send();
  }

  void _send() {
    final voice = _voice!, mix = _mix, sent = _sent;
    if (sent?.gain != mix.gain) _device.setVoiceVolume(voice, mix.gain);
    if (sent?.pan != mix.pan) _device.setVoicePan(voice, mix.pan);
    if (sent?.rate != mix.rate) _device.setRelativePlaySpeed(voice, mix.rate);
    _sent = mix;
  }
}
