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

/// 4-point normalized quadrilateral (0.0 to 1.0) for perspective cropping.
class CropQuad {
  const CropQuad({
    required this.topLeft,
    required this.topRight,
    required this.bottomRight,
    required this.bottomLeft,
  });

  static const full = CropQuad(
    topLeft: Offset(0, 0),
    topRight: Offset(1, 0),
    bottomRight: Offset(1, 1),
    bottomLeft: Offset(0, 1),
  );

  factory CropQuad.fromRect(NormalizedRect r) => CropQuad(
        topLeft: Offset(r.left, r.top),
        topRight: Offset(r.left + r.width, r.top),
        bottomRight: Offset(r.left + r.width, r.top + r.height),
        bottomLeft: Offset(r.left, r.top + r.height),
      );

  final Offset topLeft;
  final Offset topRight;
  final Offset bottomRight;
  final Offset bottomLeft;

  CropQuad copyWith({
    Offset? topLeft,
    Offset? topRight,
    Offset? bottomRight,
    Offset? bottomLeft,
  }) {
    return CropQuad(
      topLeft: topLeft ?? this.topLeft,
      topRight: topRight ?? this.topRight,
      bottomRight: bottomRight ?? this.bottomRight,
      bottomLeft: bottomLeft ?? this.bottomLeft,
    );
  }

  Map<String, dynamic> toJson() => {
        'topLeft': {'x': topLeft.dx, 'y': topLeft.dy},
        'topRight': {'x': topRight.dx, 'y': topRight.dy},
        'bottomRight': {'x': bottomRight.dx, 'y': bottomRight.dy},
        'bottomLeft': {'x': bottomLeft.dx, 'y': bottomLeft.dy},
      };

  factory CropQuad.fromJson(Map<String, dynamic> json) {
    Offset readPt(String key) {
      final m = json[key] as Map<String, dynamic>;
      return Offset((m['x'] as num).toDouble(), (m['y'] as num).toDouble());
    }

    return CropQuad(
      topLeft: readPt('topLeft'),
      topRight: readPt('topRight'),
      bottomRight: readPt('bottomRight'),
      bottomLeft: readPt('bottomLeft'),
    );
  }
}

/// A recognized OCR line with its normalized bounding box and text offsets.
class OcrLine {
  const OcrLine({
    required this.text,
    required this.startOffset,
    required this.endOffset,
    required this.box,
    this.polygon,
  });

  final String text;
  final int startOffset;
  final int endOffset;
  final NormalizedRect box;
  final List<Offset>? polygon;

  Map<String, dynamic> toJson() => {
        'text': text,
        'startOffset': startOffset,
        'endOffset': endOffset,
        'box': box.toJson(),
        if (polygon != null)
          'polygon': polygon!.map((p) => {'x': p.dx, 'y': p.dy}).toList(),
      };

  factory OcrLine.fromJson(Map<String, dynamic> json) {
    final rawPoly = json['polygon'] as List<dynamic>?;
    return OcrLine(
      text: json['text'] as String,
      startOffset: json['startOffset'] as int,
      endOffset: json['endOffset'] as int,
      box: NormalizedRect.fromJson(json['box'] as Map<String, dynamic>),
      polygon: rawPoly
          ?.map(
            (p) => Offset(
              ((p as Map<String, dynamic>)['x'] as num).toDouble(),
              (p['y'] as num).toDouble(),
            ),
          )
          .toList(),
    );
  }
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

/// A structured document layout block (e.g. title, text, header, table, formula).
class LayoutBlock {
  const LayoutBlock({
    required this.type,
    required this.readingOrder,
    required this.box,
    this.text = '',
    this.html,
    this.latex,
  });

  final String type;
  final int readingOrder;
  final NormalizedRect box;
  final String text;
  final String? html;
  final String? latex;

  bool get isSkippableNoise =>
      type == 'header' || type == 'footer' || type == 'page_number';

  Map<String, dynamic> toJson() => {
        'type': type,
        'readingOrder': readingOrder,
        'box': box.toJson(),
        'text': text,
        if (html != null) 'html': html,
        if (latex != null) 'latex': latex,
      };

  factory LayoutBlock.fromJson(Map<String, dynamic> json) {
    return LayoutBlock(
      type: (json['type'] as String?) ?? 'text',
      readingOrder: (json['readingOrder'] as num?)?.toInt() ?? 0,
      box: NormalizedRect.fromJson(json['box'] as Map<String, dynamic>),
      text: (json['text'] as String?) ?? '',
      html: json['html'] as String?,
      latex: json['latex'] as String?,
    );
  }
}

/// A single captured page inside a multi-page [ScanProject].
class ScanPage {
  ScanPage({
    required this.id,
    required this.pageIndex,
    required this.originalImagePath,
    this.cropRect = NormalizedRect.full,
    CropQuad? cropQuad,
    this.blackouts = const [],
    this.processedImagePath,
    this.recognizedText = '',
    this.ocrLines = const [],
    this.layoutBlocks = const [],
  }) : cropQuad = cropQuad ?? CropQuad.fromRect(cropRect);

  final String id;
  final int pageIndex;
  final String originalImagePath;
  final NormalizedRect cropRect;
  final CropQuad cropQuad;
  final List<BlackoutStroke> blackouts;
  final String? processedImagePath;
  final String recognizedText;
  final List<OcrLine> ocrLines;
  final List<LayoutBlock> layoutBlocks;

  ScanPage copyWith({
    int? pageIndex,
    NormalizedRect? cropRect,
    CropQuad? cropQuad,
    List<BlackoutStroke>? blackouts,
    String? processedImagePath,
    String? recognizedText,
    List<OcrLine>? ocrLines,
    List<LayoutBlock>? layoutBlocks,
  }) {
    return ScanPage(
      id: id,
      pageIndex: pageIndex ?? this.pageIndex,
      originalImagePath: originalImagePath,
      cropRect: cropRect ?? this.cropRect,
      cropQuad: cropQuad ?? this.cropQuad,
      blackouts: blackouts ?? this.blackouts,
      processedImagePath: processedImagePath ?? this.processedImagePath,
      recognizedText: recognizedText ?? this.recognizedText,
      ocrLines: ocrLines ?? this.ocrLines,
      layoutBlocks: layoutBlocks ?? this.layoutBlocks,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'pageIndex': pageIndex,
        'originalImagePath': originalImagePath,
        'cropRect': cropRect.toJson(),
        'cropQuad': cropQuad.toJson(),
        'blackouts': blackouts.map((b) => b.toJson()).toList(),
        'processedImagePath': processedImagePath,
        'recognizedText': recognizedText,
        'ocrLines': ocrLines.map((l) => l.toJson()).toList(),
        if (layoutBlocks.isNotEmpty)
          'layoutBlocks': layoutBlocks.map((b) => b.toJson()).toList(),
      };

  factory ScanPage.fromJson(Map<String, dynamic> json) {
    final rect = NormalizedRect.fromJson(
      json['cropRect'] as Map<String, dynamic>,
    );
    final quadJson = json['cropQuad'] as Map<String, dynamic>?;
    return ScanPage(
      id: json['id'] as String,
      pageIndex: json['pageIndex'] as int,
      originalImagePath: json['originalImagePath'] as String,
      cropRect: rect,
      cropQuad:
          quadJson != null ? CropQuad.fromJson(quadJson) : CropQuad.fromRect(rect),
      blackouts: (json['blackouts'] as List<dynamic>)
          .map((b) => BlackoutStroke.fromJson(b as Map<String, dynamic>))
          .toList(),
      processedImagePath: json['processedImagePath'] as String?,
      recognizedText: (json['recognizedText'] as String?) ?? '',
      ocrLines: (json['ocrLines'] as List<dynamic>?)
              ?.map((l) => OcrLine.fromJson(l as Map<String, dynamic>))
              .toList() ??
          const [],
      layoutBlocks: (json['layoutBlocks'] as List<dynamic>?)
              ?.map((b) => LayoutBlock.fromJson(b as Map<String, dynamic>))
              .toList() ??
          const [],
    );
  }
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
