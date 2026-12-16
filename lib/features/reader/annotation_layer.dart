import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/annotation.dart';
import '../../services/annotation_store.dart';

/// 阅读器工具。
enum ReaderTool {
  hand,
  pen,
  highlighter,
  eraser,
  lasso,
  line,
  arrow,
  rect,
  circle;

  String get label => switch (this) {
    ReaderTool.hand => '移动',
    ReaderTool.pen => '钢笔',
    ReaderTool.highlighter => '荧光笔',
    ReaderTool.eraser => '橡皮',
    ReaderTool.lasso => '套索',
    ReaderTool.line => '直线',
    ReaderTool.arrow => '箭头',
    ReaderTool.rect => '方框',
    ReaderTool.circle => '圆',
  };

  IconData get icon => switch (this) {
    ReaderTool.hand => Icons.back_hand_outlined,
    ReaderTool.pen => Icons.edit_outlined,
    ReaderTool.highlighter => Icons.brush_outlined,
    ReaderTool.eraser => Icons.auto_fix_normal_outlined,
    ReaderTool.lasso => Icons.highlight_alt,
    ReaderTool.line => Icons.horizontal_rule,
    ReaderTool.arrow => Icons.north_east,
    ReaderTool.rect => Icons.crop_square,
    ReaderTool.circle => Icons.circle_outlined,
  };

  /// 需要选颜色和粗细。
  bool get usesColor => this == pen || this == highlighter || isShapeTool;

  bool get isShapeTool =>
      this == line || this == arrow || this == rect || this == circle;

  /// 对应的图形类型。
  StrokeShape get shapeKind => switch (this) {
    ReaderTool.line => StrokeShape.line,
    ReaderTool.arrow => StrokeShape.arrow,
    ReaderTool.rect => StrokeShape.rect,
    ReaderTool.circle => StrokeShape.circle,
    _ => StrokeShape.freehand,
  };
}

/// 手写批注图层：叠在 PDF 页面之上。
///
/// - 笔迹以归一化坐标存储，缩放 / 换设备都不跑位
/// - 支持压感（Apple Pencil / 触控笔）
/// - 默认只接受触控笔输入（防手掌误触），鼠标 / 手指书写可通过 [allowFingerDrawing] 打开
/// - 输笔结束即自动保存到 [AnnotationStore]
class AnnotationLayer extends StatefulWidget {
  const AnnotationLayer({
    super.key,
    required this.bookId,
    required this.page,
    required this.store,
    required this.tool,
    required this.color,
    required this.strokeWidth,
    this.allowFingerDrawing = false,
    this.onSaved,
    this.onChanged,
  });

  final String bookId;
  final int page;
  final AnnotationStore store;
  final ReaderTool tool;

  /// 当前画笔颜色。
  final Color color;

  /// 线宽，占页面宽度的比例（例如 0.003）。
  final double strokeWidth;

  /// 是否允许手指 / 鼠标书写（iPad 上建议关闭，只用 Apple Pencil）。
  final bool allowFingerDrawing;

  /// 每次自动保存完成后回调。
  final VoidCallback? onSaved;

  /// 批注状态（可撤销 / 可重做 / 是否有内容）发生变化时回调，用于刷新工具栏。
  final VoidCallback? onChanged;

  @override
  AnnotationLayerState createState() => _AnnotationLayerState();
}

/// 供阅读器统一调用的操作接口。
abstract class AnnotationLayerState extends State<AnnotationLayer> {
  bool get canUndo;

  bool get canRedo;

  bool get isEmpty;

  /// 套索是否选中了内容。
  bool get hasSelection;

  void undo();

  void redo();

  void clear();

  /// 删除套索选中的笔迹。
  void deleteSelected();

  /// 移动套索选中的笔迹（屏幕像素位移）。
  void nudgeSelected(Offset pixelDelta);
}

class _AddOp {
  const _AddOp(this.stroke);

  final Stroke stroke;
}

class _RemoveOp {
  const _RemoveOp(this.removed);

  /// 按删除顺序记录的 (原索引, 笔迹)，索引降序。
  final List<(int, Stroke)> removed;
}

class _ClearOp {
  const _ClearOp(this.strokes);

  final List<Stroke> strokes;
}

class _MoveOp {
  const _MoveOp(this.before, this.after);

  /// 移动前的 (索引, 笔迹)。
  final List<(int, Stroke)> before;

  /// 移动后的 (索引, 笔迹)。
  final List<(int, Stroke)> after;
}

class _AnnotationLayerState extends AnnotationLayerState {
  final List<Stroke> _strokes = <Stroke>[];
  final List<Object> _undoStack = <Object>[];
  final List<Object> _redoStack = <Object>[];

  List<StrokePoint>? _current;
  PenKind _currentKind = PenKind.pen;
  int _currentColor = 0xFF000000;
  double _currentWidth = 0.003;

  StrokePoint? _shapeStart;
  StrokePoint? _shapeEnd;

  List<Offset>? _lasso;
  final Set<int> _selected = <int>{};
  Offset? _moveAnchor;
  List<Stroke>? _moveBase;

  List<(int, Stroke)>? _erasing;
  int? _activePointer;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant AnnotationLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.tool != widget.tool && _selected.isNotEmpty) {
      setState(_selected.clear);
    }
  }

  Future<void> _load() async {
    final PageAnnotation data = await widget.store.load(
      widget.bookId,
      widget.page,
    );
    if (!mounted) {
      return;
    }
    setState(() {
      _strokes
        ..clear()
        ..addAll(data.strokes);
    });
    widget.onChanged?.call();
  }

  @override
  bool get canUndo => _undoStack.isNotEmpty;

  @override
  bool get canRedo => _redoStack.isNotEmpty;

  @override
  bool get isEmpty => _strokes.isEmpty && _current == null;

  @override
  bool get hasSelection => _selected.isNotEmpty;

  @override
  void undo() {
    if (_undoStack.isEmpty) {
      return;
    }
    final Object op = _undoStack.removeLast();
    switch (op) {
      case _AddOp(:final Stroke stroke):
        _strokes.remove(stroke);
      case _RemoveOp(:final List<(int, Stroke)> removed):
        for (final (int index, Stroke stroke) in removed.reversed) {
          _strokes.insert(math.min(index, _strokes.length), stroke);
        }
      case _ClearOp(:final List<Stroke> strokes):
        _strokes
          ..clear()
          ..addAll(strokes);
      case _MoveOp(:final List<(int, Stroke)> before):
        for (final (int index, Stroke stroke) in before) {
          if (index < _strokes.length) {
            _strokes[index] = stroke;
          }
        }
    }
    _selected.clear();
    _redoStack.add(op);
    _commit();
  }

  @override
  void redo() {
    if (_redoStack.isEmpty) {
      return;
    }
    final Object op = _redoStack.removeLast();
    switch (op) {
      case _AddOp(:final Stroke stroke):
        _strokes.add(stroke);
      case _RemoveOp(:final List<(int, Stroke)> removed):
        for (final (_, Stroke stroke) in removed) {
          _strokes.remove(stroke);
        }
      case _ClearOp():
        _strokes.clear();
      case _MoveOp(:final List<(int, Stroke)> after):
        for (final (int index, Stroke stroke) in after) {
          if (index < _strokes.length) {
            _strokes[index] = stroke;
          }
        }
    }
    _selected.clear();
    _undoStack.add(op);
    _commit();
  }

  @override
  void clear() {
    if (_strokes.isEmpty) {
      return;
    }
    _undoStack.add(_ClearOp(List<Stroke>.of(_strokes)));
    _redoStack.clear();
    _strokes.clear();
    _selected.clear();
    _commit();
  }

  @override
  void deleteSelected() {
    if (_selected.isEmpty) {
      return;
    }
    final List<int> sorted = _selected.toList()..sort((int a, int b) => b - a);
    final List<(int, Stroke)> removed = <(int, Stroke)>[];
    for (final int index in sorted) {
      if (index < _strokes.length) {
        removed.add((index, _strokes[index]));
        _strokes.removeAt(index);
      }
    }
    _selected.clear();
    if (removed.isNotEmpty) {
      _undoStack.add(_RemoveOp(removed));
      _redoStack.clear();
    }
    _commit();
  }

  @override
  void nudgeSelected(Offset pixelDelta) {
    if (_selected.isEmpty) {
      return;
    }
    final Size? size = _lastSize;
    if (size == null || size.isEmpty) {
      return;
    }
    final double dx = pixelDelta.dx / size.width;
    final double dy = pixelDelta.dy / size.height;
    final List<(int, Stroke)> before = <(int, Stroke)>[];
    final List<(int, Stroke)> after = <(int, Stroke)>[];
    for (final int index in _selected) {
      if (index < _strokes.length) {
        before.add((index, _strokes[index]));
        _strokes[index] = _strokes[index].shift(dx, dy);
        after.add((index, _strokes[index]));
      }
    }
    if (before.isNotEmpty) {
      _undoStack.add(_MoveOp(before, after));
      _redoStack.clear();
    }
    _commit();
  }

  Size? _lastSize;

  void _commit() {
    setState(() {});
    widget.onChanged?.call();
    _persist();
  }

  void _persist() {
    widget.store
        .save(
          widget.bookId,
          widget.page,
          PageAnnotation(strokes: List<Stroke>.unmodifiable(_strokes)),
        )
        .then((_) {
          if (mounted) {
            widget.onSaved?.call();
          }
        });
  }

  bool _accepts(PointerEvent event) {
    if (_activePointer != null && _activePointer != event.pointer) {
      return false;
    }
    return switch (event.kind) {
      PointerDeviceKind.stylus => true,
      PointerDeviceKind.touch ||
      PointerDeviceKind.mouse => widget.allowFingerDrawing,
      _ => false,
    };
  }

  StrokePoint _pointOf(PointerEvent event, Size size) {
    final Offset local = event.localPosition;
    final double pressure = event.kind == PointerDeviceKind.stylus
        ? event.pressure.clamp(0.05, 1.0)
        : 0.7;
    return StrokePoint(
      (local.dx / size.width).clamp(0.0, 1.0),
      (local.dy / size.height).clamp(0.0, 1.0),
      pressure,
    );
  }

  void _onDown(PointerDownEvent event, Size size) {
    if (!_accepts(event) || widget.tool == ReaderTool.hand) {
      return;
    }
    _lastSize = size;
    _activePointer = event.pointer;
    final StrokePoint point = _pointOf(event, size);

    switch (widget.tool) {
      case ReaderTool.eraser:
        _erasing = <(int, Stroke)>[];
        _eraseAt(event.localPosition, size);
        setState(() {});
        return;
      case ReaderTool.lasso:
        if (_hitsSelection(point)) {
          _moveAnchor = Offset(point.x, point.y);
          _moveBase = List<Stroke>.of(_strokes);
        } else {
          _selected.clear();
          _lasso = <Offset>[Offset(point.x, point.y)];
        }
        setState(() {});
        return;
      case ReaderTool.pen:
      case ReaderTool.highlighter:
        _currentKind = widget.tool == ReaderTool.highlighter
            ? PenKind.highlighter
            : PenKind.pen;
        _currentColor = widget.color.toARGB32();
        _currentWidth = widget.tool == ReaderTool.highlighter
            ? widget.strokeWidth * 4
            : widget.strokeWidth;
        _current = <StrokePoint>[point];
        setState(() {});
        return;
      case ReaderTool.line:
      case ReaderTool.arrow:
      case ReaderTool.rect:
      case ReaderTool.circle:
        _currentColor = widget.color.toARGB32();
        _currentWidth = widget.strokeWidth;
        _shapeStart = point;
        _shapeEnd = point;
        setState(() {});
        return;
      case ReaderTool.hand:
        return;
    }
  }

  void _onMove(PointerMoveEvent event, Size size) {
    if (_activePointer != event.pointer) {
      return;
    }
    _lastSize = size;
    if (_erasing != null) {
      _eraseAt(event.localPosition, size);
      setState(() {});
      return;
    }
    final StrokePoint point = _pointOf(event, size);

    if (_moveAnchor != null) {
      final List<Stroke>? base = _moveBase;
      if (base == null) {
        return;
      }
      final double dx = point.x - _moveAnchor!.dx;
      final double dy = point.y - _moveAnchor!.dy;
      for (final int index in _selected) {
        if (index < base.length && index < _strokes.length) {
          _strokes[index] = base[index].shift(dx, dy);
        }
      }
      setState(() {});
      return;
    }

    final List<Offset>? lasso = _lasso;
    if (lasso != null) {
      setState(() => lasso.add(Offset(point.x, point.y)));
      return;
    }

    if (_shapeStart != null) {
      setState(() => _shapeEnd = point);
      return;
    }

    if (_current != null) {
      setState(() => _current!.add(point));
    }
  }

  void _onUp(PointerEvent event, Size size) {
    if (_activePointer != event.pointer) {
      return;
    }
    _activePointer = null;

    final List<(int, Stroke)>? erased = _erasing;
    if (erased != null) {
      _erasing = null;
      if (erased.isNotEmpty) {
        _undoStack.add(_RemoveOp(erased));
        _redoStack.clear();
        _commit();
      } else {
        setState(() {});
      }
      return;
    }

    // 套索：结束移动或结束框选。
    if (_moveAnchor != null) {
      _moveAnchor = null;
      final List<Stroke>? base = _moveBase;
      _moveBase = null;
      if (base != null) {
        final List<(int, Stroke)> before = <(int, Stroke)>[];
        final List<(int, Stroke)> after = <(int, Stroke)>[];
        for (final int index in _selected) {
          if (index < base.length && index < _strokes.length) {
            before.add((index, base[index]));
            after.add((index, _strokes[index]));
          }
        }
        final bool changed = before.any(
          ((int, Stroke) e) => !identical(_strokes[e.$1], e.$2),
        );
        if (changed) {
          _undoStack.add(_MoveOp(before, after));
          _redoStack.clear();
          _commit();
          return;
        }
      }
      setState(() {});
      return;
    }

    final List<Offset>? lasso = _lasso;
    if (lasso != null) {
      _lasso = null;
      _selectInLasso(lasso);
      return;
    }

    // 规整图形：两点定形。
    final StrokePoint? start = _shapeStart;
    if (start != null) {
      final StrokePoint end = _shapeEnd ?? start;
      _shapeStart = null;
      _shapeEnd = null;
      final double dx = end.x - start.x;
      final double dy = end.y - start.y;
      if (math.sqrt(dx * dx + dy * dy) < 0.008) {
        setState(() {});
        return;
      }
      final Stroke stroke = Stroke(
        kind: PenKind.pen,
        shape: widget.tool.shapeKind,
        color: _currentColor,
        width: _currentWidth,
        points: <StrokePoint>[start, end],
      );
      _strokes.add(stroke);
      _undoStack.add(_AddOp(stroke));
      _redoStack.clear();
      _commit();
      return;
    }

    // 自由笔。
    final List<StrokePoint>? points = _current;
    _current = null;
    if (points == null) {
      return;
    }
    if (points.length < 2) {
      setState(() {});
      return;
    }
    final Stroke stroke = Stroke(
      kind: _currentKind,
      color: _currentColor,
      width: _currentWidth,
      points: List<StrokePoint>.unmodifiable(points),
    );
    _strokes.add(stroke);
    _undoStack.add(_AddOp(stroke));
    _redoStack.clear();
    _commit();
  }

  void _eraseAt(Offset local, Size size) {
    final double radius = math.max(14, size.width * 0.018);
    for (var i = _strokes.length - 1; i >= 0; i--) {
      final Stroke stroke = _strokes[i];
      final bool hit = stroke.points.any((StrokePoint p) {
        final double dx = p.x * size.width - local.dx;
        final double dy = p.y * size.height - local.dy;
        return dx * dx + dy * dy <= radius * radius;
      });
      if (hit) {
        _erasing!.add((i, stroke));
        _strokes.removeAt(i);
      }
    }
  }

  bool _hitsSelection(StrokePoint point) {
    for (final int index in _selected) {
      if (index >= _strokes.length) {
        continue;
      }
      final (double minX, double minY, double maxX, double maxY) =
          _strokes[index].bounds;
      if (point.x >= minX - 0.01 &&
          point.x <= maxX + 0.01 &&
          point.y >= minY - 0.01 &&
          point.y <= maxY + 0.01) {
        return true;
      }
    }
    return false;
  }

  void _selectInLasso(List<Offset> polygon) {
    final Set<int> hits = <int>{};
    if (polygon.length >= 3) {
      for (var i = 0; i < _strokes.length; i++) {
        final Stroke stroke = _strokes[i];
        bool inside = stroke.points.any(
          (StrokePoint p) => _contains(polygon, Offset(p.x, p.y)),
        );
        if (!inside) {
          final (double minX, double minY, double maxX, double maxY) =
              stroke.bounds;
          inside = _contains(
            polygon,
            Offset((minX + maxX) / 2, (minY + maxY) / 2),
          );
        }
        if (inside) {
          hits.add(i);
        }
      }
    }
    setState(() {
      _selected
        ..clear()
        ..addAll(hits);
    });
    widget.onChanged?.call();
  }

  /// 射线法判断点是否在多边形内。
  static bool _contains(List<Offset> polygon, Offset p) {
    var inside = false;
    for (var i = 0, j = polygon.length - 1; i < polygon.length; j = i++) {
      final Offset a = polygon[i];
      final Offset b = polygon[j];
      if ((a.dy > p.dy) != (b.dy > p.dy) &&
          p.dx < (b.dx - a.dx) * (p.dy - a.dy) / (b.dy - a.dy) + a.dx) {
        inside = !inside;
      }
    }
    return inside;
  }

  @override
  Widget build(BuildContext context) {
    final bool drawing = widget.tool != ReaderTool.hand;
    return IgnorePointer(
      ignoring: !drawing,
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          final Size size = Size(constraints.maxWidth, constraints.maxHeight);
          _lastSize = size;
          return Listener(
            // 自己独占指针：写在页面上的笔迹不接受下层抢笔。
            behavior: HitTestBehavior.opaque,
            onPointerDown: (PointerDownEvent e) => _onDown(e, size),
            onPointerMove: (PointerMoveEvent e) => _onMove(e, size),
            onPointerUp: (PointerUpEvent e) => _onUp(e, size),
            onPointerCancel: (PointerCancelEvent e) => _onUp(e, size),
            child: CustomPaint(
              painter: _AnnotationPainter(
                strokes: _strokes,
                current: _current,
                currentKind: _currentKind,
                currentColor: _currentColor,
                currentWidth: _currentWidth,
                shapeStart: _shapeStart,
                shapeEnd: _shapeEnd,
                shapeKind: widget.tool.shapeKind,
                lasso: _lasso,
                selected: _selected,
              ),
              child: const SizedBox.expand(),
            ),
          );
        },
      ),
    );
  }
}

class _AnnotationPainter extends CustomPainter {
  _AnnotationPainter({
    required this.strokes,
    required this.current,
    required this.currentKind,
    required this.currentColor,
    required this.currentWidth,
    required this.shapeStart,
    required this.shapeEnd,
    required this.shapeKind,
    required this.lasso,
    required this.selected,
  });

  final List<Stroke> strokes;
  final List<StrokePoint>? current;
  final PenKind currentKind;
  final int currentColor;
  final double currentWidth;
  final StrokePoint? shapeStart;
  final StrokePoint? shapeEnd;
  final StrokeShape shapeKind;
  final List<Offset>? lasso;
  final Set<int> selected;

  @override
  void paint(Canvas canvas, Size size) {
    for (var i = 0; i < strokes.length; i++) {
      final Stroke stroke = strokes[i];
      _drawStroke(
        canvas,
        size,
        stroke.shape,
        stroke.kind,
        stroke.color,
        stroke.width,
        stroke.points,
      );
      if (selected.contains(i)) {
        _drawSelectionBox(canvas, size, stroke);
      }
    }

    final List<StrokePoint>? points = current;
    if (points != null) {
      _drawStroke(
        canvas,
        size,
        StrokeShape.freehand,
        currentKind,
        currentColor,
        currentWidth,
        points,
      );
    }

    final StrokePoint? start = shapeStart;
    if (start != null) {
      final StrokePoint end = shapeEnd ?? start;
      _drawStroke(
        canvas,
        size,
        shapeKind,
        PenKind.pen,
        currentColor,
        currentWidth,
        <StrokePoint>[start, end],
      );
    }

    final List<Offset>? path = lasso;
    if (path != null && path.length >= 2) {
      final Paint paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4
        ..color = const Color(0xFF2F6BFF).withValues(alpha: 0.85);
      final Path p = Path()
        ..moveTo(path.first.dx * size.width, path.first.dy * size.height);
      for (final Offset o in path.skip(1)) {
        p.lineTo(o.dx * size.width, o.dy * size.height);
      }
      p.close();
      canvas.drawPath(
        p,
        Paint()..color = const Color(0xFF2F6BFF).withValues(alpha: 0.08),
      );
      canvas.drawPath(p, paint);
    }
  }

  void _drawSelectionBox(Canvas canvas, Size size, Stroke stroke) {
    final (double minX, double minY, double maxX, double maxY) = stroke.bounds;
    final Rect rect = Rect.fromLTRB(
      minX * size.width - 4,
      minY * size.height - 4,
      maxX * size.width + 4,
      maxY * size.height + 4,
    );
    final Paint paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.4
      ..color = const Color(0xFF2F6BFF).withValues(alpha: 0.9);
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, const Radius.circular(6)),
      paint,
    );
  }

  void _drawStroke(
    Canvas canvas,
    Size size,
    StrokeShape shape,
    PenKind kind,
    int color,
    double width,
    List<StrokePoint> points,
  ) {
    if (points.isEmpty) {
      return;
    }
    final Paint paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true;

    if (kind == PenKind.highlighter) {
      paint
        ..color = Color(color).withValues(alpha: 0.38)
        ..blendMode = BlendMode.multiply;
    } else {
      paint.color = Color(color);
    }

    final double base = width * size.width;

    if (shape.isShape) {
      paint.strokeWidth = math.max(1.6, base);
      if (points.length < 2) {
        return;
      }
      final Offset a = Offset(
        points.first.x * size.width,
        points.first.y * size.height,
      );
      final Offset b = Offset(
        points.last.x * size.width,
        points.last.y * size.height,
      );
      switch (shape) {
        case StrokeShape.line:
          canvas.drawLine(a, b, paint);
        case StrokeShape.arrow:
          canvas.drawLine(a, b, paint);
          _drawArrowHead(canvas, a, b, paint);
        case StrokeShape.rect:
          canvas.drawRect(Rect.fromPoints(a, b), paint);
        case StrokeShape.circle:
          canvas.drawOval(Rect.fromPoints(a, b), paint);
        case StrokeShape.freehand:
          break;
      }
      return;
    }

    if (points.length < 2) {
      return;
    }
    for (var i = 0; i < points.length - 1; i++) {
      final StrokePoint a = points[i];
      final StrokePoint b = points[i + 1];
      paint.strokeWidth = kind == PenKind.pen
          ? base * (0.55 + 0.9 * ((a.pressure + b.pressure) / 2))
          : base;
      canvas.drawLine(
        Offset(a.x * size.width, a.y * size.height),
        Offset(b.x * size.width, b.y * size.height),
        paint,
      );
    }
  }

  void _drawArrowHead(Canvas canvas, Offset from, Offset to, Paint paint) {
    final double angle = math.atan2(to.dy - from.dy, to.dx - from.dx);
    final double length = math.min(
      22.0,
      math.max(12.0, (to - from).distance * 0.22),
    );
    const double spread = 0.42;
    final Offset a =
        to -
        Offset(math.cos(angle - spread), math.sin(angle - spread)) * length;
    final Offset b =
        to -
        Offset(math.cos(angle + spread), math.sin(angle + spread)) * length;
    canvas.drawLine(to, a, paint);
    canvas.drawLine(to, b, paint);
  }

  @override
  bool shouldRepaint(covariant _AnnotationPainter oldDelegate) => true;
}
