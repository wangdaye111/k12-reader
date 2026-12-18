import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../services/annotation_store.dart';
import '../../theme/app_theme.dart';
import '../reader/annotation_layer.dart';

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

  /// iPad 上默认只认 Apple Pencil；桌面临时预览时允许鼠标/手指。
  late final bool _allowPointerDrawing =
      kIsWeb ||
      defaultTargetPlatform == TargetPlatform.windows ||
      defaultTargetPlatform == TargetPlatform.macOS ||
      defaultTargetPlatform == TargetPlatform.linux;

  AnnotationLayerState? get _layer => _layerKey.currentState;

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
                    for (final Color c in _palette)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 3),
                        child: InkWell(
                          customBorder: const CircleBorder(),
                          onTap: () => setState(() => _color = c),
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
                        onTap: () => setState(() => _widthValue = w),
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
      child: Tooltip(
        message: tool.label,
        child: Material(
          color: selected ? AppTheme.accent : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: onTap,
            child: SizedBox(
              width: 36,
              height: 36,
              child: Icon(
                tool.icon,
                size: 18,
                color: selected ? Colors.white : AppTheme.textPrimary,
              ),
            ),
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
    return InkWell(
      customBorder: const CircleBorder(),
      onTap: onTap,
      child: Container(
        width: 28,
        height: 28,
        margin: const EdgeInsets.symmetric(horizontal: 1),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: selected ? AppTheme.accent.withValues(alpha: 0.12) : null,
        ),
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
    return IconButton(
      tooltip: tooltip,
      visualDensity: VisualDensity.compact,
      onPressed: onTap,
      icon: Icon(
        icon,
        size: 18,
        color: onTap == null
            ? AppTheme.textSecondary.withValues(alpha: 0.4)
            : AppTheme.textPrimary,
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
