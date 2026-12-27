/// On-device Offline Myanmar Neural TTS (Nara Mini v1 Kokoro ONNX) for Flutter.
library;

import 'dart:async';

import 'package:flutter/services.dart';

class NaraVoiceInfo {
  const NaraVoiceInfo({required this.id, required this.label, required this.ready});

  final String id;
  final String label;
  final bool ready;

  factory NaraVoiceInfo.fromMap(Map<Object?, Object?> map) => NaraVoiceInfo(
        id: map['id'] as String,
        label: map['label'] as String,
        ready: map['ready'] as bool? ?? false,
      );
}

class NaraDownloadProgress {
  const NaraDownloadProgress({
    required this.voice,
    required this.file,
    required this.done,
    required this.total,
  });

  final String voice;
  final String file;
  final int done;
  final int total;

  double get fraction => total <= 0 ? 0 : (done / total).clamp(0.0, 1.0);

  factory NaraDownloadProgress.fromMap(Map<Object?, Object?> map) => NaraDownloadProgress(
        voice: map['voice'] as String? ?? '',
        file: map['file'] as String? ?? '',
        done: (map['done'] as num?)?.toInt() ?? 0,
        total: (map['total'] as num?)?.toInt() ?? 0,
      );
}

class NaraSpeech {
  const NaraSpeech({
    required this.path,
    required this.durationMs,
    required this.elapsedMs,
    required this.phonemes,
  });

  final String path;
  final int durationMs;
  final int elapsedMs;
  final String phonemes;

  factory NaraSpeech.fromMap(Map<Object?, Object?> map) => NaraSpeech(
        path: map['path'] as String,
        durationMs: (map['durationMs'] as num).toInt(),
        elapsedMs: (map['elapsedMs'] as num).toInt(),
        phonemes: map['phonemes'] as String? ?? '',
      );
}

class NaraTts {
  static const MethodChannel _channel = MethodChannel('dev.amkyaw.nara/tts');
  static final StreamController<NaraDownloadProgress> _progress =
      StreamController<NaraDownloadProgress>.broadcast();
  static bool _hooked = false;
  static String? _loadedVoice;

  static void _hook() {
    if (_hooked) return;
    _hooked = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'downloadProgress') {
        _progress.add(NaraDownloadProgress.fromMap(call.arguments as Map<Object?, Object?>));
      }
      return null;
    });
  }

  static Stream<NaraDownloadProgress> get downloadProgress {
    _hook();
    return _progress.stream;
  }

  static Future<List<NaraVoiceInfo>> voices() async {
    _hook();
    final raw = await _channel.invokeListMethod<Object?>('voices') ?? const [];
    return raw.whereType<Map<Object?, Object?>>().map(NaraVoiceInfo.fromMap).toList(growable: false);
  }

  static Future<bool> download(String voice) async {
    _hook();
    return await _channel.invokeMethod<bool>('download', {'voice': voice}) ?? false;
  }

  static Future<void> ensureReady(
    String voice, {
    int threads = 4,
    void Function(String msg)? onStatus,
  }) async {
    _hook();
    final list = await voices();
    final info = list.where((v) => v.id == voice).firstOrNull;
    if (info == null || !info.ready) {
      final sub = downloadProgress.listen((p) {
        if (p.voice == voice && p.total > 0) {
          final pct = (p.fraction * 100).round();
          onStatus?.call('📥 Nara Offline Voice ($voice) ဒေါင်းနေပါတယ် ($pct%)...');
        }
      });
      try {
        onStatus?.call('📥 Nara Offline Voice ($voice) ပထမဆုံးအကြိမ် ဒေါင်းနေပါတယ်...');
        await download(voice);
      } finally {
        await sub.cancel();
      }
    }
    if (_loadedVoice != voice) {
      onStatus?.call('🎙 Nara Offline Engine ($voice) ဖွင့်နေပါတယ်...');
      await _channel.invokeMethod<void>('initialize', {
        'voice': voice,
        'threads': threads,
        'normalizeNumbers': true,
      });
      _loadedVoice = voice;
    }
  }

  static Future<NaraSpeech> synthesize(
    String text, {
    double speed = 1.0,
    String? voice,
  }) async {
    _hook();
    final args = <String, dynamic>{
      'text': text,
      'speed': speed,
      if (voice != null) 'voice': voice,
    };
    final map = await _channel.invokeMapMethod<Object?, Object?>('synthesize', args);
    if (map == null) throw StateError('Nara synthesis returned no result');
    return NaraSpeech.fromMap(map);
  }
}
