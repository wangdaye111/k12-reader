import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../models/annotation.dart';

/// 全局墨迹：在任何页面上直接提笔书写。
///
/// 关键约束：它**不能拦截任何点击**，所以指针事件由一个「祖先 Listener」旁听，
/// 笔迹显示则由一个「IgnorePointer + CustomPaint」负责。这样书库、工具栏的按钮
/// 照常响应，而笔照样能落下。
class GlobalInkController extends ChangeNotifier {
  /// 已经写完的笔画。
  final List<Stroke> strokes = <Stroke>[];

  /// 正在写的这一笔。
  List<StrokePoint>? live;

  /// 屏幕尺寸，用于把像素坐标归一化。
  Size surface = Size.zero;

  int? pointer;
  double travel = 0;
  Offset? last;

  bool get hasInk => strokes.isNotEmpty;

  /// 落笔。
  bool begin(PointerDownEvent e) {
    if (pointer != null) {
      return false;
    }
    pointer = e.pointer;
    last = e.localPosition;
    travel = 0;
    live = <StrokePoint>[_normalize(e.localPosition, e.pressure)];
    notifyListeners();
    return true;
  }

  void extend(PointerMoveEvent e) {
    if (pointer != e.pointer || live == null) {
      return;
    }
    final Offset p = e.localPosition;
    final Offset? prev = last;
    if (prev != null) {
      travel += (p - prev).distance;
      // 抽稀：离上一个采样点太近就跳过，避免点过密。
      if ((p - prev).distance < 1.6) {
        return;
      }
    }
    last = p;
    live!.add(_normalize(p, e.pressure));
    notifyListeners();
  }

  /// 抬笔。移动距离过小视为「点击按钮」而非写字，直接丢弃。
  void end(int id) {
    if (pointer != id) {
      return;
    }
    final List<StrokePoint>? pts = live;
    pointer = null;
    live = null;
    last = null;
    if (pts != null && pts.length >= 3 && travel >= 6) {
      strokes.add(
        Stroke(
          kind: PenKind.pen,
          color: _colorValue,
          width: widthRatio,
          points: List<StrokePoint>.unmodifiable(pts),
        ),
      );
    }
    notifyListeners();
  }

  void cancel(int id) {
    if (pointer != id) {
      return;
    }
    pointer = null;
    live = null;
    last = null;
    notifyListeners();
  }

  /// 撤销最后一笔。
  void undo() {
    if (strokes.isEmpty) {
      return;
    }
    strokes.removeLast();
    notifyListeners();
  }

  void clear() {
    if (strokes.isEmpty && live == null) {
      return;
    }
    strokes.clear();
    live = null;
    pointer = null;
    notifyListeners();
  }

  StrokePoint _normalize(Offset p, double pressure) {
    final Size s = surface;
    final double w = s.width <= 0 ? 1 : s.width;
    final double h = s.height <= 0 ? 1 : s.height;
    return StrokePoint(
      (p.dx / w).clamp(0.0, 1.0),
      (p.dy / h).clamp(0.0, 1.0),
      pressure <= 0 ? 0.6 : pressure.clamp(0.15, 1.0),
    );
  }

  /// 全局墨迹固定用红色，在黑白教材上最醒目。
  static const int _colorValue = 0xFFE03E36;

  /// 线宽（占屏幕宽度的比例）。
  double widthRatio = 0.0034;

  Color get color => Color(_colorValue);
}

/// 旁听指针、把笔迹交给 [GlobalInkController]。
class GlobalInkSurface extends StatefulWidget {
  const GlobalInkSurface({
    super.key,
    required this.controller,
    required this.canDraw,
    required this.child,
  });

  final GlobalInkController controller;

  /// 当前是否允许落笔（阅读器、草稿纸展开时会让开，交给各自的批注层）。
  final bool Function() canDraw;

  final Widget child;

  @override
  State<GlobalInkSurface> createState() => _GlobalInkSurfaceState();
}

class _GlobalInkSurfaceState extends State<GlobalInkSurface> {
  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        widget.controller.surface = Size(
          constraints.maxWidth,
          constraints.maxHeight,
        );
        return Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: (PointerDownEvent e) {
            if (!widget.canDraw()) {
              return;
            }
            widget.controller.begin(e);
          },
          onPointerMove: (PointerMoveEvent e) {
            if (!widget.canDraw()) {
              return;
            }
            widget.controller.extend(e);
          },
          onPointerUp: (PointerUpEvent e) => widget.controller.end(e.pointer),
          onPointerCancel: (PointerCancelEvent e) =>
              widget.controller.cancel(e.pointer),
          child: widget.child,
        );
      },
    );
  }
}

/// 把全局墨迹画出来。只负责显示，绝不接收事件。
class GlobalInkPainter extends CustomPainter {
  GlobalInkPainter({required this.controller}) : super(repaint: controller);

  final GlobalInkController controller;

  @override
  void paint(Canvas canvas, Size size) {
    for (final Stroke s in controller.strokes) {
      _drawStroke(canvas, size, s.points, s.color, s.width);
    }
    final List<StrokePoint>? live = controller.live;
    if (live != null && live.length > 1) {
      _drawStroke(
        canvas,
        size,
        live,
        controller.color.toARGB32(),
        controller.widthRatio,
      );
    }
  }

  void _drawStroke(
    Canvas canvas,
    Size size,
    List<StrokePoint> points,
    int color,
    double widthRatio,
  ) {
    if (points.length < 2) {
      return;
    }
    final double baseWidth = math.max(1.2, widthRatio * size.width);
    final Paint paint = Paint()
      ..color = Color(color)
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    var prev = Offset(
      points.first.x * size.width,
      points.first.y * size.height,
    );
    for (var i = 1; i < points.length; i++) {
      final StrokePoint sp = points[i];
      final Offset cur = Offset(sp.x * size.width, sp.y * size.height);
      // 压感不参与线宽：批注要一样粗，投影时才不会忽粗忽细。
      paint.strokeWidth = baseWidth;
      canvas.drawLine(prev, cur, paint);
      prev = cur;
    }
  }

  @override
  bool shouldRepaint(GlobalInkPainter oldDelegate) => false;
}
