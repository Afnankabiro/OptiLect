import 'dart:convert';

/// Preprocessing configuration for an ONNX text recognition model.
class RecPreprocessConfig {
  const RecPreprocessConfig({
    this.inputHeight = 64,
    this.maxWidth = 1024,
    this.mean = const [0.485, 0.456, 0.406],
    this.std = const [0.229, 0.224, 0.225],
    this.spaceAtEnd = true,
    this.useBanglaCleanup = true,
  });

  final int inputHeight;
  final int maxWidth;
  final List<double> mean;
  final List<double> std;
  final bool spaceAtEnd;
  final bool useBanglaCleanup;

  factory RecPreprocessConfig.fromJson(Map<String, dynamic> json) {
    return RecPreprocessConfig(
      inputHeight: (json['inputHeight'] as num?)?.toInt() ?? 64,
      maxWidth: (json['maxWidth'] as num?)?.toInt() ?? 1024,
      mean: _parseFloatList(json['mean'], const [0.485, 0.456, 0.406]),
      std: _parseFloatList(json['std'], const [0.229, 0.224, 0.225]),
      spaceAtEnd: json['spaceAtEnd'] as bool? ?? true,
      useBanglaCleanup: json['useBanglaCleanup'] as bool? ?? true,
    );
  }

  Map<String, dynamic> toJson() => {
        'inputHeight': inputHeight,
        'maxWidth': maxWidth,
        'mean': mean,
        'std': std,
        'spaceAtEnd': spaceAtEnd,
        'useBanglaCleanup': useBanglaCleanup,
      };
}

/// Preprocessing configuration for an ONNX text detection model.
class DetPreprocessConfig {
  const DetPreprocessConfig({
    this.maxSide = 1280,
    this.mean = const [0.485, 0.456, 0.406],
    this.std = const [0.229, 0.224, 0.225],
  });

  final int maxSide;
  final List<double> mean;
  final List<double> std;

  factory DetPreprocessConfig.fromJson(Map<String, dynamic> json) {
    return DetPreprocessConfig(
      maxSide: (json['maxSide'] as num?)?.toInt() ?? 1280,
      mean: _parseFloatList(json['mean'], const [0.485, 0.456, 0.406]),
      std: _parseFloatList(json['std'], const [0.229, 0.224, 0.225]),
    );
  }

  Map<String, dynamic> toJson() => {
        'maxSide': maxSide,
        'mean': mean,
        'std': std,
      };
}

/// Manifest describing an installed or downloadable ONNX OCR model pack.
class OcrPackManifest {
  const OcrPackManifest({
    required this.id,
    required this.name,
    required this.version,
    required this.languages,
    this.detFile,
    this.recFile,
    this.dictFile,
    this.docOriFile,
    this.textlineOriFile,
    this.layoutFile,
    this.recConfig = const RecPreprocessConfig(),
    this.detConfig = const DetPreprocessConfig(),
  });

  final String id;
  final String name;
  final String version;
  final List<String> languages;
  final String? detFile;
  final String? recFile;
  final String? dictFile;
  final String? docOriFile;
  final String? textlineOriFile;
  final String? layoutFile;
  final RecPreprocessConfig recConfig;
  final DetPreprocessConfig detConfig;

  /// All non-null filenames required for this pack to be considered complete.
  List<String> get requiredFiles => [
        if (detFile != null && detFile!.isNotEmpty) detFile!,
        if (recFile != null && recFile!.isNotEmpty) recFile!,
        if (dictFile != null && dictFile!.isNotEmpty) dictFile!,
        if (docOriFile != null && docOriFile!.isNotEmpty) docOriFile!,
        if (textlineOriFile != null && textlineOriFile!.isNotEmpty)
          textlineOriFile!,
        if (layoutFile != null && layoutFile!.isNotEmpty) layoutFile!,
      ];

  bool supportsLanguage(String language) {
    final requested =
        language.split('+').where((l) => l.trim().isNotEmpty).toList();
    if (requested.isEmpty) return true;
    return requested.every(languages.contains);
  }

  factory OcrPackManifest.fromJson(Map<String, dynamic> json) {
    final files = (json['files'] as Map<String, dynamic>?) ?? const {};
    return OcrPackManifest(
      id: json['id'] as String,
      name: json['name'] as String? ?? json['id'] as String,
      version: json['version']?.toString() ?? '1.0.0',
      languages: (json['languages'] as List<dynamic>?)
              ?.map((e) => e.toString())
              .toList() ??
          const [],
      detFile: files['det'] as String?,
      recFile: files['rec'] as String?,
      dictFile: files['dict'] as String?,
      docOriFile: files['docOri'] as String?,
      textlineOriFile: files['textlineOri'] as String?,
      layoutFile: files['layout'] as String?,
      recConfig: json['recConfig'] is Map<String, dynamic>
          ? RecPreprocessConfig.fromJson(
              json['recConfig'] as Map<String, dynamic>,
            )
          : const RecPreprocessConfig(),
      detConfig: json['detConfig'] is Map<String, dynamic>
          ? DetPreprocessConfig.fromJson(
              json['detConfig'] as Map<String, dynamic>,
            )
          : const DetPreprocessConfig(),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'version': version,
        'languages': languages,
        'files': {
          if (detFile != null) 'det': detFile,
          if (recFile != null) 'rec': recFile,
          if (dictFile != null) 'dict': dictFile,
          if (docOriFile != null) 'docOri': docOriFile,
          if (textlineOriFile != null) 'textlineOri': textlineOriFile,
          if (layoutFile != null) 'layout': layoutFile,
        },
        'recConfig': recConfig.toJson(),
        'detConfig': detConfig.toJson(),
      };

  String toPrettyJson() => const JsonEncoder.withIndent('  ').convert(toJson());
}

/// Catalog entry pairing an [OcrPackManifest] with its download base URL or zip URL.
class OcrPackCatalogEntry {
  const OcrPackCatalogEntry({
    required this.manifest,
    required this.baseUrl,
    this.zipUrl,
    this.description = '',
  });

  final OcrPackManifest manifest;
  final String baseUrl;
  final String? zipUrl;
  final String description;
}

List<double> _parseFloatList(dynamic raw, List<double> fallback) {
  if (raw is List && raw.length == 3) {
    return raw.map((e) => (e as num).toDouble()).toList();
  }
  return fallback;
}
