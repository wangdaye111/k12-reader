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
class ScratchPad extends StatefulWidget {
  const ScratchPad({super.key, required this.store, required this.onClose});

  static const String padBookId = 'scratchpad';

  final AnnotationStore store;

  /// 收起草稿纸。
  final VoidCallback onClose;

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
    return Material(
      color: Colors.transparent,
      child: Container(
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: AppTheme.border),
          boxShadow: <BoxShadow>[
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.18),
              blurRadius: 36,
              offset: const Offset(0, 12),
            ),
          ],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(20),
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
    );
  }

  Widget _buildHeader() {
    final AnnotationLayerState? layer = _layer;
    return Container(
      height: 52,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: const BoxDecoration(
        color: Color(0xFFF7F8FA),
        border: Border(bottom: BorderSide(color: AppTheme.border)),
      ),
      child: Row(
        children: <Widget>[
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: <Widget>[
                  const Padding(
                    padding: EdgeInsets.only(left: 4, right: 8),
                    child: Text(
                      '草稿纸',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: AppTheme.textSecondary,
                      ),
                    ),
                  ),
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
