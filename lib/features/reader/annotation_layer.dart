import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/annotation.dart';
import '../../services/annotation_store.dart';

/// 橡皮图标：Material 图标库没有橡皮擦，手画一个斜放的橡皮，
/// 一半实心（橡皮头）、一半描边（袖套），底下带一条擦过的横线。
class EraserIcon extends StatelessWidget {
  const EraserIcon({super.key, required this.size, required this.color});

  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(painter: _EraserIconPainter(color)),
    );
  }
}

class _EraserIconPainter extends CustomPainter {
  _EraserIconPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final double s = size.width / 24.0;
    canvas.save();
    canvas.scale(s);
    canvas.translate(11.2, 10.4);
    canvas.rotate(-math.pi / 4);

    final RRect body = RRect.fromRectAndRadius(
      const Rect.fromLTRB(-8.4, -4.4, 8.4, 4.4),
      const Radius.circular(2.3),
    );

    // 右半截实心（橡皮头）。
    canvas.save();
    canvas.clipRect(const Rect.fromLTRB(0.2, -4.4, 8.4, 4.4));
    canvas.drawRRect(body, Paint()..color = color);
    canvas.restore();

    // 整圈描边 + 中间分界线。
    final Paint stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.8
      ..strokeJoin = StrokeJoin.round
      ..color = color;
    canvas.drawRRect(body, stroke);
    canvas.drawLine(const Offset(0.2, -4.2), const Offset(0.2, 4.2), stroke);
    canvas.restore();

    // 底下擦过的横线。
    canvas.drawLine(
      Offset(4.0 * s, 20.4 * s),
      Offset(20.2 * s, 20.4 * s),
      Paint()
        ..strokeWidth = 1.8 * s
        ..strokeCap = StrokeCap.round
        ..color = color,
    );
  }

  @override
  bool shouldRepaint(covariant _EraserIconPainter oldDelegate) =>
      oldDelegate.color != color;
}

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
    this.onActivated,
    this.onCrossMove,
    this.onCrossEnd,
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

  /// 用户在本页落笔时回调，阅读器用它记住当前正在操作的是哪一页（双页摊开时用）。
  final VoidCallback? onActivated;

  /// 双页摊开时，笔尖从本页边缘划到书缝或相邻页：
  /// 返回 true 表示由相邻页接着画（本页这一段先收尾）。
  final bool Function(PointerMoveEvent event, Size size)? onCrossMove;

  /// 跨页连笔过程中抬笔 / 取消。
  final void Function(PointerEvent event, Size size)? onCrossEnd;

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

  /// 跨页连笔：由相邻页接管同一支笔的轨迹（坐标为本页归一化坐标）。
  void foreignStrokeBegin(int pointer, double x, double y, double pressure);

  void foreignStrokeMove(int pointer, double x, double y, double pressure);

  void foreignStrokeEnd(int pointer);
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
  StrokeShape _shapeKind = StrokeShape.freehand;

  List<Offset>? _lasso;
  final Set<int> _selected = <int>{};
  Offset? _moveAnchor;
  List<Stroke>? _moveBase;
  Offset? _eraserPos;

  /// 已落笔的笔迹层 / 正在写的那一笔层，各自独立刷新，
  /// 写字时不再重建整棵组件树，也不重画已有笔迹。
  final ValueNotifier<int> _staticTick = ValueNotifier<int>(0);
  final ValueNotifier<int> _activeTick = ValueNotifier<int>(0);

  List<(int, Stroke)>? _erasing;
  int? _activePointer;

  /// 笔迹已经划出本页、由相邻页接管；后续移动 / 抬笔只转发，不再画在本页。
  bool _forwarding = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _staticTick.dispose();
    _activeTick.dispose();
    super.dispose();
  }

  void _markStatic() {
    _staticTick.value++;
  }

  void _markActive() {
    _activeTick.value++;
  }

  int _lastUiFlags = -1;

  /// 只有工具栏关心的状态真变了才通知阅读器重建；普通落笔不再整页 setState。
  void _notifyChanged() {
    final int flags =
        (canUndo ? 1 : 0) |
        (canRedo ? 2 : 0) |
        (hasSelection ? 4 : 0) |
        (isEmpty ? 8 : 0);
    if (flags == _lastUiFlags) {
      return;
    }
    _lastUiFlags = flags;
    widget.onChanged?.call();
  }

  @override
  void didUpdateWidget(covariant AnnotationLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.tool != widget.tool && _selected.isNotEmpty) {
      _selected.clear();
      _markStatic();
      _notifyChanged();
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
    _strokes
      ..clear()
      ..addAll(data.strokes);
    _markStatic();
    _notifyChanged();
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
    _markStatic();
    _markActive();
    _notifyChanged();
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

  double _pressureOf(PointerEvent event) =>
      event.kind == PointerDeviceKind.stylus
      ? event.pressure.clamp(0.05, 1.0)
      : 0.7;

  StrokePoint _pointOf(PointerEvent event, Size size) {
    final Offset local = event.localPosition;
    final double pressure = _pressureOf(event);
    return StrokePoint(
      (local.dx / size.width).clamp(0.0, 1.0),
      (local.dy / size.height).clamp(0.0, 1.0),
      pressure,
    );
  }

  @override
  void foreignStrokeBegin(int pointer, double x, double y, double pressure) {
    if (widget.tool != ReaderTool.pen &&
        widget.tool != ReaderTool.highlighter) {
      return;
    }
    _activePointer = pointer;
    _currentKind = widget.tool == ReaderTool.highlighter
        ? PenKind.highlighter
        : PenKind.pen;
    _currentColor = widget.color.toARGB32();
    _currentWidth = widget.tool == ReaderTool.highlighter
        ? widget.strokeWidth * 4
        : widget.strokeWidth;
    _current = <StrokePoint>[
      StrokePoint(x.clamp(0.0, 1.0), y.clamp(0.0, 1.0), pressure),
    ];
    _markActive();
  }

  @override
  void foreignStrokeMove(int pointer, double x, double y, double pressure) {
    if (_activePointer != pointer || _current == null) {
      return;
    }
    _current!.add(StrokePoint(x.clamp(0.0, 1.0), y.clamp(0.0, 1.0), pressure));
    _markActive();
  }

  @override
  void foreignStrokeEnd(int pointer) {
    if (_activePointer != pointer) {
      return;
    }
    _activePointer = null;
    _commitFreehand();
  }

  void _commitFreehand() {
    final List<StrokePoint>? points = _current;
    _current = null;
    if (points == null || points.length < 2) {
      _markActive();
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

  void _onDown(PointerDownEvent event, Size size) {
    if (!_accepts(event) || widget.tool == ReaderTool.hand) {
      return;
    }
    widget.onActivated?.call();
    _lastSize = size;
    _activePointer = event.pointer;
    _forwarding = false;
    final StrokePoint point = _pointOf(event, size);

    switch (widget.tool) {
      case ReaderTool.eraser:
        _erasing = <(int, Stroke)>[];
        _eraserPos = event.localPosition;
        _eraseAt(event.localPosition, size);
        _markStatic();
        _markActive();
        return;
      case ReaderTool.lasso:
        if (_hitsSelection(point)) {
          _moveAnchor = Offset(point.x, point.y);
          _moveBase = List<Stroke>.of(_strokes);
        } else {
          _selected.clear();
          _lasso = <Offset>[Offset(point.x, point.y)];
        }
        _markStatic();
        _markActive();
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
        _markActive();
        return;
      case ReaderTool.line:
      case ReaderTool.arrow:
      case ReaderTool.rect:
      case ReaderTool.circle:
        _currentColor = widget.color.toARGB32();
        _currentWidth = widget.strokeWidth;
        _shapeKind = widget.tool.shapeKind;
        _shapeStart = point;
        _shapeEnd = point;
        _markActive();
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
    if (_forwarding) {
      widget.onCrossMove?.call(event, size);
      return;
    }
    if (_erasing != null) {
      _eraserPos = event.localPosition;
      _eraseAt(event.localPosition, size);
      _markStatic();
      _markActive();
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
      _markStatic();
      return;
    }

    final List<Offset>? lasso = _lasso;
    if (lasso != null) {
      lasso.add(Offset(point.x, point.y));
      _markActive();
      return;
    }

    if (_shapeStart != null) {
      _shapeEnd = point;
      _markActive();
      return;
    }

    if (_current != null) {
      final Offset raw = event.localPosition;
      if ((raw.dx < 0 || raw.dx > size.width) && widget.onCrossMove != null) {
        // 双页摊开：先问相邻页接不接这一笔；接的话本页在页边收尾。
        if (widget.onCrossMove!(event, size)) {
          final double edgeX = raw.dx > size.width ? 1.0 : 0.0;
          final double edgeY = (raw.dy / size.height).clamp(0.0, 1.0);
          _current!.add(StrokePoint(edgeX, edgeY, _pressureOf(event)));
          _markActive();
          _forwarding = true;
          _commitFreehand();
          return;
        }
      }
      _current!.add(_pointOf(event, size));
      _markActive();
    }
  }

  void _onUp(PointerEvent event, Size size) {
    if (_activePointer != event.pointer) {
      return;
    }
    if (_forwarding) {
      _forwarding = false;
      widget.onCrossEnd?.call(event, size);
      _activePointer = null;
      _eraserPos = null;
      return;
    }
    _activePointer = null;
    _eraserPos = null;

    final List<(int, Stroke)>? erased = _erasing;
    if (erased != null) {
      _erasing = null;
      if (erased.isNotEmpty) {
        _undoStack.add(_RemoveOp(erased));
        _redoStack.clear();
        _commit();
      } else {
        _markActive();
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
      _markStatic();
      return;
    }

    final List<Offset>? lasso = _lasso;
    if (lasso != null) {
      _lasso = null;
      _markActive();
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
        _markActive();
        return;
      }
      final Stroke stroke = Stroke(
        kind: PenKind.pen,
        shape: _shapeKind,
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
    _commitFreehand();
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
    _selected
      ..clear()
      ..addAll(hits);
    _markStatic();
    _notifyChanged();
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
      child: RawGestureDetector(
        // 触控笔落笔时立刻在手势竞技场里抢先接管：
        // 否则 Apple Pencil 在放大后的页面上写字，外层 InteractiveViewer
        // 会把同一支笔的移动当成单指平移，画面就会跟着笔跑。
        // 只拦 stylus；手指（touch）照常交给 InteractiveViewer 捏合 / 平移。
        behavior: HitTestBehavior.opaque,
        gestures: <Type, GestureRecognizerFactory>{
          EagerGestureRecognizer:
              GestureRecognizerFactoryWithHandlers<EagerGestureRecognizer>(
                () => EagerGestureRecognizer(
                  supportedDevices: const <PointerDeviceKind>{
                    PointerDeviceKind.stylus,
                  },
                ),
                (EagerGestureRecognizer _) {},
              ),
        },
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
              child: Stack(
                fit: StackFit.expand,
                children: <Widget>[
                  // 已落笔的笔迹单独一层：写完一笔才重画一次。
                  RepaintBoundary(
                    child: CustomPaint(
                      painter: _StrokesPainter(this, repaint: _staticTick),
                      isComplex: true,
                      willChange: false,
                    ),
                  ),
                  // 正在写的这一笔单独一层：每来一个笔尖采样只重画这一笔。
                  RepaintBoundary(
                    child: CustomPaint(
                      painter: _ActivePainter(this, repaint: _activeTick),
                      willChange: true,
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

/// 已落笔的笔迹层：只在存下新笔迹、撤销/重做、选中变化时重画。
class _StrokesPainter extends CustomPainter {
  _StrokesPainter(this.state, {required Listenable repaint})
    : super(repaint: repaint);

  final _AnnotationLayerState state;

  @override
  void paint(Canvas canvas, Size size) {
    for (var i = 0; i < state._strokes.length; i++) {
      final Stroke stroke = state._strokes[i];
      _paintStroke(
        canvas,
        size,
        stroke.shape,
        stroke.kind,
        stroke.color,
        stroke.width,
        stroke.points,
      );
      if (state._selected.contains(i)) {
        _paintSelectionBox(canvas, size, stroke);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _StrokesPainter oldDelegate) => false;
}

/// 正在写的这一笔 / 图形预览 / 套索 / 橡皮圈：高频重画，只画当前这点东西。
class _ActivePainter extends CustomPainter {
  _ActivePainter(this.state, {required Listenable repaint})
    : super(repaint: repaint);

  final _AnnotationLayerState state;

  @override
  void paint(Canvas canvas, Size size) {
    final List<Offset>? path = state._lasso;
    if (path != null && path.length >= 2) {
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
      canvas.drawPath(
        p,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.4
          ..color = const Color(0xFF2F6BFF).withValues(alpha: 0.85),
      );
    }

    final StrokePoint? start = state._shapeStart;
    if (start != null) {
      final StrokePoint end = state._shapeEnd ?? start;
      _paintStroke(
        canvas,
        size,
        state._shapeKind,
        PenKind.pen,
        state._currentColor,
        state._currentWidth,
        <StrokePoint>[start, end],
      );
    }

    final List<StrokePoint>? points = state._current;
    if (points != null) {
      _paintStroke(
        canvas,
        size,
        StrokeShape.freehand,
        state._currentKind,
        state._currentColor,
        state._currentWidth,
        points,
      );
    }

    final Offset? eraser = state._eraserPos;
    if (eraser != null) {
      final double radius = math.max(14, size.width * 0.018);
      canvas.drawCircle(
        eraser,
        radius,
        Paint()..color = Colors.white.withValues(alpha: 0.35),
      );
      canvas.drawCircle(
        eraser,
        radius,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.4
          ..color = const Color(0xFF2F6BFF).withValues(alpha: 0.9),
      );
    }
  }

  @override
  bool shouldRepaint(covariant _ActivePainter oldDelegate) =>
      oldDelegate.state != state;
}

void _paintSelectionBox(Canvas canvas, Size size, Stroke stroke) {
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

void _paintStroke(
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
        _paintArrowHead(canvas, a, b, paint);
      case StrokeShape.rect:
        canvas.drawRect(Rect.fromPoints(a, b), paint);
      case StrokeShape.circle:
        canvas.drawOval(Rect.fromPoints(a, b), paint);
      case StrokeShape.freehand:
        break;
    }
    return;
  }

  Offset toPx(StrokePoint p) => Offset(p.x * size.width, p.y * size.height);

  if (kind == PenKind.highlighter) {
    final double w = math.max(1.6, base);
    paint.strokeWidth = w;
    if (points.length == 1) {
      canvas.drawCircle(
        toPx(points.first),
        w / 2,
        Paint()..color = paint.color,
      );
      return;
    }
    canvas.drawPath(_smoothPath(points, size), paint);
    return;
  }

  // 教学批注要的是「从头到尾一样粗」的干净线条，所以不再随压力变宽：
  // 压感只影响手写手感，不落到笔迹上（讲课投影时一闪粗一闪细很花）。
  // 仍然按中点二次贝塞尔把折线磨圆，笔尖画到最新点。
  final List<Offset> p = <Offset>[
    for (final StrokePoint pt in points) toPx(pt),
  ];
  double widthAt(StrokePoint _) => math.max(0.8, base);

  if (p.length == 1) {
    final double r = math.max(0.8, widthAt(points.first) / 2);
    canvas.drawCircle(p.first, r, Paint()..color = paint.color);
    return;
  }
  if (p.length == 2) {
    paint.strokeWidth = widthAt(points[0]);
    canvas.drawLine(p[0], p[1], paint);
    return;
  }

  Offset prevMid = Offset((p[0].dx + p[1].dx) / 2, (p[0].dy + p[1].dy) / 2);
  paint.strokeWidth = widthAt(points[0]);
  canvas.drawLine(p[0], prevMid, paint);
  for (var i = 1; i < p.length - 1; i++) {
    final Offset mid = Offset(
      (p[i].dx + p[i + 1].dx) / 2,
      (p[i].dy + p[i + 1].dy) / 2,
    );
    paint.strokeWidth = widthAt(points[i]);
    final Path seg = Path()
      ..moveTo(prevMid.dx, prevMid.dy)
      ..quadraticBezierTo(p[i].dx, p[i].dy, mid.dx, mid.dy);
    canvas.drawPath(seg, paint);
    prevMid = mid;
  }
  paint.strokeWidth = widthAt(points.last);
  canvas.drawLine(prevMid, p.last, paint);
}

Path _smoothPath(List<StrokePoint> points, Size size) {
  Offset toPx(StrokePoint p) => Offset(p.x * size.width, p.y * size.height);
  final Offset first = toPx(points.first);
  final Path path = Path()..moveTo(first.dx, first.dy);
  if (points.length == 2) {
    final Offset b = toPx(points[1]);
    path.lineTo(b.dx, b.dy);
    return path;
  }
  for (var i = 1; i < points.length - 1; i++) {
    final Offset c = toPx(points[i]);
    final Offset next = toPx(points[i + 1]);
    final Offset mid = Offset((c.dx + next.dx) / 2, (c.dy + next.dy) / 2);
    path.quadraticBezierTo(c.dx, c.dy, mid.dx, mid.dy);
  }
  final Offset last = toPx(points.last);
  path.lineTo(last.dx, last.dy);
  return path;
}

void _paintArrowHead(Canvas canvas, Offset from, Offset to, Paint paint) {
  final double angle = math.atan2(to.dy - from.dy, to.dx - from.dx);
  final double length = math.min(
    22.0,
    math.max(12.0, (to - from).distance * 0.22),
  );
  const double spread = 0.42;
  final Offset a =
      to - Offset(math.cos(angle - spread), math.sin(angle - spread)) * length;
  final Offset b =
      to - Offset(math.cos(angle + spread), math.sin(angle + spread)) * length;
  canvas.drawLine(to, a, paint);
  canvas.drawLine(to, b, paint);
}
