import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

final preferencesServiceProvider = Provider<PreferencesService>((ref) {
  throw UnimplementedError('Must be overridden in ProviderScope');
});

class PreferencesService {
  PreferencesService(this._prefs);

  final SharedPreferences _prefs;

  static const _ocrLanguageKey = 'ocr_language';
  static const _useBestModelKey = 'use_best_ocr_model';
  static const _useOnnxGpuKey = 'use_onnx_gpu_ocr';
  static const _ttsSpeedKey = 'tts_speed';
  static const _localeCodeKey = 'locale_code';
  static const _skipLayoutNoiseKey = 'skip_layout_noise';
  static const _selectedOnnxPackIdKey = 'selected_onnx_pack_id';
  static const _selectedOnnxDetPackIdKey = 'selected_onnx_det_pack_id';
  static const _inferenceLoggingKey = 'inference_logging_enabled';

  String get ocrLanguage => _prefs.getString(_ocrLanguageKey) ?? 'ben+eng';
  Future<void> setOcrLanguage(String lang) =>
      _prefs.setString(_ocrLanguageKey, lang);

  bool get useBestOcrModel => _prefs.getBool(_useBestModelKey) ?? false;
  Future<void> setUseBestOcrModel(bool value) =>
      _prefs.setBool(_useBestModelKey, value);

  bool get useOnnxGpuOcr => _prefs.getBool(_useOnnxGpuKey) ?? false;
  Future<void> setUseOnnxGpuOcr(bool value) =>
      _prefs.setBool(_useOnnxGpuKey, value);

  double get ttsSpeed => _prefs.getDouble(_ttsSpeedKey) ?? 1.0;
  Future<void> setTtsSpeed(double speed) =>
      _prefs.setDouble(_ttsSpeedKey, speed);

  String? get localeCode => _prefs.getString(_localeCodeKey);
  Future<void> setLocaleCode(String? code) => code == null
      ? _prefs.remove(_localeCodeKey)
      : _prefs.setString(_localeCodeKey, code);

  bool get skipLayoutNoise => _prefs.getBool(_skipLayoutNoiseKey) ?? true;
  Future<void> setSkipLayoutNoise(bool value) =>
      _prefs.setBool(_skipLayoutNoiseKey, value);

  /// User-selected ONNX recognizer pack id (e.g. `ben_eng_v3`); null means
  /// use the default recognizer chosen by OcrModelManager.
  String? get selectedOnnxPackId => _prefs.getString(_selectedOnnxPackIdKey);
  Future<void> setSelectedOnnxPackId(String? packId) => packId == null
      ? _prefs.remove(_selectedOnnxPackIdKey)
      : _prefs.setString(_selectedOnnxPackIdKey, packId);

  /// User-selected ONNX detector pack id; null means auto-select the
  /// highest-version installed detector pack.
  String? get selectedOnnxDetPackId =>
      _prefs.getString(_selectedOnnxDetPackIdKey);
  Future<void> setSelectedOnnxDetPackId(String? packId) => packId == null
      ? _prefs.remove(_selectedOnnxDetPackIdKey)
      : _prefs.setString(_selectedOnnxDetPackIdKey, packId);

  /// Whether a plain-text inference log is written per OCR session.
  /// Off by default; existing log files are kept when toggled off.
  bool get inferenceLoggingEnabled =>
      _prefs.getBool(_inferenceLoggingKey) ?? false;
  Future<void> setInferenceLoggingEnabled(bool value) =>
      _prefs.setBool(_inferenceLoggingKey, value);
}
