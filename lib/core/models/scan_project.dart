import 'dart:ui';

/// Normalized rectangle (0.0 to 1.0) representing a region on an image.
class NormalizedRect {
  const NormalizedRect({
    required this.left,
    required this.top,
    required this.width,
    required this.height,
  });

  static const full = NormalizedRect(left: 0, top: 0, width: 1, height: 1);

  final double left;
  final double top;
  final double width;
  final double height;

  Rect toRect() => Rect.fromLTWH(left, top, width, height);

  Map<String, dynamic> toJson() => {
        'left': left,
        'top': top,
        'width': width,
        'height': height,
      };

  factory NormalizedRect.fromJson(Map<String, dynamic> json) => NormalizedRect(
        left: (json['left'] as num).toDouble(),
        top: (json['top'] as num).toDouble(),
        width: (json['width'] as num).toDouble(),
        height: (json['height'] as num).toDouble(),
      );
}

/// A recognized OCR line with its normalized bounding box and text offsets.
class OcrLine {
  const OcrLine({
    required this.text,
    required this.startOffset,
    required this.endOffset,
    required this.box,
  });

  final String text;
  final int startOffset;
  final int endOffset;
  final NormalizedRect box;

  Map<String, dynamic> toJson() => {
        'text': text,
        'startOffset': startOffset,
        'endOffset': endOffset,
        'box': box.toJson(),
      };

  factory OcrLine.fromJson(Map<String, dynamic> json) => OcrLine(
        text: json['text'] as String,
        startOffset: json['startOffset'] as int,
        endOffset: json['endOffset'] as int,
        box: NormalizedRect.fromJson(json['box'] as Map<String, dynamic>),
      );
}

/// A single blackout brush stroke stored in normalized image coordinates (0.0 to 1.0).
class BlackoutStroke {
  const BlackoutStroke({
    required this.points,
    this.strokeWidth = 0.04,
  });

  final List<Offset> points;
  final double strokeWidth;

  Map<String, dynamic> toJson() => {
        'points': points.map((p) => {'x': p.dx, 'y': p.dy}).toList(),
        'strokeWidth': strokeWidth,
      };

  factory BlackoutStroke.fromJson(Map<String, dynamic> json) {
    final rawPoints = json['points'] as List<dynamic>;
    return BlackoutStroke(
      points: rawPoints
          .map((p) => Offset(
                (p['x'] as num).toDouble(),
                (p['y'] as num).toDouble(),
              ))
          .toList(),
      strokeWidth: (json['strokeWidth'] as num?)?.toDouble() ?? 0.04,
    );
  }
}

/// A single captured page inside a multi-page [ScanProject].
class ScanPage {
  const ScanPage({
    required this.id,
    required this.pageIndex,
    required this.originalImagePath,
    this.cropRect = NormalizedRect.full,
    this.blackouts = const [],
    this.processedImagePath,
    this.recognizedText = '',
    this.ocrLines = const [],
  });

  final String id;
  final int pageIndex;
  final String originalImagePath;
  final NormalizedRect cropRect;
  final List<BlackoutStroke> blackouts;
  final String? processedImagePath;
  final String recognizedText;
  final List<OcrLine> ocrLines;

  ScanPage copyWith({
    int? pageIndex,
    NormalizedRect? cropRect,
    List<BlackoutStroke>? blackouts,
    String? processedImagePath,
    String? recognizedText,
    List<OcrLine>? ocrLines,
  }) {
    return ScanPage(
      id: id,
      pageIndex: pageIndex ?? this.pageIndex,
      originalImagePath: originalImagePath,
      cropRect: cropRect ?? this.cropRect,
      blackouts: blackouts ?? this.blackouts,
      processedImagePath: processedImagePath ?? this.processedImagePath,
      recognizedText: recognizedText ?? this.recognizedText,
      ocrLines: ocrLines ?? this.ocrLines,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'pageIndex': pageIndex,
        'originalImagePath': originalImagePath,
        'cropRect': cropRect.toJson(),
        'blackouts': blackouts.map((b) => b.toJson()).toList(),
        'processedImagePath': processedImagePath,
        'recognizedText': recognizedText,
        'ocrLines': ocrLines.map((l) => l.toJson()).toList(),
      };

  factory ScanPage.fromJson(Map<String, dynamic> json) => ScanPage(
        id: json['id'] as String,
        pageIndex: json['pageIndex'] as int,
        originalImagePath: json['originalImagePath'] as String,
        cropRect: NormalizedRect.fromJson(
          json['cropRect'] as Map<String, dynamic>,
        ),
        blackouts: (json['blackouts'] as List<dynamic>)
            .map((b) => BlackoutStroke.fromJson(b as Map<String, dynamic>))
            .toList(),
        processedImagePath: json['processedImagePath'] as String?,
        recognizedText: (json['recognizedText'] as String?) ?? '',
        ocrLines: (json['ocrLines'] as List<dynamic>?)
                ?.map((l) => OcrLine.fromJson(l as Map<String, dynamic>))
                .toList() ??
            const [],
      );
}

/// A saved multi-page scan project shown on the Home library grid.
class ScanProject {
  const ScanProject({
    required this.id,
    required this.title,
    required this.createdAt,
    required this.updatedAt,
    required this.ocrLanguage,
    required this.pages,
  });

  final String id;
  final String title;
  final DateTime createdAt;
  final DateTime updatedAt;
  final String ocrLanguage;
  final List<ScanPage> pages;

  ScanProject copyWith({
    String? title,
    DateTime? updatedAt,
    String? ocrLanguage,
    List<ScanPage>? pages,
  }) {
    return ScanProject(
      id: id,
      title: title ?? this.title,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      ocrLanguage: ocrLanguage ?? this.ocrLanguage,
      pages: pages ?? this.pages,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'createdAt': createdAt.toIso8601String(),
        'updatedAt': updatedAt.toIso8601String(),
        'ocrLanguage': ocrLanguage,
        'pages': pages.map((p) => p.toJson()).toList(),
      };

  factory ScanProject.fromJson(Map<String, dynamic> json) => ScanProject(
        id: json['id'] as String,
        title: json['title'] as String,
        createdAt: DateTime.parse(json['createdAt'] as String),
        updatedAt: DateTime.parse(json['updatedAt'] as String),
        ocrLanguage: (json['ocrLanguage'] as String?) ?? 'ben+eng',
        pages: (json['pages'] as List<dynamic>)
            .map((p) => ScanPage.fromJson(p as Map<String, dynamic>))
            .toList(),
      );
}
