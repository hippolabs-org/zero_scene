import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_3d/audio.dart';

import 'mixer.dart';
import 'synth.dart';

/// Mixes in memory instead of playing. Needs no audio device and gives the
/// same samples on every run, for files and tests.
final class OfflineAudioEngine extends MixingAudioEngine {
  @override
  String get backendName => 'offline';

  int _frames = 0;

  @override
  Duration get clock =>
      Duration(microseconds: (_frames * 1e6 / sampleRate).round());

  @override
  Future<AudioClip> loadClip(String assetKey) =>
      throw UnsupportedError('The offline engine only plays generated sounds');

  @override
  Future<AudioClip> loadClipFromBytes(String key, Uint8List bytes) async =>
      _OfflineClip(_decode(bytes));

  @override
  AudioVoice createVoice(AudioClip clip) {
    if (clip is! _OfflineClip || clip.isDisposed) {
      throw StateError('The clip is not available');
    }
    final voice = _OfflineVoice(this, clip);
    voices.add(voice);
    return voice;
  }

  /// The next [frames] samples of the left and right channel. Gains glide
  /// from the previous frame's mix to the current one. Values can exceed 1
  /// when the mix is too loud.
  List<Float64List> render(int frames) {
    final out = [Float64List(frames), Float64List(frames)];
    for (final voice in voices) {
      voice as _OfflineVoice;
      voice._render(out);
    }
    _frames += frames;
    return out;
  }
}

List<Float64List> _decode(Uint8List wav) {
  final data = ByteData.sublistView(wav);
  final channels = data.getUint16(22, Endian.little);
  if (wav.length < 44 ||
      String.fromCharCodes(wav, 36, 40) != 'data' ||
      data.getUint16(34, Endian.little) != 16 ||
      data.getUint32(24, Endian.little) != sampleRate ||
      channels < 1 ||
      channels > 2) {
    throw const FormatException('Expected a WAV file from encodeWav');
  }
  final frames = (wav.length - 44) ~/ (2 * channels);
  return [
    for (var c = 0; c < channels; c++)
      Float64List.fromList([
        for (var i = 0; i < frames; i++)
          data.getInt16(44 + 2 * (i * channels + c), Endian.little) / 32767,
      ]),
  ];
}

final class _OfflineClip extends AudioClip {
  _OfflineClip(this.channels);

  final List<Float64List> channels;
  int get length => channels.first.length;

  @override
  Duration get duration =>
      Duration(microseconds: (length * 1e6 / sampleRate).round());

  @override
  bool isDisposed = false;

  @override
  void dispose() => isDisposed = true;
}

final class _OfflineVoice extends MixVoice {
  _OfflineVoice(this._engine, this._clip);

  final OfflineAudioEngine _engine;
  final _OfflineClip _clip;
  double _at = 0;
  bool _started = false, _done = false;
  double _rate = 1;
  (double, double)? _gains;
  late (double, double) _target;

  @override
  bool get isPlaying => !_done;
  @override
  bool isPaused = true;

  @override
  void start() {
    if (_started || _done) return;
    _started = true;
    isPaused = false;
    commit(_engine.mix(this));
  }

  @override
  void pause() => isPaused = true;
  @override
  void resume() {
    if (_started) isPaused = false;
  }

  @override
  void stop() => _done = true;

  @override
  Duration get position =>
      Duration(microseconds: (_at * 1e6 / sampleRate).round());
  @override
  void seek(Duration position) =>
      _at = position.inMicroseconds * sampleRate / 1e6 % _clip.length;

  @override
  void commit(VoiceMix mix) {
    final (left, right) = panGains(mix.pan);
    _target = (mix.gain * left, mix.gain * right);
    _rate = mix.rate;
  }

  void _render(List<Float64List> out) {
    if (isPaused || _done || _clip.isDisposed) return;
    final from = _gains ?? _target, to = _target;
    final frames = out.first.length, length = _clip.length;
    final left = _clip.channels.first, right = _clip.channels.last;
    for (var i = 0; i < frames; i++) {
      if (_at >= length) {
        if (!isLooping) {
          _done = true;
          break;
        }
        _at -= length;
      }
      final k = _at.floor(), u = _at - k;
      final next = k + 1 < length ? k + 1 : (isLooping ? 0 : k);
      // SoLoud eases gain changes over one buffer as well.
      final f = math.min(1, i / frames);
      out[0][i] +=
          (left[k] + (left[next] - left[k]) * u) *
          (from.$1 + (to.$1 - from.$1) * f);
      out[1][i] +=
          (right[k] + (right[next] - right[k]) * u) *
          (from.$2 + (to.$2 - from.$2) * f);
      _at += _rate;
    }
    _gains = to;
  }
}
