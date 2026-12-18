import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../services/pen_presets.dart';
import '../../theme/app_theme.dart';

/// 常驻的几支「预设笔」：点一下就用这一格的颜色和粗细，长按把当前的颜色
/// 和粗细存进这一格。阅读器和草稿纸共用。
///
/// 点按判定走原始指针事件（和草稿纸顶栏一致）：InkWell 那种手势竞技场在
/// Apple Pencil 下经常判不出点击。
class PresetPenBar extends StatelessWidget {
  const PresetPenBar({
    super.key,
    required this.presets,
    required this.selected,
    required this.onSelect,
    required this.onSave,
    this.count = 4,
    this.showDivider = false,
  });

  final List<PenPreset> presets;

  /// 当前正用着的是第几格；null 表示颜色/粗细被手动改过，不在任何一格上。
  final int? selected;

  final ValueChanged<int> onSelect;

  /// 长按某一格：把当前颜色 + 粗细覆盖进去。
  final ValueChanged<int> onSave;

  final int count;

  /// 前面带一条竖分隔线（放在工具条里时用）。
  final bool showDivider;

  @override
  Widget build(BuildContext context) {
    final List<Widget> dots = <Widget>[];
    for (var i = 0; i < presets.length && i < count; i++) {
      dots.add(
        _PresetDot(
          preset: presets[i],
          selected: selected == i,
          onTap: () => onSelect(i),
          onLongPress: () => onSave(i),
        ),
      );
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (showDivider)
          Container(
            width: 1,
            height: 20,
            margin: const EdgeInsets.symmetric(horizontal: 6),
            color: AppTheme.border,
          ),
        ...dots,
      ],
    );
  }
}

class _PresetDot extends StatefulWidget {
  const _PresetDot({
    required this.preset,
    required this.selected,
    required this.onTap,
    required this.onLongPress,
  });

  final PenPreset preset;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  State<_PresetDot> createState() => _PresetDotState();
}

class _PresetDotState extends State<_PresetDot> {
  static const Duration _holdFor = Duration(milliseconds: 550);

  int? _pointer;
  Offset _downAt = Offset.zero;
  Timer? _holdTimer;
  bool _pressed = false;
  bool _fired = false;

  @override
  void dispose() {
    _holdTimer?.cancel();
    super.dispose();
  }

  void _down(PointerDownEvent e) {
    if (_pointer != null) {
      return;
    }
    _pointer = e.pointer;
    _downAt = e.localPosition;
    _fired = false;
    setState(() => _pressed = true);
    _holdTimer?.cancel();
    _holdTimer = Timer(_holdFor, () {
      if (!mounted || _pointer == null) {
        return;
      }
      _fired = true;
      widget.onLongPress();
      if (mounted) {
        setState(() => _pressed = false);
      }
    });
  }

  void _up(PointerUpEvent e) {
    if (e.pointer != _pointer) {
      return;
    }
    _holdTimer?.cancel();
    final bool moved = (e.localPosition - _downAt).distance > 12;
    final bool fired = _fired;
    _pointer = null;
    _fired = false;
    if (mounted) {
      setState(() => _pressed = false);
    }
    if (!moved && !fired) {
      widget.onTap();
    }
  }

  void _cancel(PointerCancelEvent e) {
    if (e.pointer != _pointer) {
      return;
    }
    _holdTimer?.cancel();
    _pointer = null;
    _fired = false;
    if (mounted) {
      setState(() => _pressed = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    // 圆点的直径跟着粗细走，一眼能看出哪支细、哪支粗。
    final double dot = (6 + widget.preset.width * 1.5).clamp(8.0, 20.0);
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: _down,
      onPointerUp: _up,
      onPointerCancel: _cancel,
      child: Tooltip(
        message: '点一下用这支 · 长按把当前颜色和粗细存进来',
        child: Container(
          width: 30,
          height: 30,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: _pressed ? AppTheme.accent.withValues(alpha: 0.12) : null,
            border: Border.all(
              color: widget.selected ? AppTheme.accent : Colors.transparent,
              width: 2,
            ),
          ),
          child: Container(
            width: dot,
            height: dot,
            decoration: BoxDecoration(
              color: Color(widget.preset.colorValue),
              shape: BoxShape.circle,
              border: Border.all(
                color: Colors.black.withValues(alpha: 0.12),
                width: 0.8,
              ),
            ),
          ),
        ),
      ),
    );
  }
}