import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_tts/flutter_tts.dart';

final ttsServiceProvider = Provider<TtsService>((ref) {
  final service = TtsService();
  ref.onDispose(service.dispose);
  return service;
});

enum TtsPlaybackState { stopped, playing, paused }

/// Wraps Android's system TextToSpeech engine via `flutter_tts`.
class TtsService {
  TtsService() {
    _tts.setStartHandler(() => _state = TtsPlaybackState.playing);
    _tts.setCompletionHandler(() {
      _state = TtsPlaybackState.stopped;
      onComplete?.call();
    });
    _tts.setCancelHandler(() {
      _state = TtsPlaybackState.stopped;
      onComplete?.call();
    });
    _tts.setPauseHandler(() => _state = TtsPlaybackState.paused);
    _tts.setContinueHandler(() => _state = TtsPlaybackState.playing);
    _tts.setProgressHandler((text, start, end, word) {
      onProgress?.call(start, end);
    });
  }

  final FlutterTts _tts = FlutterTts();
  TtsPlaybackState _state = TtsPlaybackState.stopped;
  double _speed = 1.0;

  void Function(int start, int end)? onProgress;
  VoidCallback? onComplete;

  TtsPlaybackState get state => _state;
  double get speed => _speed;

  static const _ocrToTtsLocale = <String, String>{
    'ben': 'bn-BD',
    'eng': 'en-US',
    'hin': 'hi-IN',
    'ara': 'ar-SA',
    'urd': 'ur-PK',
    'tam': 'ta-IN',
    'fra': 'fr-FR',
    'spa': 'es-ES',
    'deu': 'de-DE',
  };

  /// Maps an OCR language code (e.g. `'hin'`, `'ben+eng'`) to a BCP-47 TTS locale.
  static String localeForOcrLanguage(String ocrLang) {
    final primary = ocrLang.split('+').first.trim();
    return _ocrToTtsLocale[primary] ?? 'en-US';
  }

  /// Sets playback speed in 0.25x steps clamped to [0.5, 2.0].
  Future<double> setSpeed(double nextSpeed) async {
    final stepped = (nextSpeed * 4).round() / 4.0;
    _speed = stepped.clamp(0.5, 2.0);
    await _tts.setSpeechRate((_speed * 0.5).clamp(0.25, 1.0));
    return _speed;
  }

  Future<void> speak(String text, {String? language}) async {
    if (text.trim().isEmpty) return;
    if (language != null) {
      await _tts.setLanguage(language);
    }
    await _tts.speak(text);
  }

  Future<void> pause() async {
    await _tts.pause();
  }

  Future<void> stop() async {
    await _tts.stop();
    _state = TtsPlaybackState.stopped;
  }

  Future<List<dynamic>> getAvailableLanguages() async {
    final langs = await _tts.getLanguages;
    return langs is List ? langs : const [];
  }

  void dispose() {
    _tts.stop();
  }
}
