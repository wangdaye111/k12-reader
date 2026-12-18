import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../services/pen_presets.dart';
import '../../theme/app_theme.dart';
import '../pad/raw_tap.dart';

/// 常驻的几支「预设笔」：点一下就用这一格的颜色和粗细。
///
/// 长按某一格弹小menu：用当前笔覆盖这一格 / 删掉这一格。
/// 末尾给一个「+」：把当前的颜色和粗细存成新的一支（最多 [PenPresetStore.limit] 支）。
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
    this.onAdd,
    this.onDelete,
    this.count = 4,
    this.showDivider = false,
    this.showWidth = false,
  });

  final List<PenPreset> presets;

  /// 当前正用着的是第几格；null 表示颜色/粗细被手动改过，不在任何一格上。
  final int? selected;

  final ValueChanged<int> onSelect;

  /// 长按某一格后选「用当前笔覆盖」。
  final ValueChanged<int> onSave;

  /// 点末尾的「+」：新增一支。
  final VoidCallback? onAdd;

  /// 长按某一格后选「删除这支」。
  final ValueChanged<int>? onDelete;

  final int count;

  /// 前面带一条竖分隔线（放在工具条里时用）。
  final bool showDivider;

  /// 圆点下面标出粗细数值（细条里空间不够，就不标）。
  final bool showWidth;

  @override
  Widget build(BuildContext context) {
    final List<Widget> dots = <Widget>[];
    for (var i = 0; i < presets.length && i < count; i++) {
      dots.add(
        _PresetDot(
          preset: presets[i],
          selected: selected == i,
          showLabel: showWidth,
          canDelete: onDelete != null && presets.length > PenPresetStore.minCount,
          onTap: () => onSelect(i),
          onSave: () => onSave(i),
          onDelete: onDelete == null ? null : () => onDelete!(i),
        ),
      );
    }
    final bool canAdd = onAdd != null && presets.length < PenPresetStore.limit;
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
        if (canAdd) _AddDot(onTap: onAdd!),
      ],
    );
  }
}

/// 末尾的「+」：把当前这支笔存成新的一支。
class _AddDot extends StatelessWidget {
  const _AddDot({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: '加一支（用当前颜色和粗细）',
      child: RawTap(
        onTap: onTap,
        borderRadius: BorderRadius.circular(15),
        highlightRadius: BorderRadius.circular(15),
        pressedHighlight: AppTheme.accent.withValues(alpha: 0.10),
        child: SizedBox(
          width: 32,
          height: 32,
          child: Center(
            child: Container(
              width: 24,
              height: 24,
              decoration: const BoxDecoration(
                shape: BoxShape.circle,
                color: Color(0xFFE6E9EF),
              ),
              child: const Icon(
                Icons.add,
                size: 16,
                color: Color(0xFF4B5563),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 画一个笔尖图标：上宽下窄的白色笔头，底部一小截蘸上这支笔的颜色。
class _NibPainter extends CustomPainter {
  const _NibPainter({required this.color, required this.outline});

  final Color color;
  final Color outline;

  @override
  void paint(Canvas canvas, Size size) {
    final double w = size.width;
    final double h = size.height;
    final Path nib = Path()
      ..moveTo(w * 0.12, h * 0.07)
      ..quadraticBezierTo(w * 0.15, 0, w * 0.24, 0)
      ..lineTo(w * 0.76, 0)
      ..quadraticBezierTo(w * 0.85, 0, w * 0.88, h * 0.07)
      ..lineTo(w * 0.60, h * 0.84)
      ..quadraticBezierTo(w * 0.545, h, w * 0.5, h)
      ..quadraticBezierTo(w * 0.455, h, w * 0.40, h * 0.84)
      ..close();

    // 白色笔头主体
    canvas.drawPath(nib, Paint()..color = Colors.white);

    // 底部一小截换成这支笔的颜色（像蘸了墨的笔尖）
    canvas.save();
    canvas.clipPath(nib);
    canvas.drawRect(
      Rect.fromLTRB(0, h * 0.60, w, h),
      Paint()..color = color,
    );
    canvas.restore();

    // 描边
    canvas.drawPath(
      nib,
      Paint()
        ..color = outline
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(covariant _NibPainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.outline != outline;
}

class _PresetDot extends StatefulWidget {
  const _PresetDot({
    required this.preset,
    required this.selected,
    required this.canDelete,
    required this.onTap,
    required this.onSave,
    this.showLabel = false,
    this.onDelete,
  });

  final PenPreset preset;
  final bool selected;
  final bool canDelete;
  final bool showLabel;
  final VoidCallback onTap;
  final VoidCallback onSave;
  final VoidCallback? onDelete;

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
  OverlayEntry? _menu;

  @override
  void dispose() {
    _holdTimer?.cancel();
    _closeMenu();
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
      if (mounted) {
        setState(() => _pressed = false);
      }
      _openMenu();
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
    if (!moved && !fired && _menu == null) {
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

  // ---------------- 长按小菜单 ----------------

  void _openMenu() {
    final RenderBox? box = context.findRenderObject() as RenderBox?;
    final OverlayState? overlay = Overlay.maybeOf(context);
    if (box == null || overlay == null || _menu != null) {
      // 没有 Overlay 的极端情况：直接按「覆盖」处理，至少不会没反应。
      widget.onSave();
      return;
    }
    final Offset at = box.localToGlobal(Offset.zero);
    final Size dot = box.size;
    final Size screen = MediaQuery.sizeOf(context);
    const double cardW = 168;
    const double rowH = 40;
    final int rows = widget.canDelete ? 2 : 1;
    final double cardH = rowH * rows + 8;
    final double left = (at.dx + dot.width / 2 - cardW / 2)
        .clamp(8.0, (screen.width - cardW - 8).clamp(8.0, screen.width));
    // 默认弹在圆点上方，顶到边就改到下方。
    final double below = at.dy + dot.height + 6;
    final double above = at.dy - cardH - 6;
    final double top = above >= 8 ? above : below;

    _menu = OverlayEntry(
      builder: (BuildContext ctx) {
        return Stack(
          children: <Widget>[
            // 点空白处关掉菜单。
            Positioned.fill(
              child: Listener(
                behavior: HitTestBehavior.opaque,
                onPointerDown: (PointerDownEvent _) => _closeMenu(),
                child: const SizedBox.expand(),
              ),
            ),
            Positioned(
              left: left,
              top: top,
              width: cardW,
              child: Material(
                color: Colors.transparent,
                child: Container(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: AppTheme.border),
                    boxShadow: <BoxShadow>[
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.16),
                        blurRadius: 22,
                        offset: const Offset(0, 8),
                      ),
                    ],
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      _MenuRow(
                        icon: Icons.brush_outlined,
                        label: '用当前笔覆盖',
                        onTap: () {
                          _closeMenu();
                          widget.onSave();
                        },
                      ),
                      if (widget.canDelete)
                        _MenuRow(
                          icon: Icons.delete_outline,
                          label: '删除这支',
                          danger: true,
                          onTap: () {
                            _closeMenu();
                            widget.onDelete?.call();
                          },
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
    overlay.insert(_menu!);
  }

  void _closeMenu() {
    _menu?.remove();
    _menu = null;
  }

  @override
  Widget build(BuildContext context) {
    final Color pen = Color(widget.preset.colorValue);
    // 参考图那种笔尖样式：笔尖图标 + 下方粗细数字 + 笔色下划线。
    final Widget nib = SizedBox(
      width: widget.showLabel ? 20 : 17,
      height: widget.showLabel ? 22 : 20,
      child: CustomPaint(
        painter: _NibPainter(
          color: pen,
          outline: widget.selected ? AppTheme.accent : const Color(0xFF7A828F),
        ),
      ),
    );

    if (!widget.showLabel) {
      // 阅读器底部细条太矮，只放笔尖。
      return Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: _down,
        onPointerUp: _up,
        onPointerCancel: _cancel,
        child: Tooltip(
          message: '点一下用这支 · 长按管理（覆盖 / 删除）',
          child: Container(
            width: 30,
            height: 30,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(9),
              color: widget.selected
                  ? AppTheme.accent.withValues(alpha: 0.10)
                  : (_pressed
                        ? AppTheme.accent.withValues(alpha: 0.08)
                        : null),
              border: Border.all(
                color: widget.selected ? AppTheme.accent : Colors.transparent,
                width: 1.4,
              ),
            ),
            child: nib,
          ),
        ),
      );
    }

    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: _down,
      onPointerUp: _up,
      onPointerCancel: _cancel,
      child: Tooltip(
        message: '点一下用这支 · 长按管理（覆盖 / 删除）',
        child: Container(
          width: 38,
          height: 46,
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(vertical: 2),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(11),
            color: widget.selected
                ? AppTheme.accent.withValues(alpha: 0.10)
                : (_pressed ? AppTheme.accent.withValues(alpha: 0.06) : null),
            border: Border.all(
              color: widget.selected ? AppTheme.accent : Colors.transparent,
              width: 1.4,
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              nib,
              const SizedBox(height: 1),
              Text(
                widget.preset.width.toStringAsFixed(1),
                style: TextStyle(
                  fontSize: 9.5,
                  height: 1.0,
                  fontWeight: FontWeight.w600,
                  color: widget.selected
                      ? AppTheme.accent
                      : AppTheme.textSecondary,
                ),
              ),
              const SizedBox(height: 2.5),
              Container(
                width: 18,
                height: 2.4,
                decoration: BoxDecoration(
                  color: pen,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MenuRow extends StatelessWidget {
  const _MenuRow({
    required this.icon,
    required this.label,
    required this.onTap,
    this.danger = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final Color fg = danger ? const Color(0xFFD93B3B) : AppTheme.textPrimary;
    return RawTap(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      highlightRadius: BorderRadius.circular(10),
      pressedHighlight: const Color(0x12111827),
      child: Container(
        height: 40,
        margin: const EdgeInsets.symmetric(horizontal: 4),
        padding: const EdgeInsets.symmetric(horizontal: 10),
        alignment: Alignment.centerLeft,
        child: Row(
          children: <Widget>[
            Icon(icon, size: 16, color: fg),
            const SizedBox(width: 8),
            Text(
              label,
              style: TextStyle(
                fontSize: 13,
                color: fg,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }
}