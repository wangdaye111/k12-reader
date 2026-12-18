import 'package:material_ui/material_ui.dart';

/// 用原始指针事件判定的「点一下」。
///
/// 为什么不用 InkWell / GestureDetector：Apple Pencil 落笔时经常被手势竞技场
/// 判成「没有移动的拖拽」，点击就丢了，只能用手点。这里按下记位置、抬起比对
/// 位移和时长，笔、手指、鼠标走同一条路径。
class RawTap extends StatefulWidget {
  const RawTap({
    super.key,
    required this.child,
    this.onTap,
    this.pressedHighlight = const Color(0x14111827),
    this.borderRadius,
    this.highlightRadius,
  });

  final Widget child;
  final VoidCallback? onTap;

  /// 按下时的底色，null 表示不做按压反馈。
  final Color? pressedHighlight;

  final BorderRadius? borderRadius;

  /// 高亮圈的圆角；不传就用 [borderRadius]。
  final BorderRadius? highlightRadius;

  @override
  State<RawTap> createState() => _RawTapState();
}

class _RawTapState extends State<RawTap> {
  static const double _slop = 12;
  static const Duration _maxHold = Duration(milliseconds: 900);

  int? _pointer;
  Offset _downAt = Offset.zero;
  DateTime _downTime = DateTime.fromMillisecondsSinceEpoch(0);
  bool _pressed = false;

  bool get _enabled => widget.onTap != null;

  void _down(PointerDownEvent e) {
    if (!_enabled || _pointer != null) {
      return;
    }
    _pointer = e.pointer;
    _downAt = e.localPosition;
    _downTime = DateTime.now();
    setState(() => _pressed = true);
  }

  void _up(PointerUpEvent e) {
    if (e.pointer != _pointer) {
      return;
    }
    final bool moved = (e.localPosition - _downAt).distance > _slop;
    final bool tooSlow = DateTime.now().difference(_downTime) > _maxHold;
    _pointer = null;
    if (mounted) {
      setState(() => _pressed = false);
    }
    if (!moved && !tooSlow) {
      widget.onTap?.call();
    }
  }

  @override
  Widget build(BuildContext context) {
    final Color? hi = widget.pressedHighlight;
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: _down,
      onPointerUp: _up,
      onPointerCancel: (PointerCancelEvent e) {
        if (e.pointer == _pointer) {
          _pointer = null;
          if (mounted) {
            setState(() => _pressed = false);
          }
        }
      },
      child: Stack(
        children: <Widget>[
          widget.child,
          if (_pressed && hi != null)
            Positioned.fill(
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: hi,
                    borderRadius: widget.highlightRadius ?? widget.borderRadius,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}