import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../../services/annotation_store.dart';
import '../../theme/app_theme.dart';
import 'global_ink.dart';
import 'raw_tap.dart';
import 'scratch_pad.dart';

/// 全应用共享的状态。
class AppShellController {
  /// 全局墨迹是否允许落笔。
  ///
  /// 默认关闭：只有教材 / 试卷这些「正在看的页面」（阅读器）才该落笔，
  /// 书库、封面卡片、材料列表这些地方点着是选东西，画上红线只会碍事。
  final ValueNotifier<bool> inkEnabled = ValueNotifier<bool>(false);

  /// 右下角「随时可写」按钮是否显示。默认不显示，理由同上。
  final ValueNotifier<bool> penToggleVisible = ValueNotifier<bool>(false);

  /// 全局笔迹是否显示。默认关，历史遗留的红笔也不会再冒出来盖住页面。
  final ValueNotifier<bool> inkVisible = ValueNotifier<bool>(false);

  /// 右下角「草稿纸」悬浮按钮是否显示。
  ///
  /// 拍照页右下角有自己的「完成」确认按钮，和草稿纸按钮叠在一起会点错，
  /// 所以进出相机这类全屏工具页时由页面自己临时隐藏它。
  final ValueNotifier<bool> scratchButtonVisible = ValueNotifier<bool>(true);

  void dispose() {
    inkEnabled.dispose();
    penToggleVisible.dispose();
    inkVisible.dispose();
    scratchButtonVisible.dispose();
  }
}

/// 让下层页面（如阅读器）拿到 [AppShellController]。
class AppShellScope extends InheritedWidget {
  const AppShellScope({
    super.key,
    required this.controller,
    required super.child,
  });

  final AppShellController controller;

  static AppShellController? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AppShellScope>()?.controller;

  @override
  bool updateShouldNotify(AppShellScope oldWidget) =>
      controller != oldWidget.controller;
}

/// 应用外壳：把「草稿纸」叠在所有页面之上。
///
/// 笔不在这里：只有正在看的教材页 / 试卷页（阅读器）里才能落笔，
/// 书库、封面卡片、材料列表这些地方点一下是「选它」，画上红线只会碍事。
/// 草稿纸是唯一例外——它是一张浮在最上面的纸，任何页面都能调出来算题，
/// 关掉就回去，正在讲的那页不动。
class AppShell extends StatefulWidget {
  const AppShell({super.key, required this.child, required this.store});

  final Widget child;
  final AnnotationStore store;

  @override
  State<AppShell> createState() => _AppShellState();
}

/// 窗口态草稿纸的最小尺寸。
const double _padMinW = 360;
const double _padMinH = 300;

/// 草稿窗口默认占屏幕右半边（上下避开状态栏和底部横条）。
Rect _defaultPadRect(Size screen, EdgeInsets insets) {
  final double half = screen.width / 2;
  final double top = insets.top;
  final double h = math.max(0.0, screen.height - insets.top - insets.bottom);
  return Rect.fromLTWH(half, top, half, h);
}

/// 把草稿窗口夹在屏幕内，并且不小于最小尺寸。
Rect _clampPadRect(Rect r, Size screen) {
  final double minW = math.min(_padMinW, screen.width);
  final double minH = math.min(_padMinH, screen.height);
  final double w = r.width.clamp(minW, screen.width).toDouble();
  final double h = r.height.clamp(minH, screen.height).toDouble();
  final double left = r.left
      .clamp(0.0, math.max(0.0, screen.width - w))
      .toDouble();
  final double top = r.top
      .clamp(0.0, math.max(0.0, screen.height - h))
      .toDouble();
  return Rect.fromLTWH(left, top, w, h);
}

/// 草稿窗口上按住后能拖动的区域。
enum _PadDragMode {
  none,
  move,
  topLeft,
  topRight,
  bottomLeft,
  bottomRight,
  left,
  right,
  bottom,
}

class _AppShellState extends State<AppShell> {
  final AppShellController _controller = AppShellController();
  final GlobalInkController _ink = GlobalInkController();

  bool _padOpen = false;
  bool _padFullscreen = false;

  /// 窗口态的草稿位置与大小（屏幕坐标）；null 时用默认的贴底居中尺寸。
  Rect? _padRect;

  /// 最近一次布局拿到的屏幕尺寸，拖动 / 改大小时用来做边界夹紧。
  Size _screen = Size.zero;

  /// 正在拖动 / 改大小（这时位置变化不做补间动画，直接跟手）。
  bool _padDragging = false;

  // —— 窗口态：拖标题栏移动、拖四角/边缘改大小 ——
  int? _dragPointer;
  _PadDragMode _dragMode = _PadDragMode.none;
  Offset _dragStartPos = Offset.zero;
  Rect _dragStartRect = Rect.zero;
  bool _dragEngaged = false;

  @override
  void dispose() {
    _controller.dispose();
    _ink.dispose();
    super.dispose();
  }

  // ---------------- 指针事件：草稿窗口拖动 / 改大小 ----------------

  void _onRootPointerDown(PointerDownEvent e) {
    final bool canDrag =
        e.kind == PointerDeviceKind.touch || e.kind == PointerDeviceKind.mouse;
    if (!canDrag) {
      return;
    }
    if (_dragPointer != null) {
      // 拖窗口时又落下一根手指：放弃拖动，恢复原位。
      _cancelPadDrag();
      return;
    }
    if (!_padOpen || _padFullscreen || _padRect == null) {
      return;
    }
    final _PadDragMode mode = _padDragModeAt(e.localPosition, _padRect!);
    if (mode == _PadDragMode.none) {
      return;
    }
    _dragPointer = e.pointer;
    _dragMode = mode;
    _dragStartPos = e.localPosition;
    _dragStartRect = _padRect!;
    _dragEngaged = false;
  }

  void _onRootPointerMove(PointerMoveEvent e) {
    if (e.pointer != _dragPointer) {
      return;
    }
    final Offset total = e.localPosition - _dragStartPos;
    if (!_dragEngaged) {
      if (total.distance < 8) {
        return;
      }
      _dragEngaged = true;
      setState(() => _padDragging = true);
    }
    _applyPadDrag(total);
  }

  void _onRootPointerEnd(PointerEvent e) {
    if (e.pointer == _dragPointer) {
      _dragPointer = null;
      _dragMode = _PadDragMode.none;
      _dragEngaged = false;
      if (_padDragging) {
        setState(() => _padDragging = false);
      }
    }
  }

  /// 判断按在草稿窗口的什么位置：四角 / 左右底边 / 标题把手区 / 都不是。
  _PadDragMode _padDragModeAt(Offset p, Rect r) {
    const double corner = 28; // 角上热区边长
    const double edge = 12; // 边缘热区厚度
    const double headerH = 52; // 标题栏高度
    const double titleZone = 88; // 标题栏左侧「把手 + 标题」区宽度

    final bool withinX = p.dx >= r.left - edge && p.dx <= r.right + edge;
    final bool withinY = p.dy >= r.top - edge && p.dy <= r.bottom + edge;
    if (!withinX || !withinY) {
      return _PadDragMode.none;
    }
    final bool atLeft = p.dx <= r.left + corner;
    final bool atRight = p.dx >= r.right - corner;
    final bool atTop = p.dy <= r.top + corner;
    final bool atBottom = p.dy >= r.bottom - corner;
    if (atLeft && atTop) {
      return _PadDragMode.topLeft;
    }
    if (atRight && atTop) {
      return _PadDragMode.topRight;
    }
    if (atLeft && atBottom) {
      return _PadDragMode.bottomLeft;
    }
    if (atRight && atBottom) {
      return _PadDragMode.bottomRight;
    }
    if (p.dx <= r.left + edge &&
        p.dy > r.top + corner &&
        p.dy < r.bottom - corner) {
      return _PadDragMode.left;
    }
    if (p.dx >= r.right - edge &&
        p.dy > r.top + corner &&
        p.dy < r.bottom - corner) {
      return _PadDragMode.right;
    }
    if (p.dy >= r.bottom - edge &&
        p.dx > r.left + corner &&
        p.dx < r.right - corner) {
      return _PadDragMode.bottom;
    }
    if (p.dy >= r.top &&
        p.dy <= r.top + headerH &&
        p.dx >= r.left + corner &&
        p.dx <= r.left + titleZone) {
      return _PadDragMode.move;
    }
    return _PadDragMode.none;
  }

  void _applyPadDrag(Offset d) {
    final Rect r = _dragStartRect;
    final Size s = _screen;
    if (s.isEmpty) {
      return;
    }
    final double minW = math.min(_padMinW, s.width);
    final double minH = math.min(_padMinH, s.height);
    double left = r.left;
    double top = r.top;
    double right = r.right;
    double bottom = r.bottom;
    switch (_dragMode) {
      case _PadDragMode.none:
        return;
      case _PadDragMode.move:
        left = (r.left + d.dx).clamp(0.0, s.width - r.width).toDouble();
        top = (r.top + d.dy).clamp(0.0, s.height - r.height).toDouble();
        right = left + r.width;
        bottom = top + r.height;
      case _PadDragMode.topLeft:
        left = (r.left + d.dx).clamp(0.0, r.right - minW).toDouble();
        top = (r.top + d.dy).clamp(0.0, r.bottom - minH).toDouble();
      case _PadDragMode.topRight:
        right = (r.right + d.dx).clamp(r.left + minW, s.width).toDouble();
        top = (r.top + d.dy).clamp(0.0, r.bottom - minH).toDouble();
      case _PadDragMode.bottomLeft:
        left = (r.left + d.dx).clamp(0.0, r.right - minW).toDouble();
        bottom = (r.bottom + d.dy).clamp(r.top + minH, s.height).toDouble();
      case _PadDragMode.bottomRight:
        right = (r.right + d.dx).clamp(r.left + minW, s.width).toDouble();
        bottom = (r.bottom + d.dy).clamp(r.top + minH, s.height).toDouble();
      case _PadDragMode.left:
        left = (r.left + d.dx).clamp(0.0, r.right - minW).toDouble();
      case _PadDragMode.right:
        right = (r.right + d.dx).clamp(r.left + minW, s.width).toDouble();
      case _PadDragMode.bottom:
        bottom = (r.bottom + d.dy).clamp(r.top + minH, s.height).toDouble();
    }
    setState(() {
      _padRect = Rect.fromLTRB(left, top, right, bottom);
    });
  }

  /// 放弃这次拖动 / 改大小：窗口回到按下去之前的位置。
  void _cancelPadDrag() {
    if (_dragPointer == null) {
      return;
    }
    final bool restore = _dragEngaged;
    final Rect before = _dragStartRect;
    _dragPointer = null;
    _dragMode = _PadDragMode.none;
    _dragEngaged = false;
    if (_padDragging || restore) {
      setState(() {
        _padDragging = false;
        if (restore) {
          _padRect = before;
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final Size screen = MediaQuery.sizeOf(context);
    final EdgeInsets insets = MediaQuery.paddingOf(context);
    _screen = screen;
    final Rect windowRect = _clampPadRect(
      _padRect ?? _defaultPadRect(screen, insets),
      screen,
    );
    _padRect = windowRect;
    // 收起来时停在屏幕下方，弹出来时从原来的窗口位置滑上去 / 撑开到全屏。
    final Rect padTarget = !_padOpen
        ? Rect.fromLTWH(
            windowRect.left,
            screen.height + 40,
            windowRect.width,
            windowRect.height,
          )
        : (_padFullscreen ? Offset.zero & screen : windowRect);
    final Duration padDuration = _padDragging
        ? Duration.zero
        : const Duration(milliseconds: 240);

    return AppShellScope(
      controller: _controller,
      // 指针事件由这一层「旁听」，它包在 Stack 外面，因此不会挡住任何按钮。
      child: GlobalInkSurface(
        controller: _ink,
        canDraw: () => _controller.inkEnabled.value && !_padOpen,
        child: Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: _onRootPointerDown,
          onPointerMove: _onRootPointerMove,
          onPointerUp: _onRootPointerEnd,
          onPointerCancel: _onRootPointerEnd,
          child: Stack(
            children: <Widget>[
              widget.child,

              // 笔迹显示层：只画不接收事件。
              Positioned.fill(
                child: ValueListenableBuilder<bool>(
                  valueListenable: _controller.inkVisible,
                  builder: (BuildContext context, bool visible, Widget? _) {
                    if (!visible) {
                      return const SizedBox.shrink();
                    }
                    return IgnorePointer(
                      child: CustomPaint(
                        painter: GlobalInkPainter(controller: _ink),
                      ),
                    );
                  },
                ),
              ),

              // 左下角：撤销 / 清除全局涂写
              Positioned(
                left: 16,
                bottom: 16,
                child: ValueListenableBuilder<bool>(
                  valueListenable: _controller.inkVisible,
                  builder: (BuildContext context, bool visible, Widget? _) {
                    if (!visible) {
                      return const SizedBox.shrink();
                    }
                    return AnimatedBuilder(
                      animation: _ink,
                      builder: (BuildContext context, Widget? _) {
                        if (!_ink.hasInk) {
                          return const SizedBox.shrink();
                        }
                        return Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            _PadPill(
                              icon: Icons.undo,
                              label: '撤销',
                              onTap: _ink.undo,
                            ),
                            const SizedBox(width: 8),
                            _PadPill(
                              icon: Icons.cleaning_services_outlined,
                              label: '清除涂写',
                              onTap: _ink.clear,
                            ),
                          ],
                        );
                      },
                    );
                  },
                ),
              ),

              // 草稿纸：窗口态位置大小可拖；全屏态铺满整屏盖在所有页面之上。
              AnimatedPositioned(
                duration: padDuration,
                curve: Curves.easeOutCubic,
                left: padTarget.left,
                top: padTarget.top,
                width: padTarget.width,
                height: padTarget.height,
                child: ScratchPad(
                  store: widget.store,
                  fullscreen: _padOpen && _padFullscreen,
                  onToggleFullscreen: () {
                    if (!_padOpen) {
                      return;
                    }
                    setState(() => _padFullscreen = !_padFullscreen);
                  },
                  onClose: () => setState(() {
                    _padOpen = false;
                    _padFullscreen = false;
                  }),
                ),
              ),

              // 右下角按钮：草稿收起后才露出来，点一下以窗口态调出草稿纸。
              ValueListenableBuilder<bool>(
                valueListenable: _controller.scratchButtonVisible,
                builder: (BuildContext context, bool showButton, Widget? _) {
                  if (!showButton || _padOpen) {
                    return const SizedBox.shrink();
                  }
                  return Positioned(
                    right: 16,
                    bottom: 16,
                    child: _PadToggleButton(
                      open: false,
                      onTap: () => setState(() {
                        _padOpen = true;
                        _padFullscreen = false;
                      }),
                    ),
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PadToggleButton extends StatelessWidget {
  const _PadToggleButton({required this.open, required this.onTap});

  final bool open;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return _RoundButton(
      tooltip: open ? '收起草稿纸' : '调出草稿纸',
      icon: open ? Icons.keyboard_arrow_down : Icons.sticky_note_2_outlined,
      highlighted: open,
      onTap: onTap,
    );
  }
}

class _RoundButton extends StatelessWidget {
  const _RoundButton({
    required this.tooltip,
    required this.icon,
    required this.highlighted,
    required this.onTap,
  });

  final String tooltip;
  final IconData icon;
  final bool highlighted;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: RawTap(
        onTap: onTap,
        borderRadius: BorderRadius.circular(24),
        highlightRadius: BorderRadius.circular(24),
        child: Container(
          width: 48,
          height: 48,
          decoration: BoxDecoration(
            color: highlighted
                ? AppTheme.accent
                : AppTheme.surface.withValues(alpha: 0.94),
            borderRadius: BorderRadius.circular(24),
            border: Border.all(
              color: highlighted ? AppTheme.accent : AppTheme.border,
            ),
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.14),
                blurRadius: 18,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: Icon(
            icon,
            size: 21,
            color: highlighted ? Colors.white : AppTheme.textPrimary,
          ),
        ),
      ),
    );
  }
}

class _PadPill extends StatelessWidget {
  const _PadPill({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return RawTap(
      onTap: onTap,
      borderRadius: BorderRadius.circular(18),
      highlightRadius: BorderRadius.circular(18),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: AppTheme.surface.withValues(alpha: 0.95),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: AppTheme.border),
          boxShadow: <BoxShadow>[
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.10),
              blurRadius: 14,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(icon, size: 15, color: AppTheme.textSecondary),
            const SizedBox(width: 6),
            Text(
              label,
              style: const TextStyle(
                fontSize: 12,
                color: AppTheme.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
