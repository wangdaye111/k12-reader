import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../services/annotation_store.dart';
import '../../theme/app_theme.dart';
import 'global_ink.dart';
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

  void dispose() {
    inkEnabled.dispose();
    penToggleVisible.dispose();
    inkVisible.dispose();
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

class _AppShellState extends State<AppShell> {
  final AppShellController _controller = AppShellController();
  final GlobalInkController _ink = GlobalInkController();

  bool _padOpen = false;

  @override
  void dispose() {
    _controller.dispose();
    _ink.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final Size screen = MediaQuery.sizeOf(context);
    final double padWidth = math.min(screen.width - 32, 940);
    final double padHeight = math.min(620, screen.height * 0.62);

    return AppShellScope(
      controller: _controller,
      // 指针事件由这一层「旁听」，它包在 Stack 外面，因此不会挡住任何按钮。
      child: GlobalInkSurface(
        controller: _ink,
        canDraw: () => _controller.inkEnabled.value && !_padOpen,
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

            // 草稿纸面板
            AnimatedPositioned(
              duration: const Duration(milliseconds: 240),
              curve: Curves.easeOutCubic,
              left: (screen.width - padWidth) / 2,
              width: padWidth,
              height: padHeight,
              bottom: _padOpen ? 18 : -(padHeight + 60),
              child: ScratchPad(
                store: widget.store,
                onClose: () => setState(() => _padOpen = false),
              ),
            ),

            // 右侧按钮：笔开关 + 草稿纸
            AnimatedPositioned(
              duration: const Duration(milliseconds: 240),
              curve: Curves.easeOutCubic,
              right: 16,
              bottom: _padOpen ? 18 + padHeight + 12 : 16,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  _PadToggleButton(
                    open: _padOpen,
                    onTap: () => setState(() => _padOpen = !_padOpen),
                  ),
                ],
              ),
            ),
          ],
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
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(24),
          onTap: onTap,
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
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: onTap,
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
      ),
    );
  }
}
