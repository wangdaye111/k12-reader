/// 手写批注数据模型。
///
/// 坐标一律使用「相对页面宽高的归一化值」(0~1)，线宽使用「相对页面宽度的比例」，
/// 因此页面缩放、窗口尺寸变化时笔迹始终与 PDF 内容对齐。
library;

import 'dart:convert';

/// 笔迹类型。
enum PenKind {
  pen,
  highlighter;

  String get label => switch (this) {
    PenKind.pen => '钢笔',
    PenKind.highlighter => '荧光笔',
  };

  static PenKind fromKey(String key) => PenKind.values.firstWhere(
    (PenKind e) => e.name == key,
    orElse: () => PenKind.pen,
  );
}

/// 笔迹形状：自由笔或规整图形。
///
/// 规整图形只存两个点（起点、终点），由绘制时还原为几何形状。
enum StrokeShape {
  freehand,
  line,
  arrow,
  rect,
  circle;

  bool get isShape => this != StrokeShape.freehand;

  static StrokeShape fromKey(String? key) => StrokeShape.values.firstWhere(
    (StrokeShape e) => e.name == key,
    orElse: () => StrokeShape.freehand,
  );
}

/// 笔迹上的一个采样点。
class StrokePoint {
  const StrokePoint(this.x, this.y, this.pressure);

  factory StrokePoint.fromJson(List<Object?> json) => StrokePoint(
    (json[0]! as num).toDouble(),
    (json[1]! as num).toDouble(),
    (json[2]! as num).toDouble(),
  );

  /// 归一化横坐标（0~1）。
  final double x;

  /// 归一化纵坐标（0~1）。
  final double y;

  /// 压感（0~1）。
  final double pressure;

  StrokePoint shift(double dx, double dy) =>
      StrokePoint((x + dx).clamp(0.0, 1.0), (y + dy).clamp(0.0, 1.0), pressure);

  List<double> toJson() => <double>[x, y, pressure];
}

/// 一笔。
class Stroke {
  const Stroke({
    required this.kind,
    required this.color,
    required this.width,
    required this.points,
    this.shape = StrokeShape.freehand,
  });

  factory Stroke.fromJson(Map<String, Object?> json) => Stroke(
    kind: PenKind.fromKey(json['kind']! as String),
    color: (json['color']! as num).toInt(),
    width: (json['width']! as num).toDouble(),
    shape: StrokeShape.fromKey(json['shape'] as String?),
    points: (json['points']! as List<Object?>)
        .map((Object? e) => StrokePoint.fromJson(e! as List<Object?>))
        .toList(growable: false),
  );

  final PenKind kind;

  /// 形状。旧数据没有该字段时按自由笔处理。
  final StrokeShape shape;

  /// ARGB 颜色值。
  final int color;

  /// 线宽，占页面宽度的比例。
  final double width;

  final List<StrokePoint> points;

  /// 包围盒，用于套索命中与选中高亮。
  (double, double, double, double) get bounds {
    double minX = 1;
    double minY = 1;
    double maxX = 0;
    double maxY = 0;
    for (final StrokePoint p in points) {
      if (p.x < minX) {
        minX = p.x;
      }
      if (p.y < minY) {
        minY = p.y;
      }
      if (p.x > maxX) {
        maxX = p.x;
      }
      if (p.y > maxY) {
        maxY = p.y;
      }
    }
    return (minX, minY, maxX, maxY);
  }

  Stroke shift(double dx, double dy) => Stroke(
    kind: kind,
    shape: shape,
    color: color,
    width: width,
    points: points
        .map((StrokePoint e) => e.shift(dx, dy))
        .toList(growable: false),
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'kind': kind.name,
    if (shape != StrokeShape.freehand) 'shape': shape.name,
    'color': color,
    'width': width,
    'points': points.map((StrokePoint e) => e.toJson()).toList(),
  };
}

/// 一页的批注。
class PageAnnotation {
  const PageAnnotation({required this.strokes});

  static const PageAnnotation empty = PageAnnotation(strokes: <Stroke>[]);

  factory PageAnnotation.fromJsonString(String raw) {
    final Object? decoded = _jsonDecode(raw);
    if (decoded is! Map<String, Object?>) {
      return empty;
    }
    final Object? list = decoded['strokes'];
    if (list is! List<Object?>) {
      return empty;
    }
    return PageAnnotation(
      strokes: list
          .whereType<Map<String, Object?>>()
          .map(Stroke.fromJson)
          .toList(growable: false),
    );
  }

  final List<Stroke> strokes;

  bool get isEmpty => strokes.isEmpty;

  Map<String, Object?> toJson() => <String, Object?>{
    'version': 1,
    'strokes': strokes.map((Stroke e) => e.toJson()).toList(),
  };
}

Object? _jsonDecode(String raw) {
  try {
    return jsonDecode(raw);
  } catch (_) {
    return null;
  }
}
