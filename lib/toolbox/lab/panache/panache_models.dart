import 'dart:convert';
import 'dart:typed_data';

// Panache 手写文档模块的模型、枚举、限额与错误定义。
// 服务端接口与参数语义对照 SXP-Simon/Panache v1.25.0（crates/handwriting-server 与 handwriting-core/parameters.rs），
// 本模块仅作为独立的 HTTP 客户端调用接口，不复制任何上游代码。

const panacheMaxTextChars = 100000;
const panachePresetLimit = 20;
const panacheMaxUploadBytes = 20 * 1024 * 1024;
const panacheMaxResultBytes = 64 * 1024 * 1024;

enum PanacheFailure {
  unconfigured,
  unauthorized,
  forbidden,
  queueFull,
  limitExceeded,
  invalidParameter,
  identificationUnreliable,
  cancelled,
  timeout,
  network,
  server,
}

class PanacheException implements Exception {
  const PanacheException(this.failure, this.message, {this.code});
  final PanacheFailure failure;
  final String message;
  final String? code;

  @override
  String toString() => 'PanacheException($failure, $message)';
}

enum PanachePaperPreset {
  lined('lined', '横线纸'),
  blank('blank', '空白纸'),
  grid('grid', '方格纸'),
  dots('dots', '点阵纸'),
  transparent('transparent', '透明墨迹'),
  photo('photo', '纸张照片');

  const PanachePaperPreset(this.id, this.label);
  final String id;
  final String label;

  static PanachePaperPreset parse(Object? value) =>
      values.where((item) => item.id == value).firstOrNull ?? lined;
}

enum PanacheSizePreset {
  a4('a4', 'A4', 2481, 3507),
  a5('a5', 'A5', 1748, 2480),
  letter('letter', '信纸', 1600, 2200),
  note('note', '便签', 1200, 1600);

  const PanacheSizePreset(this.id, this.label, this.width, this.height);
  final String id;
  final String label;
  final int width;
  final int height;

  static PanacheSizePreset parse(Object? value) =>
      values.where((item) => item.id == value).firstOrNull ?? a4;
}

enum PanacheLayoutStyle {
  standard('standard', '标准'),
  homework('homework', '作业');

  const PanacheLayoutStyle(this.id, this.label);
  final String id;
  final String label;

  static PanacheLayoutStyle parse(Object? value) =>
      values.where((item) => item.id == value).firstOrNull ?? standard;
}

enum PanacheMathStyle {
  neat('neat', '工整'),
  loose('loose', '舒展');

  const PanacheMathStyle(this.id, this.label);
  final String id;
  final String label;

  static PanacheMathStyle parse(Object? value) =>
      values.where((item) => item.id == value).firstOrNull ?? neat;
}

enum PanacheLatinFont {
  none('', '跟随主字体'),
  handlee('handlee', 'Handlee'),
  patrickHand('patrick_hand', 'Patrick Hand'),
  indieFlower('indie_flower', 'Indie Flower'),
  kalam('kalam', 'Kalam'),
  shadowsIntoLight('shadows_into_light', 'Shadows');

  const PanacheLatinFont(this.id, this.label);
  final String id;
  final String label;

  static PanacheLatinFont parse(Object? value) =>
      values.where((item) => item.id == value).firstOrNull ?? none;
}

class PanacheInkSwatch {
  const PanacheInkSwatch(this.id, this.label, this.r, this.g, this.b);
  final String id;
  final String label;
  final int r;
  final int g;
  final int b;

  int get argb => 0xFF000000 | (r << 16) | (g << 8) | b;
  String get formFill => '$r,$g,$b,255';
}

const panacheInkSwatches = <PanacheInkSwatch>[
  PanacheInkSwatch('carbon', '炭黑', 24, 24, 28),
  PanacheInkSwatch('blue_black', '蓝黑', 26, 52, 108),
  PanacheInkSwatch('fountain_blue', '钢笔蓝', 30, 86, 178),
  PanacheInkSwatch('teal', '黛青', 32, 86, 82),
  PanacheInkSwatch('crimson', '朱红', 168, 42, 42),
];

enum PanacheExportFormat {
  png('png', '当前页 PNG', 'image/png', 'png'),
  pdf('pdf', '整篇 PDF', 'application/pdf', 'pdf'),
  zip('zip', '全部图片 ZIP', 'application/zip', 'zip');

  const PanacheExportFormat(this.id, this.label, this.mimeType, this.extension);
  final String id;
  final String label;
  final String mimeType;
  final String extension;
}

class PanacheSettings {
  const PanacheSettings({
    this.fontOption,
    this.latinFont = PanacheLatinFont.none,
    this.latinDigits = false,
    this.paper = PanachePaperPreset.lined,
    this.size = PanacheSizePreset.a4,
    this.fontSize = 108,
    this.lineSpacing = 176,
    this.wordSpacing = 2,
    this.leftMargin = 110,
    this.rightMargin = 110,
    this.topMargin = 140,
    this.bottomMargin = 140,
    this.inkId = 'carbon',
    this.inkOpacity = 96,
    this.inkThickness = 0,
    this.inkSoftness = 0,
    this.exportBlurPx = 0,
    this.naturalness = 0.5,
    this.strikethrough = false,
    this.firstLineIndent = false,
    this.englishSpacing = true,
    this.monospaced = false,
    this.gridLayout = false,
    this.guidedRows = false,
    this.autoFormat = true,
    this.layoutStyle = PanacheLayoutStyle.standard,
    this.mathStyle = PanacheMathStyle.neat,
  });

  final String? fontOption;
  final PanacheLatinFont latinFont;
  final bool latinDigits;
  final PanachePaperPreset paper;
  final PanacheSizePreset size;
  final double fontSize;
  final double lineSpacing;
  final double wordSpacing;
  final double leftMargin;
  final double rightMargin;
  final double topMargin;
  final double bottomMargin;
  final String inkId;
  final int inkOpacity;
  final double inkThickness;
  final double inkSoftness;
  final double exportBlurPx;
  // 0.0–1.0 一键控制位移、字号、字距、倾角与墨深随机扰动，避免在手机上堆十几个独立滑杆。
  final double naturalness;
  final bool strikethrough;
  final bool firstLineIndent;
  final bool englishSpacing;
  final bool monospaced;
  final bool gridLayout;
  final bool guidedRows;
  final bool autoFormat;
  final PanacheLayoutStyle layoutStyle;
  final PanacheMathStyle mathStyle;

  PanacheInkSwatch get ink =>
      panacheInkSwatches.where((item) => item.id == inkId).firstOrNull ?? panacheInkSwatches.first;

  static double _stepTenth(double value, double min, double max) =>
      ((value.clamp(min, max) * 10).round()) / 10.0;

  PanacheSettings copyWith({
    String? fontOption,
    bool clearFontOption = false,
    PanacheLatinFont? latinFont,
    bool? latinDigits,
    PanachePaperPreset? paper,
    PanacheSizePreset? size,
    double? fontSize,
    double? lineSpacing,
    double? wordSpacing,
    double? leftMargin,
    double? rightMargin,
    double? topMargin,
    double? bottomMargin,
    String? inkId,
    int? inkOpacity,
    double? inkThickness,
    double? inkSoftness,
    double? exportBlurPx,
    double? naturalness,
    bool? strikethrough,
    bool? firstLineIndent,
    bool? englishSpacing,
    bool? monospaced,
    bool? gridLayout,
    bool? guidedRows,
    bool? autoFormat,
    PanacheLayoutStyle? layoutStyle,
    PanacheMathStyle? mathStyle,
  }) => PanacheSettings(
    fontOption: clearFontOption ? null : (fontOption ?? this.fontOption),
    latinFont: latinFont ?? this.latinFont,
    latinDigits: latinDigits ?? this.latinDigits,
    paper: paper ?? this.paper,
    size: size ?? this.size,
    fontSize: (fontSize ?? this.fontSize).clamp(24, 200),
    lineSpacing: (lineSpacing ?? this.lineSpacing).clamp(32, 360),
    wordSpacing: (wordSpacing ?? this.wordSpacing).clamp(-10, 40),
    leftMargin: (leftMargin ?? this.leftMargin).clamp(0, 600),
    rightMargin: (rightMargin ?? this.rightMargin).clamp(0, 600),
    topMargin: (topMargin ?? this.topMargin).clamp(0, 800),
    bottomMargin: (bottomMargin ?? this.bottomMargin).clamp(0, 800),
    inkId: inkId ?? this.inkId,
    inkOpacity: (inkOpacity ?? this.inkOpacity).clamp(20, 100),
    inkThickness: _stepTenth(inkThickness ?? this.inkThickness, -2, 2),
    inkSoftness: _stepTenth(inkSoftness ?? this.inkSoftness, 0, 2),
    exportBlurPx: _stepTenth(exportBlurPx ?? this.exportBlurPx, 0, 2),
    naturalness: (naturalness ?? this.naturalness).clamp(0, 1),
    strikethrough: strikethrough ?? this.strikethrough,
    firstLineIndent: firstLineIndent ?? this.firstLineIndent,
    englishSpacing: englishSpacing ?? this.englishSpacing,
    monospaced: monospaced ?? this.monospaced,
    gridLayout: gridLayout ?? this.gridLayout,
    guidedRows: guidedRows ?? this.guidedRows,
    autoFormat: autoFormat ?? this.autoFormat,
    layoutStyle: layoutStyle ?? this.layoutStyle,
    mathStyle: mathStyle ?? this.mathStyle,
  );

  // 按 Panache crates/handwriting-core/src/parameters.rs 的 Parameters::from_form 序列化表单字段。
  Map<String, String> toFormFields({
    required String text,
    required bool preview,
    required bool fullPreview,
    required bool pdfSave,
    required bool hasPhotoBackground,
    int? previewPage,
    String? fallbackFont,
  }) {
    final level = naturalness.clamp(0.0, 1.0);
    final effectiveFont = fontOption ?? fallbackFont;
    final safeLineSpacing = lineSpacing < fontSize + 8 ? fontSize + 8 : lineSpacing;
    final safeThickness = _stepTenth(inkThickness, -2, 2);
    final safeSoftness = _stepTenth(inkSoftness, 0, 2);
    final safeBlur = _stepTenth(exportBlurPx, 0, 2);
    final fields = <String, String>{
      'text': text,
      'font_size': fontSize.round().toString(),
      'line_spacing': safeLineSpacing.round().toString(),
      'word_spacing': wordSpacing.round().toString(),
      'left_margin': leftMargin.round().toString(),
      'right_margin': rightMargin.round().toString(),
      'top_margin': topMargin.round().toString(),
      'bottom_margin': bottomMargin.round().toString(),
      'line_spacing_sigma': (level * 2.0).toStringAsFixed(2),
      'font_size_sigma': (level * 3.0).toStringAsFixed(2),
      'word_spacing_sigma': (level * 2.5).toStringAsFixed(2),
      'perturb_x_sigma': (level * 4.0).toStringAsFixed(2),
      'perturb_y_sigma': (level * 4.0).toStringAsFixed(2),
      'perturb_theta_sigma': (level * 0.08).toStringAsFixed(3),
      'ink_depth_sigma': (level * 36.0).toStringAsFixed(1),
      'strikethrough_probability': strikethrough ? '0.005' : '0',
      'fill': ink.formFill,
      'ink_opacity': inkOpacity.toString(),
      'ink_thickness': safeThickness.toStringAsFixed(1),
      'ink_softness': safeSoftness.toStringAsFixed(1),
      'layout_style': layoutStyle.id,
      'math_writing_style': mathStyle.id,
      'first_line_indent': firstLineIndent.toString(),
      'enableEnglishSpacing': englishSpacing.toString(),
      'monospaced': monospaced.toString(),
      'grid_layout': (paper == PanachePaperPreset.grid && gridLayout).toString(),
      'preview': preview.toString(),
      'full_preview': fullPreview.toString(),
      'pdf_save': pdfSave.toString(),
    };
    if (effectiveFont != null && effectiveFont.isNotEmpty) {
      fields['font_option'] = effectiveFont;
    }
    if (latinFont != PanacheLatinFont.none) {
      fields['latin_font_option'] = latinFont.id;
      fields['digit_font'] = latinDigits ? 'latin' : 'primary';
    }
    if (safeBlur > 0) {
      fields['export_blur_px'] = safeBlur.toStringAsFixed(1);
    }
    if (previewPage != null && preview && fullPreview && !pdfSave) {
      fields['preview_page'] = previewPage.toString();
    }
    if (paper == PanachePaperPreset.photo && hasPhotoBackground) {
      fields['background_ruled'] = guidedRows.toString();
    } else {
      fields['width'] = size.width.toString();
      fields['height'] = size.height.toString();
      switch (paper) {
        case PanachePaperPreset.lined:
          fields['isUnderlined'] = 'true';
        case PanachePaperPreset.grid:
          fields['paper_pattern'] = 'grid';
        case PanachePaperPreset.dots:
          fields['paper_pattern'] = 'dots';
        case PanachePaperPreset.transparent:
          fields['transparent_background'] = 'true';
        case PanachePaperPreset.blank:
        case PanachePaperPreset.photo:
          break;
      }
    }
    return fields;
  }

  Map<String, Object?> toJson() => {
    'fontOption': fontOption,
    'latinFont': latinFont.id,
    'latinDigits': latinDigits,
    'paper': paper.id,
    'size': size.id,
    'fontSize': fontSize,
    'lineSpacing': lineSpacing,
    'wordSpacing': wordSpacing,
    'leftMargin': leftMargin,
    'rightMargin': rightMargin,
    'topMargin': topMargin,
    'bottomMargin': bottomMargin,
    'inkId': inkId,
    'inkOpacity': inkOpacity,
    'inkThickness': inkThickness,
    'inkSoftness': inkSoftness,
    'exportBlurPx': exportBlurPx,
    'naturalness': naturalness,
    'strikethrough': strikethrough,
    'firstLineIndent': firstLineIndent,
    'englishSpacing': englishSpacing,
    'monospaced': monospaced,
    'gridLayout': gridLayout,
    'guidedRows': guidedRows,
    'autoFormat': autoFormat,
    'layoutStyle': layoutStyle.id,
    'mathStyle': mathStyle.id,
  };

  static PanacheSettings fromJson(Object? raw) {
    if (raw is! Map) return const PanacheSettings();
    double numOr(String key, double fallback) => (raw[key] as num?)?.toDouble() ?? fallback;
    bool boolOr(String key, bool fallback) => raw[key] is bool ? raw[key] as bool : fallback;
    return const PanacheSettings().copyWith(
      fontOption: raw['fontOption'] is String && (raw['fontOption'] as String).isNotEmpty
          ? raw['fontOption'] as String
          : null,
      latinFont: PanacheLatinFont.parse(raw['latinFont']),
      latinDigits: boolOr('latinDigits', false),
      paper: PanachePaperPreset.parse(raw['paper']),
      size: PanacheSizePreset.parse(raw['size']),
      fontSize: numOr('fontSize', 108),
      lineSpacing: numOr('lineSpacing', 176),
      wordSpacing: numOr('wordSpacing', 2),
      leftMargin: numOr('leftMargin', 110),
      rightMargin: numOr('rightMargin', 110),
      topMargin: numOr('topMargin', 140),
      bottomMargin: numOr('bottomMargin', 140),
      inkId: raw['inkId'] is String ? raw['inkId'] as String : 'carbon',
      inkOpacity: (raw['inkOpacity'] as num?)?.round() ?? 96,
      inkThickness: numOr('inkThickness', 0),
      inkSoftness: numOr('inkSoftness', 0),
      exportBlurPx: numOr('exportBlurPx', 0),
      naturalness: numOr('naturalness', 0.5),
      strikethrough: boolOr('strikethrough', false),
      firstLineIndent: boolOr('firstLineIndent', false),
      englishSpacing: boolOr('englishSpacing', true),
      monospaced: boolOr('monospaced', false),
      gridLayout: boolOr('gridLayout', false),
      guidedRows: boolOr('guidedRows', false),
      autoFormat: boolOr('autoFormat', true),
      layoutStyle: PanacheLayoutStyle.parse(raw['layoutStyle']),
      mathStyle: PanacheMathStyle.parse(raw['mathStyle']),
    );
  }
}

class PanacheNamedPreset {
  const PanacheNamedPreset({required this.id, required this.name, required this.settings});
  final String id;
  final String name;
  final PanacheSettings settings;

  Map<String, Object?> toJson() => {'id': id, 'name': name, 'settings': settings.toJson()};

  static PanacheNamedPreset? fromJson(Object? raw) {
    if (raw is! Map || raw['id'] is! String || raw['name'] is! String) return null;
    final id = (raw['id'] as String).trim();
    final name = (raw['name'] as String).trim();
    if (id.isEmpty || name.isEmpty) return null;
    return PanacheNamedPreset(id: id, name: name, settings: PanacheSettings.fromJson(raw['settings']));
  }
}

class PanacheHealth {
  const PanacheHealth({required this.version, required this.renderingAvailable});
  final String version;
  final bool renderingAvailable;
}

class PanachePaperIdentification {
  const PanachePaperIdentification({
    required this.marginLeft,
    required this.marginRight,
    required this.marginTop,
    required this.marginBottom,
    required this.lineSpacing,
    required this.layoutTopMargin,
    required this.layoutBottomMargin,
    required this.imageWidth,
    required this.imageHeight,
    required this.deskewAngleDegrees,
    required this.confidence,
    this.correctedBackgroundBytes,
  });

  final int marginLeft;
  final int marginRight;
  final int marginTop;
  final int marginBottom;
  final int lineSpacing;
  final int layoutTopMargin;
  final int layoutBottomMargin;
  final int imageWidth;
  final int imageHeight;
  final double deskewAngleDegrees;
  final double confidence;
  final Uint8List? correctedBackgroundBytes;

  static PanachePaperIdentification fromJson(Map<String, Object?> json) {
    int intOr(String key) => (json[key] as num?)?.round() ?? 0;
    Uint8List? corrected;
    final raw = json['correctedBackground'];
    if (raw is String && raw.isNotEmpty) {
      try {
        corrected = base64Decode(raw);
      } on FormatException {
        corrected = null;
      }
    }
    return PanachePaperIdentification(
      marginLeft: intOr('marginLeft'),
      marginRight: intOr('marginRight'),
      marginTop: intOr('marginTop'),
      marginBottom: intOr('marginBottom'),
      lineSpacing: intOr('lineSpacing'),
      layoutTopMargin: intOr('layoutTopMargin'),
      layoutBottomMargin: intOr('layoutBottomMargin'),
      imageWidth: intOr('imageWidth'),
      imageHeight: intOr('imageHeight'),
      deskewAngleDegrees: (json['deskewAngleDegrees'] as num?)?.toDouble() ?? 0,
      confidence: (json['confidence'] as num?)?.toDouble() ?? 0,
      correctedBackgroundBytes: corrected,
    );
  }
}

class PanacheTaskState {
  const PanacheTaskState({
    required this.taskId,
    required this.status,
    required this.stage,
    required this.progress,
    required this.message,
    required this.pagesCompleted,
    this.errorCode,
    this.errorMessage,
  });

  final String taskId;
  final String status;
  final String stage;
  final int progress;
  final String message;
  final int pagesCompleted;
  final String? errorCode;
  final String? errorMessage;

  bool get isActive => status == 'pending' || status == 'processing' || status == 'cancelling';
  bool get isCompleted => status == 'completed';
  bool get isCancelled => status == 'cancelled';
  bool get isFailed => status == 'failed';

  static PanacheTaskState fromJson(Map<String, Object?> json, {required String fallbackId}) =>
      PanacheTaskState(
        taskId: json['task_id'] is String ? json['task_id'] as String : fallbackId,
        status: json['task_status'] is String ? json['task_status'] as String : 'pending',
        stage: json['task_stage'] is String ? json['task_stage'] as String : 'pending',
        progress: ((json['task_progress'] as num?)?.round() ?? 0).clamp(0, 100),
        message: json['task_message'] is String ? json['task_message'] as String : '',
        pagesCompleted: (json['pages_completed'] as num?)?.round() ?? 0,
        errorCode: json['error_code'] is String ? json['error_code'] as String : null,
        errorMessage: json['error_message'] is String ? json['error_message'] as String : null,
      );
}
