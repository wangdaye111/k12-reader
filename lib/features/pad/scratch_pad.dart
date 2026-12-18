import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../services/annotation_store.dart';
import '../../services/pen_presets.dart';
import '../../theme/app_theme.dart';
import '../reader/annotation_layer.dart';
import '../reader/preset_pen_bar.dart';

const List<Color> _palette = <Color>[
  Color(0xFF1B1F24),
  Color(0xFFE5484D),
  Color(0xFF2F6BFF),
  Color(0xFF12A594),
  Color(0xFFF5B301),
  Color(0xFF8E4EC6),
];

/// 草稿纸：任何页面都能调出的空白书写层。
///
/// 内容按「书 + 页」机制存在 [AnnotationStore] 里（虚拟书 [padBookId]），
/// 关掉再打开、重启 App 都还在。
/// 两种形态：[fullscreen] 为 true 时铺满整屏；否则是可拖、可改大小的窗口。
class ScratchPad extends StatefulWidget {
  const ScratchPad({
    super.key,
    required this.store,
    required this.onClose,
    this.fullscreen = false,
    this.onToggleFullscreen,
  });

  static const String padBookId = 'scratchpad';

  final AnnotationStore store;

  /// 收起草稿纸。
  final VoidCallback onClose;

  /// 当前是否全屏铺满。
  final bool fullscreen;

  /// 在窗口 / 全屏之间切换。
  final VoidCallback? onToggleFullscreen;

  @override
  State<ScratchPad> createState() => _ScratchPadState();
}

class _ScratchPadState extends State<ScratchPad> {
  final GlobalKey<AnnotationLayerState> _layerKey =
      GlobalKey<AnnotationLayerState>();

  ReaderTool _tool = ReaderTool.pen;
  Color _color = _palette[2];
  double _widthValue = 4.5;

  /// 和阅读器共用同一份预设笔；这里改了，阅读器那边也是改过的。
  List<PenPreset> _presets = PenPresetStore.defaults;
  int? _presetIndex;

  /// iPad 上默认只认 Apple Pencil；桌面临时预览时允许鼠标/手指。
  late final bool _allowPointerDrawing =
      kIsWeb ||
      defaultTargetPlatform == TargetPlatform.windows ||
      defaultTargetPlatform == TargetPlatform.macOS ||
      defaultTargetPlatform == TargetPlatform.linux;

  AnnotationLayerState? get _layer => _layerKey.currentState;

  @override
  void initState() {
    super.initState();
    PenPresetStore.load().then((List<PenPreset> list) {
      if (mounted) {
        setState(() => _presets = list);
      }
    });
  }

  void _applyPreset(int index) {
    if (index < 0 || index >= _presets.length) {
      return;
    }
    final PenPreset p = _presets[index];
    setState(() {
      _tool = ReaderTool.pen;
      _color = Color(p.colorValue);
      _widthValue = p.width;
      _presetIndex = index;
    });
  }

  /// 长按某格：把当前颜色 + 粗细存进这一格，阅读器那边同步生效。
  void _savePresetHere(int index) {
    if (index < 0 || index >= _presets.length) {
      return;
    }
    final List<PenPreset> next = List<PenPreset>.of(_presets);
    next[index] = PenPreset(colorValue: _color.toARGB32(), width: _widthValue);
    setState(() {
      _presets = next;
      _presetIndex = index;
    });
    PenPresetStore.save(next);
  }

  /// 末尾的「+」：把当前颜色 + 粗细存成新的一支。
  void _addPreset() {
    if (_presets.length >= PenPresetStore.limit) {
      return;
    }
    final List<PenPreset> next = <PenPreset>[
      ..._presets,
      PenPreset(colorValue: _color.toARGB32(), width: _widthValue),
    ];
    setState(() {
      _presets = next;
      _presetIndex = next.length - 1;
    });
    PenPresetStore.save(next);
  }

  void _deletePreset(int index) {
    if (index < 0 ||
        index >= _presets.length ||
        _presets.length <= PenPresetStore.minCount) {
      return;
    }
    final List<PenPreset> next = List<PenPreset>.of(_presets)..removeAt(index);
    int? sel = _presetIndex;
    if (sel != null) {
      if (sel == index) {
        sel = null;
      } else if (sel > index) {
        sel = sel - 1;
      }
    }
    setState(() {
      _presets = next;
      _presetIndex = sel;
    });
    PenPresetStore.save(next);
  }

  @override
  Widget build(BuildContext context) {
    final bool fs = widget.fullscreen;
    final double radius = fs ? 0 : 20;
    return Material(
      color: Colors.transparent,
      child: Container(
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(radius),
          border: fs ? null : Border.all(color: AppTheme.border),
          boxShadow: fs
              ? const <BoxShadow>[]
              : <BoxShadow>[
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.18),
                    blurRadius: 36,
                    offset: const Offset(0, 12),
                  ),
                ],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(radius),
          child: Stack(
            children: <Widget>[
              Positioned.fill(
                // 全屏时避开状态栏和底部横条；窗口态不需要。
                child: SafeArea(
                  top: fs,
                  bottom: fs,
                  left: fs,
                  right: fs,
                  child: Column(
                    children: <Widget>[
                      _buildHeader(),
                      Expanded(
                        child: Stack(
                          children: <Widget>[
                            Positioned.fill(
                              child: CustomPaint(painter: _RuledPaperPainter()),
                            ),
                            Positioned.fill(
                              child: AnnotationLayer(
                                key: _layerKey,
                                bookId: ScratchPad.padBookId,
                                page: 1,
                                store: widget.store,
                                tool: _tool,
                                color: _color,
                                strokeWidth: _widthValue / 1000,
                                allowFingerDrawing: _allowPointerDrawing,
                                onChanged: () {
                                  if (mounted) {
                                    setState(() {});
                                  }
                                },
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              // 窗口态的四个角：提示可以拖角改大小（手势统一由 AppShell 处理）。
              if (!fs) ...<Widget>[
                const Positioned(
                  left: 5,
                  top: 5,
                  child: _CornerGrip(alignment: Alignment.topLeft),
                ),
                const Positioned(
                  right: 5,
                  top: 5,
                  child: _CornerGrip(alignment: Alignment.topRight),
                ),
                const Positioned(
                  left: 5,
                  bottom: 5,
                  child: _CornerGrip(alignment: Alignment.bottomLeft),
                ),
                const Positioned(
                  right: 5,
                  bottom: 5,
                  child: _CornerGrip(alignment: Alignment.bottomRight),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHeader() {
    final AnnotationLayerState? layer = _layer;
    final bool fs = widget.fullscreen;
    return Container(
      height: 52,
      padding: const EdgeInsets.only(left: 8, right: 4),
      decoration: const BoxDecoration(
        color: Color(0xFFF7F8FA),
        border: Border(bottom: BorderSide(color: AppTheme.border)),
      ),
      child: Row(
        children: <Widget>[
          // 标题区固定在左侧：窗口态下按住这里可以拖动整个草稿窗。
          Padding(
            padding: EdgeInsets.only(left: fs ? 4 : 10, right: 6),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                if (!fs) ...<Widget>[
                  const Tooltip(
                    message: '按住拖动窗口',
                    child: Icon(
                      Icons.drag_indicator,
                      size: 18,
                      color: AppTheme.textSecondary,
                    ),
                  ),
                  const SizedBox(width: 2),
                ],
                const Text(
                  '草稿纸',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: AppTheme.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: <Widget>[
                  for (final ReaderTool tool in <ReaderTool>[
                    ReaderTool.pen,
                    ReaderTool.highlighter,
                    ReaderTool.eraser,
                    ReaderTool.lasso,
                  ])
                    _PadToolButton(
                      tool: tool,
                      selected: _tool == tool,
                      onTap: () => setState(() => _tool = tool),
                    ),
                  const _VDivider(),
                  if (_tool.usesColor) ...<Widget>[
                    // 常驻预设笔：草稿纸这边也能一键换到设定好的颜色 + 粗细。
                    PresetPenBar(
                      presets: _presets,
                      selected: _presetIndex,
                      count: PenPresetStore.limit,
                      onSelect: _applyPreset,
                      onSave: _savePresetHere,
                      onAdd: _addPreset,
                      onDelete: _deletePreset,
                      showWidth: true,
                    ),
                    const _VDivider(),
                    for (final Color c in _palette)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 3),
                        child: _PadTap(
                          onTap: () => setState(() {
                            _color = c;
                            _presetIndex = null;
                          }),
                          width: 24,
                          height: 24,
                          borderRadius: BorderRadius.circular(12),
                          child: Container(
                            width: 22,
                            height: 22,
                            decoration: BoxDecoration(
                              color: c,
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: _color == c
                                    ? AppTheme.accent
                                    : AppTheme.border,
                                width: _color == c ? 3 : 1,
                              ),
                            ),
                          ),
                        ),
                      ),
                    const SizedBox(width: 6),
                    // 三档粗细：比滑块省地方，点一下就换。
                    for (final double w in <double>[2.5, 5.0, 9.0])
                      _PadWidthButton(
                        width: w,
                        selected: (_widthValue - w).abs() < 0.01,
                        onTap: () => setState(() {
                          _widthValue = w;
                          _presetIndex = null;
                        }),
                      ),
                    const _VDivider(),
                  ],
                  if (layer?.hasSelection ?? false) ...<Widget>[
                    _PadIconButton(
                      tooltip: '删除选中',
                      icon: Icons.delete_outline,
                      onTap: () => _layer?.deleteSelected(),
                    ),
                    const _VDivider(),
                  ],
                  _PadIconButton(
                    tooltip: '撤销',
                    icon: Icons.undo,
                    onTap: () => _layer?.undo(),
                  ),
                  _PadIconButton(
                    tooltip: '重做',
                    icon: Icons.redo,
                    onTap: () => _layer?.redo(),
                  ),
                  _PadIconButton(
                    tooltip: '清空草稿',
                    icon: Icons.layers_clear_outlined,
                    onTap: (layer?.isEmpty ?? true)
                        ? null
                        : () => _layer?.clear(),
                  ),
                ],
              ),
            ),
          ),
          const _VDivider(),
          // 全屏 / 还原共用一个图标按钮：窗口态是正方形取景框，全屏态是一道减号。
          _PadIconButton(
            tooltip: fs ? '还原窗口' : '全屏',
            icon: fs ? Icons.remove : Icons.fullscreen,
            onTap: widget.onToggleFullscreen,
          ),
          _PadIconButton(
            tooltip: '收起',
            icon: Icons.close,
            onTap: widget.onClose,
          ),
        ],
      ),
    );
  }
}

/// 窗口角上的小括角：只是提示「这里可以拖着改大小」，不接收事件。
class _CornerGrip extends StatelessWidget {
  const _CornerGrip({required this.alignment});

  final Alignment alignment;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: CustomPaint(
        size: const Size(14, 14),
        painter: _CornerGripPainter(alignment),
      ),
    );
  }
}

class _CornerGripPainter extends CustomPainter {
  const _CornerGripPainter(this.alignment);

  final Alignment alignment;

  @override
  void paint(Canvas canvas, Size size) {
    final Paint paint = Paint()
      ..color = const Color(0x55111827)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    final double x = alignment.x < 0 ? 0 : size.width;
    final double y = alignment.y < 0 ? 0 : size.height;
    final double dx = alignment.x < 0 ? 1 : -1;
    final double dy = alignment.y < 0 ? 1 : -1;
    final Path p = Path()
      ..moveTo(x + dx * size.width, y)
      ..lineTo(x, y)
      ..lineTo(x, y + dy * size.height);
    canvas.drawPath(p, paint);
  }

  @override
  bool shouldRepaint(covariant _CornerGripPainter oldDelegate) =>
      oldDelegate.alignment != alignment;
}

/// 淡横线，像草稿本的纸。
class _RuledPaperPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final Paint paint = Paint()
      ..color = const Color(0xFFE3E8EF)
      ..strokeWidth = 1;
    const double step = 34;
    for (double y = 34; y < size.height; y += step) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), paint);
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// 草稿纸顶栏上所有按钮共用的「点按」外壳。
///
/// 不用 InkWell / GestureDetector：它们靠手势竞技场判定 tap，Apple Pencil
/// （[PointerDeviceKind.stylus]）落笔时经常被判成「未移动的拖拽」而收不到点击。
/// 这里直接旁听原始指针事件：按下记位置，抬起时位移小于 12 逻辑像素、
/// 时长小于 900ms 就算一次点击。笔、手指、鼠标走的是同一条路径。
class _PadTap extends StatefulWidget {
  const _PadTap({
    required this.child,
    this.onTap,
    this.background,
    this.backgroundPressed,
    this.borderRadius,
    this.width,
    this.height,
  });

  final Widget child;
  final VoidCallback? onTap;
  final Color? background;
  final Color? backgroundPressed;
  final BorderRadius? borderRadius;
  final double? width;
  final double? height;

  @override
  State<_PadTap> createState() => _PadTapState();
}

class _PadTapState extends State<_PadTap> {
  static const double _slop = 12;
  static const Duration _maxHold = Duration(milliseconds: 900);

  int? _pointer;
  Offset _downAt = Offset.zero;
  DateTime _downTime = DateTime.fromMillisecondsSinceEpoch(0);
  bool _pressed = false;

  bool get _enabled => widget.onTap != null;

  void _handleDown(PointerDownEvent e) {
    if (!_enabled || _pointer != null) {
      return;
    }
    _pointer = e.pointer;
    _downAt = e.localPosition;
    _downTime = DateTime.now();
    setState(() => _pressed = true);
  }

  void _handleUp(PointerUpEvent e) {
    if (e.pointer != _pointer) {
      return;
    }
    final bool moved = (e.localPosition - _downAt).distance > _slop;
    final bool tooSlow = DateTime.now().difference(_downTime) > _maxHold;
    _reset();
    if (!moved && !tooSlow) {
      widget.onTap?.call();
    }
  }

  void _reset() {
    _pointer = null;
    if (_pressed) {
      setState(() => _pressed = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final Color? base = widget.background;
    final Color? pressed = widget.backgroundPressed;
    final Color? color = _pressed && _enabled
        ? (pressed ?? base?.withValues(alpha: 0.72) ?? const Color(0x14111827))
        : base;
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: _handleDown,
      onPointerUp: _handleUp,
      onPointerCancel: (PointerCancelEvent e) {
        if (e.pointer == _pointer) {
          _reset();
        }
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 90),
        width: widget.width,
        height: widget.height,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: color,
          borderRadius: widget.borderRadius,
        ),
        child: widget.child,
      ),
    );
  }
}

class _PadToolButton extends StatelessWidget {
  const _PadToolButton({
    required this.tool,
    required this.selected,
    required this.onTap,
  });

  final ReaderTool tool;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 1),
      child: _PadTap(
        onTap: onTap,
        width: 36,
        height: 36,
        borderRadius: BorderRadius.circular(10),
        background: selected ? AppTheme.accent : Colors.transparent,
        backgroundPressed: selected
            ? AppTheme.accent.withValues(alpha: 0.78)
            : const Color(0x14111827),
        child: Tooltip(
          message: tool.label,
          child: Icon(
            tool.icon,
            size: 18,
            color: selected ? Colors.white : AppTheme.textPrimary,
          ),
        ),
      ),
    );
  }
}

class _PadWidthButton extends StatelessWidget {
  const _PadWidthButton({
    required this.width,
    required this.selected,
    required this.onTap,
  });

  final double width;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final double dot = 4 + width * 1.5;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 1),
      child: _PadTap(
        onTap: onTap,
        width: 28,
        height: 28,
        borderRadius: BorderRadius.circular(14),
        background: selected
            ? AppTheme.accent.withValues(alpha: 0.12)
            : Colors.transparent,
        backgroundPressed: AppTheme.accent.withValues(alpha: 0.2),
        child: Container(
          width: dot,
          height: dot,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: selected ? AppTheme.accent : AppTheme.textSecondary,
          ),
        ),
      ),
    );
  }
}

class _PadIconButton extends StatelessWidget {
  const _PadIconButton({
    required this.tooltip,
    required this.icon,
    required this.onTap,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final Color iconColor = onTap == null
        ? AppTheme.textSecondary.withValues(alpha: 0.4)
        : AppTheme.textPrimary;
    return Tooltip(
      message: tooltip,
      child: _PadTap(
        onTap: onTap,
        width: 38,
        height: 38,
        borderRadius: BorderRadius.circular(10),
        backgroundPressed: const Color(0x14111827),
        child: Icon(icon, size: 18, color: iconColor),
      ),
    );
  }
}

class _VDivider extends StatelessWidget {
  const _VDivider();

  @override
  Widget build(BuildContext context) => Container(
    width: 1,
    height: 22,
    margin: const EdgeInsets.symmetric(horizontal: 6),
    color: AppTheme.border,
  );
}
