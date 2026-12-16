/// 教材资源模型：学段 / 年级 / 版本 / 科目 / 类型。
library;

/// 学段。
enum Stage {
  primary,
  junior,
  senior;

  String get label => switch (this) {
    Stage.primary => '小学',
    Stage.junior => '初中',
    Stage.senior => '高中',
  };

  /// 该学段对应的年级范围（含端点）。
  (int, int) get gradeRange => switch (this) {
    Stage.primary => (1, 6),
    Stage.junior => (7, 9),
    Stage.senior => (10, 12),
  };

  static Stage fromKey(String key) => Stage.values.firstWhere(
    (Stage e) => e.name == key,
    orElse: () => Stage.primary,
  );
}

/// 资源类型。
enum ResourceType {
  textbook,
  workbook,
  exam;

  String get label => switch (this) {
    ResourceType.textbook => '教材',
    ResourceType.workbook => '练习册',
    ResourceType.exam => '试卷',
  };

  static ResourceType fromKey(String key) => ResourceType.values.firstWhere(
    (ResourceType e) => e.name == key,
    orElse: () => ResourceType.textbook,
  );
}

const List<String> _cnDigits = <String>[
  '',
  '一',
  '二',
  '三',
  '四',
  '五',
  '六',
  '七',
  '八',
  '九',
];

/// 教材里的一个单元（记起始页，用来做按单元跳转）。
class BookUnit {
  const BookUnit({
    required this.label,
    required this.title,
    required this.page,
  });

  factory BookUnit.fromJson(Map<String, Object?> json) => BookUnit(
    label: json['label'] as String? ?? '',
    title: json['title'] as String? ?? '',
    page: (json['page'] as num?)?.toInt() ?? 1,
  );

  /// 「Unit 1」「Starter 2」。
  final String label;

  /// 单元标题，如「Making friends」。
  final String title;

  /// 起始页，1 起，和阅读器页码一致。
  final int page;

  /// 胶囊上显示的短标：「U1」「S2」。
  String get shortLabel => label
      .replaceFirst('Unit', 'U')
      .replaceFirst('Starter', 'S')
      .replaceAll(' ', '');
}

/// 一本教材 / 练习册 / 试卷。
class Book {
  const Book({
    required this.id,
    required this.title,
    required this.stage,
    required this.grade,
    required this.edition,
    required this.subject,
    required this.type,
    required this.file,
    this.volume,
    this.pages,
    this.imagePaths,
    this.importedAt,
    this.bytes,
    this.note,
    this.placeholder = false,
    this.localPath,
    this.remoteUrl,
    this.bundled = false,
    this.units = const <BookUnit>[],
    this.wordsPage,
    this.cover,
  });

  factory Book.fromJson(Map<String, Object?> json) {
    return Book(
      id: json['id']! as String,
      title: json['title']! as String,
      stage: Stage.fromKey(json['stage']! as String),
      grade: (json['grade']! as num).toInt(),
      edition: json['edition']! as String,
      subject: json['subject']! as String,
      type: ResourceType.fromKey(json['type']! as String),
      file: json['file']! as String,
      volume: json['volume'] as String?,
      pages: (json['pages'] as num?)?.toInt(),
      bytes: (json['bytes'] as num?)?.toInt(),
      note: json['note'] as String?,
      placeholder: json['placeholder'] == true,
      localPath: json['localPath'] as String?,
      remoteUrl: json['url'] as String?,
      bundled: json['source'] == 'bundled',
      units: <BookUnit>[
        for (final Object? u
            in (json['units'] as List<Object?>? ?? <Object?>[]))
          if (u is Map<String, Object?>) BookUnit.fromJson(u),
      ],
      wordsPage: (json['wordsPage'] as num?)?.toInt(),
      cover: json['cover'] as String?,
    );
  }

  /// 复制一份并带上本地文件路径（下载完成后用）。
  Book withLocalPath(String path) {
    return Book(
      id: id,
      title: title,
      stage: stage,
      grade: grade,
      edition: edition,
      subject: subject,
      type: type,
      file: file,
      volume: volume,
      pages: pages,
      imagePaths: imagePaths,
      importedAt: importedAt,
      bytes: bytes,
      note: note,
      placeholder: placeholder,
      localPath: path,
      remoteUrl: remoteUrl,
      units: units,
      wordsPage: wordsPage,
      cover: cover,
    );
  }

  /// 从网上下载、存在本机教材库里的书。
  factory Book.fromLocalJson(Map<String, Object?> json) {
    return Book(
      id: json['id']! as String,
      title: json['title']! as String,
      stage: Stage.fromKey(json['stage'] as String? ?? 'primary'),
      grade: (json['grade'] as num?)?.toInt() ?? 0,
      edition: json['edition'] as String? ?? '本地',
      subject: json['subject'] as String? ?? '英语',
      type: ResourceType.fromKey(json['type'] as String? ?? 'textbook'),
      file: '',
      volume: json['volume'] as String?,
      pages: 0,
      bytes: (json['bytes'] as num?)?.toInt(),
      note: json['note'] as String?,
      localPath: json['localPath'] as String?,
    );
  }

  /// 自己导入的照片材料（相册选图 / 相机直拍）。
  factory Book.fromImported(Map<String, Object?> json) {
    final List<String> images =
        (json['images'] as List<Object?>? ?? <Object?>[])
            .map((Object? e) => e! as String)
            .toList(growable: false);
    return Book(
      id: json['id']! as String,
      title: json['title']! as String,
      stage: Stage.primary,
      grade: 0,
      edition: '照片',
      subject: '我的材料',
      type: ResourceType.exam,
      file: '',
      pages: images.length,
      imagePaths: images,
      importedAt: (json['importedAt'] as num?)?.toInt(),
    );
  }

  final String id;
  final String title;
  final Stage stage;

  /// 年级编号：小学 1-6，初中 7-9，高中 10-12。
  final int grade;

  /// 教材版本，如「人教版」。
  final String edition;

  /// 科目，如「数学」。
  final String subject;

  final ResourceType type;

  /// 册次，如「上册」。
  final String? volume;

  /// 资源路径：PDF 为 assets 路径，照片材料为空。
  final String file;

  final int? pages;

  /// 照片材料：每页一个本地 locator（由 MaterialStorage 解释）。
  final List<String>? imagePaths;

  /// 导入时间（毫秒时间戳），照片材料用。
  final int? importedAt;

  /// 文件大小（字节），用于在卡片上显示「34 MB」。
  final int? bytes;

  /// 版次备注，如「2024 秋新教材」。
  final String? note;

  /// 是否为占位样本（还没接真实教材）。
  final bool placeholder;

  /// 下载 / 导入到本机后的绝对路径；为空表示直接读 assets。
  final String? localPath;

  /// 远端下载地址（GitHub 上的教材），为空表示随 App 打包。
  final String? remoteUrl;

  /// 是否已随 App 打包（不用下载）。
  final bool bundled;

  /// 单元目录（人教版新版教材才有），用来做「按单元跳转」。
  final List<BookUnit> units;

  /// 书末「单元词汇表 / 单词表」的起始页，1 起；没有就为 null。
  final int? wordsPage;

  /// 封面图资源路径（教材 PDF 的首页），没有就用科目色块占位。
  final String? cover;

  /// 需要先下载才能看。
  bool get needsDownload =>
      !isImage &&
      !bundled &&
      remoteUrl != null &&
      remoteUrl!.isNotEmpty &&
      !isLocal;

  /// 是否是下载到本机的书。
  bool get isLocal => localPath != null && localPath!.isNotEmpty;

  /// 文件大小的中文表述，如「33.0 MB」。
  String? get sizeLabel {
    final int? b = bytes;
    if (b == null || b <= 0) {
      return null;
    }
    if (b >= 1024 * 1024 * 1024) {
      return '${(b / 1024 / 1024 / 1024).toStringAsFixed(1)} GB';
    }
    if (b >= 1024 * 1024) {
      return '${(b / 1024 / 1024).toStringAsFixed(0)} MB';
    }
    return '${(b / 1024).toStringAsFixed(0)} KB';
  }

  /// 是否是导入的照片材料。
  bool get isImage => imagePaths != null && imagePaths!.isNotEmpty;

  /// 总页数：PDF 看文件，照片看图片张数。
  int get pageCount => isImage ? imagePaths!.length : (pages ?? 0);

  /// 年级中文名，如「三年级」「七年级」「高一」。
  String get gradeLabel {
    switch (stage) {
      case Stage.primary:
        return '${_cnDigits[grade.clamp(1, 6)]}年级';
      case Stage.junior:
        return '${_cnDigits[grade.clamp(7, 9)]}年级';
      case Stage.senior:
        return switch (grade) {
          10 => '高一',
          11 => '高二',
          _ => '高三',
        };
    }
  }

  String get subtitle => isImage
      ? '照片材料 · ${imagePaths!.length} 页'
      : <String>[gradeLabel, edition, ?sizeLabel].join(' · ');

  /// 供搜索使用的拼接文本。
  String get searchText => isImage
      ? '$title 照片材料'
      : '$title $subject $edition $gradeLabel ${type.label} ${volume ?? ''} ${note ?? ''}';
}
