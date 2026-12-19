import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';

import '../../models/book.dart';
import '../../services/annotation_store.dart';
import '../../services/material_library.dart';
import '../../services/pen_presets.dart';
import '../../theme/app_theme.dart';
import '../pad/app_shell.dart';
import 'annotation_layer.dart';
import 'pdf_page_image.dart';
import 'preset_pen_bar.dart';

const List<Color> _palette = <Color>[
  Color(0xFF1B1F24),
  Color(0xFFE5484D),
  Color(0xFF2F6BFF),
  Color(0xFF12A594),
  Color(0xFFF5B301),
  Color(0xFF8E4EC6),
];

/// 阅读器：PDF 渲染 + 手写批注 + 上课模式。
///
/// - 单页 / 双页并排，双页接近 iPad 横屏比例，投屏时几乎铺满画面
/// - 上课模式：隐藏状态栏与工具栏，只留干净页面
class ReaderScreen extends StatefulWidget {
  const ReaderScreen({
    super.key,
    required this.book,
    required this.store,
    this.initialPage = 1,
  });

  final Book book;
  final AnnotationStore store;
  final int initialPage;

  @override
  State<ReaderScreen> createState() => _ReaderScreenState();
}

class _ReaderScreenState extends State<ReaderScreen>
    with TickerProviderStateMixin {
  PdfDocument? _doc;
  String? _error;
  late int _page = widget.initialPage;

  /// 当前视觉缩放倍数（1.0 = 整页贴合）。只用来决定页面渲染清晰度，
  /// 真正的缩放平移交给 InteractiveViewer 的变换矩阵，不再动布局尺寸。
  double _zoom = 1.0;

  /// PDF 页面位图缓存（后台按清晰度重渲染，旧图兜底不闪白）。
  PdfPageImageStore? _pageStore;
  ReaderTool _tool = ReaderTool.pen;
  Color _color = _palette.first;

  /// 照片材料的每页图像与尺寸。
  final Map<int, Uint8List> _imageBytes = <int, Uint8List>{};
  final Map<int, Size> _imageSizes = <int, Size>{};

  final MaterialLibrary _materials = MaterialLibrary();

  /// 双击放大用：记录最近一次布局的视口尺寸与点击位置。
  Size _bodySize = Size.zero;
  Offset _doubleTapAt = Offset.zero;

  /// 整页贴合（1 倍）时一页的逻辑宽度、屏幕像素比：预取邻页位图用。
  double _fitPageWidth = 0;
  double _dpr = 1;
  int _preloadedPage = 0;

  /// 网课默认笔迹加粗：共享屏幕会压实细线，默认值按「看得清」而不是「好看」。
  double _widthValue = 4.5;

  /// 常驻的几支预设笔（颜色 + 粗细），和草稿纸共用同一份存储。
  List<PenPreset> _presets = PenPresetStore.defaults;

  /// 当前用的是第几格预设；手动改颜色或粗细后变回 null。
  int? _presetIndex;

  late final bool _defaultFingerDrawing;
  late bool _allowFingerDrawing;

  /// 课本固定摊开成左右两页，像捧着书讲；照片材料仍然一页一张。
  final bool _spread = true;
  bool _chromeVisible = true;

  /// 底部悬浮细条是否展开成完整工具面板。
  bool _panelOpen = false;

  /// 底部缩略图胶片条（像幻灯片的浏览视图），翻到某页不用一页页点。
  bool _stripOpen = false;
  final ScrollController _stripScroll = ScrollController();

  final Map<int, GlobalKey<AnnotationLayerState>> _layerKeys =
      <int, GlobalKey<AnnotationLayerState>>{};
  final TransformationController _transform = TransformationController();

  /// 横向轻扫累计位移，松手时判断要不要翻页。
  double _swipeDx = 0;

  /// 这轮手势最多同时几根手指，用来区分轻扫和捏合。
  int _pointers = 1;

  /// 当前按在屏幕上的指针（指针 id → 设备类型），用来区分手指和 Apple Pencil。
  final Map<int, PointerDeviceKind> _downKinds = <int, PointerDeviceKind>{};

  /// 这轮手势是否纯手指：笔模式下只有纯手指横滑才算翻页，
  /// Apple Pencil 写字、手掌压屏都不算。
  bool _swipeByFinger = false;

  /// 按在屏幕上的指针是否全是手指（touch），不含触控笔 / 鼠标 / 触控板。
  bool _onlyFingers() =>
      _downKinds.isNotEmpty &&
      _downKinds.values.every(
        (PointerDeviceKind kind) => kind == PointerDeviceKind.touch,
      );

  /// 用于进出阅读器时开关「全局墨迹层」，避免和 PDF 批注层抢笔。
  AppShellController? _shell;
  bool _inkBefore = true;

  GlobalKey<AnnotationLayerState> _keyFor(int page) =>
      _layerKeys.putIfAbsent(page, () => GlobalKey<AnnotationLayerState>());

  /// 双页摊开时最近落笔的是哪一页（撤销 / 重做 / 删除选中优先作用在这一页）。
  int? _activeLayerPage;

  AnnotationLayerState? get _currentLayer => _layerKeys[_page]?.currentState;

  /// 当前屏幕上显示的所有页的批注层（书页双页摊开时是两页）。
  List<AnnotationLayerState> get _visibleLayers {
    final List<AnnotationLayerState> list = <AnnotationLayerState>[];
    final int shown = _shownPages;
    for (int p = _page; p < _page + shown; p++) {
      final AnnotationLayerState? s = _layerKeys[p]?.currentState;
      if (s != null) {
        list.add(s);
      }
    }
    return list;
  }

  /// 优先取最近落笔的那一页；还没落过笔就取当前主页面。
  AnnotationLayerState? get _activeLayer {
    final int? p = _activeLayerPage;
    if (p != null) {
      final AnnotationLayerState? s = _layerKeys[p]?.currentState;
      if (s != null) {
        return s;
      }
    }
    return _currentLayer;
  }

  void _undoVisible() {
    final AnnotationLayerState? a = _activeLayer;
    if (a?.canUndo ?? false) {
      a!.undo();
      return;
    }
    for (final AnnotationLayerState s in _visibleLayers) {
      if (s.canUndo) {
        s.undo();
        return;
      }
    }
  }

  void _redoVisible() {
    final AnnotationLayerState? a = _activeLayer;
    if (a?.canRedo ?? false) {
      a!.redo();
      return;
    }
    for (final AnnotationLayerState s in _visibleLayers) {
      if (s.canRedo) {
        s.redo();
        return;
      }
    }
  }

  void _deleteSelectedVisible() {
    final AnnotationLayerState? a = _activeLayer;
    if (a?.hasSelection ?? false) {
      a!.deleteSelected();
      return;
    }
    for (final AnnotationLayerState s in _visibleLayers) {
      if (s.hasSelection) {
        s.deleteSelected();
        return;
      }
    }
  }

  @override
  void initState() {
    super.initState();
    // 翻页滑动：180ms 太急、300ms 又拖，240ms 接近纸页推过去的手感。
    _flipCtrl =
        AnimationController(
          vsync: this,
          duration: const Duration(milliseconds: 240),
          value: 1,
        )..addStatusListener((AnimationStatus s) {
          if (s == AnimationStatus.completed && mounted) {
            setState(() => _flipFrom = null);
          }
        });
    _zoomCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 220),
    );
    _defaultFingerDrawing =
        kIsWeb ||
        defaultTargetPlatform == TargetPlatform.windows ||
        defaultTargetPlatform == TargetPlatform.macOS ||
        defaultTargetPlatform == TargetPlatform.linux;
    _allowFingerDrawing = _defaultFingerDrawing;
    _open();
    // 预设笔从本地读；读不到就用默认那四支。
    PenPresetStore.load().then((List<PenPreset> list) {
      if (mounted) {
        setState(() => _presets = list);
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      final AppShellController? shell = AppShellScope.maybeOf(context);
      if (shell == null) {
        return;
      }
      _shell = shell;
      _inkBefore = shell.inkEnabled.value;
      // 阅读器里用自己的 PDF 批注层，关掉全局红笔，避免一笔画两份。
      shell.inkEnabled.value = false;
      shell.penToggleVisible.value = false;
      // 书库上画过的红笔也先收起来，别盖在课本上。
      shell.inkVisible.value = false;
    });
  }

  @override
  void dispose() {
    _shell?.inkEnabled.value = _inkBefore;
    // 全局红笔只在阅读器里开，退出时保持关闭。
    _shell?.penToggleVisible.value = false;
    _shell?.inkVisible.value = false;
    _shell = null;
    _transform.dispose();
    _flipCtrl.dispose();
    _zoomCtrl.dispose();
    _stripScroll.dispose();
    _pageStore?.dispose();
    _pageStore = null;
    _doc?.dispose();
    SystemChrome.setEnabledSystemUIMode(
      SystemUiMode.manual,
      overlays: SystemUiOverlay.values,
    );
    super.dispose();
  }

  Future<void> _open() async {
    setState(() {
      _error = null;
      _doc = null;
    });
    if (widget.book.isImage) {
      await _openPhotos();
      return;
    }
    try {
      // 下载到自己教材库里的书读本地文件，随 App 打包的读 assets。
      final String? localPath = widget.book.localPath;
      final PdfDocument doc = (localPath != null && localPath.isNotEmpty)
          ? await PdfDocument.openFile(localPath)
          : await PdfDocument.openAsset(widget.book.file);
      if (!mounted) {
        await doc.dispose();
        return;
      }
      setState(() {
        _doc = doc;
        _pageStore?.dispose();
        _pageStore = PdfPageImageStore(doc);
        _preloadedPage = 0;
        _page = widget.initialPage.clamp(1, doc.pages.length);
      });
    } catch (e) {
      if (mounted) {
        setState(() => _error = '$e');
      }
    }
  }

  /// 照片材料：把每页图片读进内存，顺便取到宽高比用于排版。
  Future<void> _openPhotos() async {
    final int count = widget.book.imagePaths?.length ?? 0;
    final Map<int, Uint8List> bytes = <int, Uint8List>{};
    final Map<int, Size> sizes = <int, Size>{};
    for (var i = 1; i <= count; i++) {
      final Uint8List? data = await _materials.readPage(widget.book, i);
      if (data == null) {
        continue;
      }
      bytes[i] = data;
      sizes[i] = await _decodeSize(data);
    }
    if (!mounted) {
      return;
    }
    setState(() {
      _imageBytes
        ..clear()
        ..addAll(bytes);
      _imageSizes
        ..clear()
        ..addAll(sizes);
      _page = widget.initialPage.clamp(1, count == 0 ? 1 : count);
    });
  }

  static Future<Size> _decodeSize(Uint8List bytes) async {
    try {
      final ui.Codec codec = await ui.instantiateImageCodec(
        bytes,
        targetWidth: 1400,
      );
      final ui.FrameInfo frame = await codec.getNextFrame();
      final Size size = Size(
        frame.image.width.toDouble(),
        frame.image.height.toDouble(),
      );
      frame.image.dispose();
      codec.dispose();
      return size;
    } catch (_) {
      return const Size(3, 4);
    }
  }

  int get _pageCount => widget.book.isImage
      ? (widget.book.imagePaths?.length ?? 0)
      : (_doc?.pages.length ?? 0);

  /// 当前屏幕上显示几页。照片一页一张，不做双页并排。
  int get _shownPages {
    if (!_spread || _pageCount == 0 || widget.book.isImage) {
      return 1;
    }
    return _page + 1 <= _pageCount ? 2 : 1;
  }

  /// 翻页滑动动画：0 → 1 期间旧页向左/右滑出、新页从反方向推入。
  late final AnimationController _flipCtrl;

  /// 双击缩放动画：缩放和平移一起按缓动过去，不要一下子跳。
  late final AnimationController _zoomCtrl;

  /// 翻页时正在滑出的那一页；动画结束后清空。
  int? _flipFrom;

  /// 翻页方向：1 往后翻（内容向左走），-1 往前翻。
  int _flipDir = 1;

  // 双页摊开时两页之间的书缝宽度（布局与跨页连笔换算共用）。
  static const double _pageGap = 14;

  /// 跨页连笔状态：一次拖笔从一页划到另一页时，由阅读器在两层之间接力。
  int? _crossPointer;
  int? _crossSourcePage;
  int? _crossTargetPage;
  int? _crossActivePage;

  void _endCrossActive(int pointer) {
    final int? active = _crossActivePage;
    if (active == null) {
      return;
    }
    _layerKeys[active]?.currentState?.foreignStrokeEnd(pointer);
    _crossActivePage = null;
  }

  void _finishCross(int pointer) {
    if (_crossPointer != pointer) {
      return;
    }
    _endCrossActive(pointer);
    _crossPointer = null;
    _crossSourcePage = null;
    _crossTargetPage = null;
  }

  double _crossPressure(PointerEvent event) =>
      event.kind == PointerDeviceKind.stylus
      ? event.pressure.clamp(0.05, 1.0)
      : 0.7;

  void _driveCross(
    int page,
    double localX,
    double localY,
    double width,
    double height,
    double pressure,
    int pointer,
  ) {
    final AnnotationLayerState? layer = _layerKeys[page]?.currentState;
    if (layer == null) {
      _endCrossActive(pointer);
      return;
    }
    final double nx = (localX / width).clamp(0.0, 1.0);
    final double ny = (localY / height).clamp(0.0, 1.0);
    if (_crossActivePage != page) {
      _endCrossActive(pointer);
      layer.foreignStrokeBegin(pointer, nx, ny, pressure);
      _crossActivePage = page;
      _activeLayerPage = page;
    } else {
      layer.foreignStrokeMove(pointer, nx, ny, pressure);
    }
  }

  void _updateCrossDrag(
    PointerMoveEvent event,
    Size size,
    int srcPage,
    int dstPage,
  ) {
    final double w = size.width;
    final double h = size.height;
    if (w <= 0 || h <= 0) {
      return;
    }
    final Offset local = event.localPosition;
    final bool srcIsLeft = srcPage == _page;
    final double xDst = srcIsLeft
        ? local.dx - (w + _pageGap)
        : local.dx + (w + _pageGap);
    final bool inDst = xDst >= 0 && xDst <= w;
    final bool inSrc = local.dx >= 0 && local.dx <= w;
    final double pressure = _crossPressure(event);
    if (inDst) {
      _driveCross(dstPage, xDst, local.dy, w, h, pressure, event.pointer);
    } else if (inSrc) {
      _driveCross(srcPage, local.dx, local.dy, w, h, pressure, event.pointer);
    } else {
      // 笔尖在书缝里：给上一段收尾，别在页边拖出竖线。
      _endCrossActive(event.pointer);
    }
  }

  /// 返回 true 表示相邻页接住了这一笔；false 则本页照旧按页边裁剪。
  bool _handleCrossMove(int srcPage, PointerMoveEvent event, Size size) {
    if (_shownPages < 2) {
      return false;
    }
    if (_crossPointer == event.pointer &&
        _crossSourcePage != null &&
        _crossTargetPage != null) {
      _updateCrossDrag(event, size, _crossSourcePage!, _crossTargetPage!);
      return true;
    }
    final int left = _page;
    final int right = _page + 1;
    final Offset local = event.localPosition;
    late int src;
    late int dst;
    if (srcPage == left) {
      // 左页只有右侧有相邻页；往左越界不接力。
      if (local.dx <= size.width) {
        return false;
      }
      src = left;
      dst = right;
    } else if (srcPage == right) {
      // 右页只有左侧有相邻页；往右越界不接力。
      if (local.dx >= 0) {
        return false;
      }
      src = right;
      dst = left;
    } else {
      return false;
    }
    _crossPointer = event.pointer;
    _crossSourcePage = src;
    _crossTargetPage = dst;
    _crossActivePage = null;
    _updateCrossDrag(event, size, src, dst);
    return true;
  }

  void _goTo(int page) {
    if (_pageCount == 0) {
      return;
    }
    final int target = page.clamp(1, _pageCount);
    if (target == _page) {
      return;
    }
    final int delta = target - _page;
    // 一次跨很多页（跳页、点缩略图）就不做滑动，避免一长串页面一起飞。
    final bool animate = delta.abs() <= 2;
    _stopZoomAnim();
    _crossPointer = null;
    _crossSourcePage = null;
    _crossTargetPage = null;
    _crossActivePage = null;
    setState(() {
      if (animate) {
        _flipFrom = _page;
        _flipDir = delta > 0 ? 1 : -1;
      } else {
        _flipFrom = null;
      }
      _page = target;
      _activeLayerPage = null;
      _zoom = 1.0;
      _transform.value = Matrix4.identity();
    });
    if (animate) {
      _flipCtrl.forward(from: 0);
    } else {
      _flipCtrl.value = 1;
    }
  }

  void _step(int delta) => _goTo(_page + delta);

  void _setChrome(bool visible) {
    setState(() {
      _chromeVisible = visible;
      _panelOpen = false;
    });
    // 上课模式顺带隐藏状态栏，避免投屏时把电量、时间一起给学生看。
    SystemChrome.setEnabledSystemUIMode(
      SystemUiMode.manual,
      overlays: visible ? SystemUiOverlay.values : <SystemUiOverlay>[],
    );
  }

  /// 点某一格预设：颜色 + 粗细一起换上，并且直接切回笔。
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

  /// 长按某一格：把当前的颜色和粗细盖进这一格，并写回本地。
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

  /// 末尾的「+」：把当前的颜色和粗细存成新的一支。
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

  /// 删掉某一格；至少保留两支。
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

  Future<void> _confirmClear() async {
    // 双页摊开时两页都是当前画面：清屏要两页一起清，
    // 不能只认左页（在右页写字时清屏按钮会像没反应）。
    final List<AnnotationLayerState> targets = _visibleLayers
        .where((AnnotationLayerState s) => !s.isEmpty)
        .toList();
    if (targets.isEmpty) {
      return;
    }
    final bool? ok = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('清空本页批注'),
        content: const Text('本页所有手写内容将被删除，可用「撤销」恢复。'),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('清空'),
          ),
        ],
      ),
    );
    if (ok == true) {
      for (final AnnotationLayerState s in targets) {
        if (s.mounted) {
          s.clear();
        }
      }
    }
  }

  Future<void> _jumpToPage() async {
    final TextEditingController controller = TextEditingController();
    final int? target = await showDialog<int>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('跳转到页'),
        content: TextField(
          controller: controller,
          autofocus: true,
          keyboardType: TextInputType.number,
          decoration: InputDecoration(hintText: '1 - $_pageCount'),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.of(context).pop(int.tryParse(controller.text)),
            child: const Text('跳转'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (target != null) {
      _goTo(target);
    }
  }

  @override
  Widget build(BuildContext context) {
    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
            _step(_spread ? 2 : 1),
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
            _step(_spread ? -2 : -1),
        const SingleActivator(LogicalKeyboardKey.keyZ, control: true): () =>
            _currentLayer?.undo(),
        const SingleActivator(
          LogicalKeyboardKey.keyZ,
          control: true,
          shift: true,
        ): () =>
            _currentLayer?.redo(),
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          // 全屏时用纸白当底色，书页和背景连成一片，看着就是满屏。
          backgroundColor: _chromeVisible
              ? const Color(0xFFE7EAEF)
              : Colors.white,
          body: Stack(
            children: <Widget>[
              // 书页铺满整个画面，其他东西全部浮在上面。
              Positioned.fill(
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: Listener(
                        behavior: HitTestBehavior.translucent,
                        // 记下按在屏幕上的指针类型，用来区分手指翻页和笔书写。
                        onPointerDown: (PointerDownEvent e) {
                          _downKinds[e.pointer] = e.kind;
                          // 一落笔就把展开的面板/顶栏收回去，只留课本。
                          _closePopovers();
                        },
                        onPointerUp: (PointerUpEvent e) =>
                            _downKinds.remove(e.pointer),
                        onPointerCancel: (PointerCancelEvent e) =>
                            _downKinds.remove(e.pointer),
                        child: _buildBody(),
                      ),
                    ),
                    if (_chromeVisible && _stripOpen) _buildSideStrip(),
                  ],
                ),
              ),
              // 左上角「返回 + 全屏/退出全屏」：两种状态下位置一样，进全屏不用去找别处。
              Positioned(
                left: 12,
                top: 8,
                child: SafeArea(bottom: false, child: _buildNavPill()),
              ),
              if (_chromeVisible) ..._buildOverlays(),
              // 全屏时侧栏浮在页面右边，不压缩书页大小。
              if (!_chromeVisible && _stripOpen)
                Positioned(
                  top: 0,
                  right: 0,
                  bottom: 0,
                  child: _buildSideStrip(floating: true),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBody() {
    if (_error != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const Icon(Icons.error_outline, size: 44, color: Colors.redAccent),
            const SizedBox(height: 10),
            Text('打开失败：$_error'),
            const SizedBox(height: 12),
            FilledButton(onPressed: _open, child: const Text('重试')),
          ],
        ),
      );
    }
    if (widget.book.isImage) {
      if (_imageBytes.isEmpty) {
        return const Center(child: CircularProgressIndicator());
      }
    } else if (_doc == null) {
      return const Center(child: CircularProgressIndicator());
    }

    // 工具栏已经挪到上面去了，页面只需要一点呼吸边距。
    final EdgeInsets pagePadding = _chromeVisible
        ? const EdgeInsets.fromLTRB(10, 8, 10, 14)
        : EdgeInsets.zero;

    return Padding(
      padding: pagePadding,
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          final double ratio = _ratioOf(_page);
          final int shown = _shownPages;
          final double gap = shown > 1 ? _pageGap : 0;

          double height = constraints.maxHeight;
          double width = height * ratio;
          double total = width * shown + gap * (shown - 1);
          if (total > constraints.maxWidth) {
            width = (constraints.maxWidth - gap * (shown - 1)) / shown;
            height = width / ratio;
            total = width * shown + gap * (shown - 1);
          }

          // 布局尺寸永远是「整页贴合」的大小，缩放交给 InteractiveViewer 的
          // 视觉变换矩阵：捏合时直接跟手变换，不用重排、不会闪白。
          _bodySize = Size(constraints.maxWidth, constraints.maxHeight);
          _fitPageWidth = width;
          _dpr = MediaQuery.devicePixelRatioOf(context);
          // 提前把前后一屏的位图渲染好，翻页时不用等。
          if (_preloadedPage != _page) {
            _preloadedPage = _page;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) {
                _preloadAround(_page);
              }
            });
          }

          return GestureDetector(
            onDoubleTapDown: (TapDownDetails d) =>
                _doubleTapAt = d.localPosition,
            onDoubleTap: _handleDoubleTap,
            child: InteractiveViewer(
              transformationController: _transform,
              // 只有「手」工具、或者放大之后，手指拖动才是平移画面。
              panEnabled: _tool == ReaderTool.hand || _zoom > 1.01,
              // 双指捏合随时可用，纯视觉缩放跟手，松手后后台补清晰图。
              scaleEnabled: true,
              minScale: 1.0,
              maxScale: 4.0,
              constrained: false,
              // 变换锚点放左上角，双击定位的坐标计算才对得上。
              alignment: Alignment.topLeft,
              onInteractionStart: (ScaleStartDetails d) {
                _stopZoomAnim();
                _swipeDx = 0;
                _pointers = 1;
                _swipeByFinger = _onlyFingers();
              },
              onInteractionUpdate: (ScaleUpdateDetails d) {
                // 取整轮手势里最多的指头数，捏合后抬起一根也不会被当成单指轻扫。
                _pointers = math.max(_pointers, d.pointerCount);
                _swipeByFinger = _onlyFingers();
                // 手模式照旧；笔模式只累计纯手指的横向位移，笔尖划过去不算。
                if (_tool == ReaderTool.hand || _swipeByFinger) {
                  _swipeDx += d.focalPointDelta.dx;
                }
              },
              onInteractionEnd: _handleInteractionEnd,
              child: SizedBox(
                width: math.max(total, constraints.maxWidth),
                height: math.max(height, constraints.maxHeight),
                child: _buildFlipStack(constraints),
              ),
            ),
          );
        },
      ),
    );
  }

  /// 一「屏」页面：按 [firstPage] 的比例算好尺寸，单页或双页并排都走这里。
  Widget _buildPagesLayer(int firstPage, BoxConstraints constraints) {
    final double ratio = _ratioOf(firstPage);
    int shown = _shownPages;
    if (firstPage + shown - 1 > _pageCount) {
      shown = math.max(1, _pageCount - firstPage + 1);
    }
    final double gap = shown > 1 ? _pageGap : 0;

    double height = constraints.maxHeight;
    double width = height * ratio;
    double total = width * shown + gap * (shown - 1);
    if (total > constraints.maxWidth) {
      width = (constraints.maxWidth - gap * (shown - 1)) / shown;
      height = width / ratio;
      total = width * shown + gap * (shown - 1);
    }

    return Center(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          for (var i = 0; i < shown; i++)
            Padding(
              padding: EdgeInsets.only(right: i == 0 ? gap : 0),
              child: _buildPage(firstPage + i, width, height),
            ),
        ],
      ),
    );
  }

  /// 翻页滑动：旧页顺着手势方向滑出去，新页从另一边推上来。
  Widget _buildFlipStack(BoxConstraints constraints) {
    return AnimatedBuilder(
      animation: _flipCtrl,
      builder: (BuildContext context, Widget? _) {
        final int? from = _flipFrom;
        final double raw = _flipCtrl.value.clamp(0.0, 1.0);
        if (from == null || raw >= 1.0) {
          return _buildPagesLayer(_page, constraints);
        }
        final double t = Curves.easeOutCubic.transform(raw);
        return Stack(
          children: <Widget>[
            // 旧页：沿手势方向滑出（往后翻是往左走）。
            Positioned.fill(
              child: FractionalTranslation(
                translation: Offset(-_flipDir * t, 0),
                child: IgnorePointer(
                  child: _buildPagesLayer(from, constraints),
                ),
              ),
            ),
            // 新页：从反方向推入，滑到位才结束。
            Positioned.fill(
              child: FractionalTranslation(
                translation: Offset(_flipDir * (1 - t), 0),
                child: _buildPagesLayer(_page, constraints),
              ),
            ),
          ],
        );
      },
    );
  }

  /// 页面宽高比：PDF 取页面尺寸，照片取图片尺寸。
  double _ratioOf(int page) {
    if (widget.book.isImage) {
      final Size? s = _imageSizes[page];
      if (s == null || s.height == 0) {
        return 3 / 4;
      }
      return s.width / s.height;
    }
    final PdfDocument? doc = _doc;
    if (doc == null || page < 1 || page > doc.pages.length) {
      return 3 / 4;
    }
    final PdfPage p = doc.pages[page - 1];
    return p.width / p.height;
  }

  /// 双击：放大到点击处并居中；再双击还原。
  ///
  /// 只改变换矩阵（带缓动），布局尺寸不动；放大后由页面位图在后台补一张
  /// 对应分辨率的清晰图原地换上，所以放大过程不抖也不糊。
  void _handleDoubleTap() {
    final double cur = _transform.value.getMaxScaleOnAxis();
    if (cur > 1.05) {
      _animateTransformTo(1.0, Offset.zero);
      return;
    }
    final Size vp = _bodySize;
    if (vp.isEmpty) {
      return;
    }
    const double target = 2.4;
    // 内容在 1 倍时正好铺满视口（page→s*page+t），让点中的位置落到屏幕中间。
    double tx = vp.width / 2 - _doubleTapAt.dx * target;
    double ty = vp.height / 2 - _doubleTapAt.dy * target;
    tx = tx.clamp(vp.width * (1 - target), 0.0);
    ty = ty.clamp(vp.height * (1 - target), 0.0);
    _animateTransformTo(target, Offset(tx, ty));
  }

  static Matrix4 _zoomMatrix(double s, Offset t) => Matrix4.identity()
    ..translateByDouble(t.dx, t.dy, 0, 1)
    ..multiply(Matrix4.diagonal3Values(s, s, 1));

  VoidCallback? _zoomTick;
  void Function(AnimationStatus)? _zoomStatus;

  /// 停掉正在跑的缩放动画（新双击 / 手势接管时调用），并清掉旧监听。
  void _stopZoomAnim() {
    _zoomCtrl.stop();
    final VoidCallback? t = _zoomTick;
    if (t != null) {
      _zoomCtrl.removeListener(t);
    }
    final void Function(AnimationStatus)? s = _zoomStatus;
    if (s != null) {
      _zoomCtrl.removeStatusListener(s);
    }
    _zoomTick = null;
    _zoomStatus = null;
  }

  /// 平滑地把画面从当前变换过渡到 [targetScale] + [targetT]，结束后按新倍数补图。
  void _animateTransformTo(double targetScale, Offset targetT) {
    final Matrix4 m0 = _transform.value;
    final double s0 = m0.getMaxScaleOnAxis();
    final t3 = m0.getTranslation();
    final Offset t0 = Offset(t3.x, t3.y);
    _stopZoomAnim();
    void tick() {
      final double k = Curves.easeOutCubic.transform(_zoomCtrl.value);
      final double s = s0 + (targetScale - s0) * k;
      final Offset t = Offset.lerp(t0, targetT, k) ?? targetT;
      _transform.value = _zoomMatrix(s, t);
    }

    void onStatus(AnimationStatus st) {
      if (st == AnimationStatus.completed) {
        _stopZoomAnim();
        if (mounted && (_zoom - targetScale).abs() > 0.01) {
          setState(() => _zoom = targetScale);
        }
      }
    }

    _zoomTick = tick;
    _zoomStatus = onStatus;
    _zoomCtrl
      ..value = 0
      ..addListener(tick)
      ..addStatusListener(onStatus)
      ..forward();
  }

  /// 把前后一屏的页面位图提前渲染好（1 倍清晰度），翻页时直接有图。
  void _preloadAround(int page) {
    final PdfPageImageStore? store = _pageStore;
    if (store == null || widget.book.isImage) {
      return;
    }
    if (_fitPageWidth <= 0) {
      return;
    }
    final double px = _fitPageWidth * _dpr;
    final int step = _spread ? 2 : 1;
    final int next = page + step;
    final int prev = page - step;
    if (next <= _pageCount) {
      store.ensure(next, px);
    }
    if (prev >= 1) {
      store.ensure(prev, px);
    }
  }

  /// 手势收尾：判断是回到整页翻页，还是放大后停在当前倍数。
  void _handleInteractionEnd(ScaleEndDetails d) {
    final double s = _transform.value.getMaxScaleOnAxis();
    final double dx = _swipeDx;
    final int pointers = _pointers;
    final bool byFinger = _swipeByFinger;
    _swipeDx = 0;
    _pointers = 1;
    _swipeByFinger = false;

    if (s < 1.03) {
      // 回到 1 倍：清掉手势残留的平移，再判断是不是单指横滑翻页。
      if (s != 1.0) {
        _transform.value = Matrix4.identity();
      }
      if (_zoom != 1.0) {
        setState(() => _zoom = 1.0);
      }
      // 单指横滑超过宽度 12% 就翻页：手模式照旧；笔模式下只认纯手指，
      // Apple Pencil 写字、手掌压屏不会误翻。
      final double w = _bodySize.width;
      if (pointers <= 1 &&
          (_tool == ReaderTool.hand || byFinger) &&
          w > 0 &&
          dx.abs() > w * 0.12) {
        if (dx < 0) {
          _step(_spread ? 2 : 1);
        } else {
          _step(_spread ? -2 : -1);
        }
      }
      return;
    }
    // 放大状态：变换矩阵原样保留（捏合结果 / 平移位置都不跳），
    // 只记下倍数让页面在后台补清晰图。
    if ((s - _zoom).abs() > 0.01) {
      setState(() => _zoom = s);
    }
  }

  Widget _buildPage(int pageNumber, double width, double height) {
    final int page = pageNumber;
    return SizedBox(
      width: width,
      height: height,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: Colors.white,
          boxShadow: <BoxShadow>[
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.10),
              blurRadius: 16,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            // 书页单独一层，写字刷新笔迹时不牵动 PDF / 照片重画。
            RepaintBoundary(
              child: widget.book.isImage
                  ? _buildPhoto(page)
                  : PdfPageImage(
                      key: ValueKey<int>(page),
                      store: _pageStore!,
                      page: page,
                      zoom: _zoom,
                    ),
            ),
            RepaintBoundary(
              child: AnnotationLayer(
                key: _keyFor(page),
                bookId: widget.book.id,
                page: page,
                store: widget.store,
                tool: _tool,
                color: _color,
                strokeWidth: _widthValue / 1000,
                // 放大之后手指专职拖动画面，笔照样能写。
                allowFingerDrawing: _allowFingerDrawing && _zoom <= 1.01,
                onChanged: () {
                  if (mounted) {
                    setState(() {});
                  }
                },
                onActivated: () {
                  _activeLayerPage = page;
                },
                onCrossMove: (PointerMoveEvent e, Size s) =>
                    _handleCrossMove(page, e, s),
                onCrossEnd: (PointerEvent e, Size s) => _finishCross(e.pointer),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPhoto(int page) {
    final Uint8List? bytes = _imageBytes[page];
    if (bytes == null) {
      return const Center(
        child: Text('这张照片读不出来', style: TextStyle(color: Colors.black45)),
      );
    }
    // 页面框已按图片比例排好，这里填满即可，笔迹坐标才不会偏。
    return Image.memory(
      bytes,
      fit: BoxFit.fill,
      filterQuality: FilterQuality.high,
      gaplessPlayback: true,
    );
  }

  /// 细条 / 面板 / 顶栏的展示顺序：常用工具排前面，常用的一眼能点到。
  static const List<ReaderTool> _toolOrder = <ReaderTool>[
    ReaderTool.hand,
    ReaderTool.pen,
    ReaderTool.eraser,
    ReaderTool.highlighter,
    ReaderTool.lasso,
    ReaderTool.line,
    ReaderTool.arrow,
    ReaderTool.rect,
    ReaderTool.circle,
  ];

  /// 一落笔就把展开的面板、顶栏收回去。
  void _closePopovers() {
    if (!_panelOpen) {
      return;
    }
    setState(() {
      _panelOpen = false;
    });
  }

  /// 悬浮胶囊的统一材质：半透明白 + 轻微磨砂 + 一圈很淡的描边和投影。
  Widget _glass({required Widget child, double radius = 24}) {
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.16),
            blurRadius: 26,
            offset: const Offset(0, 8),
          ),
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.05),
            blurRadius: 2,
            offset: const Offset(0, 1),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: BackdropFilter(
          filter: ui.ImageFilter.blur(sigmaX: 18, sigmaY: 18),
          child: Container(
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.88),
              borderRadius: BorderRadius.circular(radius),
              border: Border.all(color: Colors.black.withValues(alpha: 0.06)),
            ),
            child: child,
          ),
        ),
      ),
    );
  }

  /// 浮在书页上的两处东西：左上角「⋯」小按钮（点开一排功能键）和顶部正中的工具条。
  List<Widget> _buildOverlays() {
    return <Widget>[
      // 右上角快捷钮：点一下弹出右侧整本缩略图（胶卷条）。展开时侧栏自己带「收起」，这里就不重复显示。
      if (!_stripOpen)
        Positioned(
          right: 12,
          top: 8,
          child: SafeArea(bottom: false, child: _buildStripButton()),
        ),
      // 工具条放在顶部正中间，原来显示页码的位置。
      Positioned(
        left: 0,
        right: 0,
        top: 8,
        child: SafeArea(
          bottom: false,
          child: Center(
            child: _panelOpen ? _buildToolPanel() : _buildToolPill(),
          ),
        ),
      ),
    ];
  }

  /// 左上角常驻的「返回 + 全屏/退出全屏」。
  ///
  /// 尺寸和右边那颗「目录」对齐：同样是 36 高、18 圆角、同在 top:8，
  /// 左右两头看起来是一条线上的。
  Widget _buildNavPill() {
    final bool fs = !_chromeVisible;
    return _glass(
      radius: 18,
      child: SizedBox(
        height: 36,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const SizedBox(width: 1),
            _IconAction(
              tooltip: '返回书库',
              icon: Icons.arrow_back,
              compact: true,
              onTap: () => Navigator.of(context).pop(),
            ),
            _IconAction(
              tooltip: fs ? '退出全屏（恢复工具栏）' : '全屏（工具栏收起来，投屏时用）',
              icon: fs ? Icons.fullscreen_exit : Icons.fullscreen,
              compact: true,
              active: fs,
              // fs=true 表示正在全屏，点一下要退出（chrome=true）；
              // fs=false 表示工具栏还在，点一下进全屏（chrome=false）。
              onTap: () => _setChrome(fs),
            ),
            const SizedBox(width: 1),
          ],
        ),
      ),
    );
  }

  /// 右上角很淡的缩略图钮：不打开面板，一点就直接弹出右侧每页胶卷条。
  Widget _buildStripButton() {
    return _glass(
      radius: 18,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap: () {
            setState(() {
              _panelOpen = false;
            });
            _toggleStrip();
          },
          child: const SizedBox(
            height: 36,
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: 12),
              child: Center(
                widthFactor: 1,
                child: Text(
                  '目录',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: AppTheme.textSecondary,
                    height: 1.1,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 平时写字时唯一的常驻条：手、笔、橡皮、荧光笔 + 当前颜色 + 撤销 + 展开。
  Widget _buildToolPill() {
    final List<AnnotationLayerState> layers = _visibleLayers;
    final bool canUndo = layers.any((AnnotationLayerState s) => s.canUndo);
    final bool hasInk = layers.any((AnnotationLayerState s) => !s.isEmpty);
    return _glass(
      radius: 19,
      child: SizedBox(
        height: 38,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              for (final ReaderTool tool in _toolOrder.take(4))
                _ToolButton(
                  tool: tool,
                  selected: _tool == tool,
                  compact: true,
                  onTap: () => setState(() => _tool = tool),
                ),
              const _VDivider(compact: true),
              // 常驻三支预设笔：点一下颜色+粗细一起换，省得每次重调。
              PresetPenBar(
                presets: _presets,
                selected: _presetIndex,
                count: 3,
                onSelect: _applyPreset,
                onSave: _savePresetHere,
                onAdd: _addPreset,
                onDelete: _deletePreset,
              ),
              const _VDivider(compact: true),
              _IconAction(
                tooltip: '撤销',
                icon: Icons.undo,
                compact: true,
                onTap: canUndo ? _undoVisible : null,
              ),
              // 一键清屏：双页摊开时两页一起清，清之前会弹一次确认。
              _IconAction(
                tooltip: '清空本屏批注',
                icon: Icons.layers_clear_outlined,
                compact: true,
                onTap: hasInk ? _confirmClear : null,
              ),
              _IconAction(
                tooltip: '展开全部工具',
                icon: Icons.keyboard_arrow_down,
                compact: true,
                onTap: () => setState(() {
                  _panelOpen = true;
                }),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 展开后的完整面板：9 种工具、预设笔、6 色、笔宽、撤销/重做/清空、防误触、收起。
  Widget _buildToolPanel() {
    final List<AnnotationLayerState> layers = _visibleLayers;
    final bool canUndo = layers.any((AnnotationLayerState s) => s.canUndo);
    final bool canRedo = layers.any((AnnotationLayerState s) => s.canRedo);
    final bool hasSelection = layers.any(
      (AnnotationLayerState s) => s.hasSelection,
    );
    final bool hasInk = layers.any((AnnotationLayerState s) => !s.isEmpty);
    return _glass(
      radius: 28,
      child: SizedBox(
        height: 56,
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              for (final ReaderTool tool in _toolOrder)
                _ToolButton(
                  tool: tool,
                  selected: _tool == tool,
                  onTap: () => setState(() => _tool = tool),
                ),
              const _VDivider(),
              // 四支预设笔：长按任意一格就能把当前颜色 + 粗细存进去。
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
                  padding: const EdgeInsets.symmetric(horizontal: 2),
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    onTap: () => setState(() {
                      _color = c;
                      // 手动挑了颜色就不再算「用着某一格预设」。
                      _presetIndex = null;
                    }),
                    child: Container(
                      width: 24,
                      height: 24,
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
              SizedBox(
                width: 104,
                child: SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    trackHeight: 3,
                    thumbShape: const RoundSliderThumbShape(
                      enabledThumbRadius: 7,
                    ),
                    overlayShape: const RoundSliderOverlayShape(
                      overlayRadius: 12,
                    ),
                  ),
                  child: Slider(
                    value: _widthValue,
                    min: 1.5,
                    max: 14,
                    divisions: 25,
                    onChanged: (double v) => setState(() {
                      _widthValue = v;
                      _presetIndex = null;
                    }),
                  ),
                ),
              ),
              const _VDivider(),
              if (hasSelection) ...<Widget>[
                _IconAction(
                  tooltip: '删除选中',
                  icon: Icons.delete_outline,
                  onTap: _deleteSelectedVisible,
                ),
                const _VDivider(),
              ],
              _IconAction(
                tooltip: '撤销',
                icon: Icons.undo,
                onTap: canUndo ? _undoVisible : null,
              ),
              _IconAction(
                tooltip: '重做',
                icon: Icons.redo,
                onTap: canRedo ? _redoVisible : null,
              ),
              _IconAction(
                tooltip: '清空本屏批注',
                icon: Icons.layers_clear_outlined,
                onTap: hasInk ? _confirmClear : null,
              ),
              _IconAction(
                tooltip: _allowFingerDrawing ? '已允许手指/鼠标书写' : '仅触控笔书写',
                icon: _allowFingerDrawing
                    ? Icons.touch_app
                    : Icons.do_not_touch_outlined,
                onTap: () =>
                    setState(() => _allowFingerDrawing = !_allowFingerDrawing),
              ),
              const _VDivider(),
              _IconAction(
                tooltip: '收起面板',
                icon: Icons.keyboard_arrow_up,
                onTap: () => setState(() => _panelOpen = false),
              ),
              const _VDivider(),
              _IconAction(
                tooltip: _stripOpen ? '收起页面缩略图' : '页面缩略图（右侧胶卷条）',
                icon: Icons.view_sidebar_outlined,
                active: _stripOpen,
                onTap: _toggleStrip,
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ---------------- 右侧竖排缩略图：像幻灯片浏览那样一眼选页 ----------------

  // 竖排页面缩略图：宽度固定，缩略图 4:3 竖版比例。
  static const double _sideStripW = 152;
  static const double _sideThumbW = 116;
  static const double _sideThumbH = 155;
  static const double _sideItemH = 190;

  void _toggleStrip() {
    if (_stripOpen) {
      setState(() => _stripOpen = false);
    } else {
      _openStrip();
    }
  }

  void _openStrip() {
    if (_pageCount == 0) {
      return;
    }
    setState(() => _stripOpen = true);
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrollStripTo(_page));
  }

  /// 把缩略图列表滚到某页附近，上下都留空，方便接着翻。
  void _scrollStripTo(int page) {
    if (!_stripScroll.hasClients) {
      return;
    }
    final double vp = _stripScroll.position.viewportDimension;
    final double target = (page - 1) * _sideItemH - vp / 2 + _sideItemH / 2;
    _stripScroll.jumpTo(
      target.clamp(0.0, _stripScroll.position.maxScrollExtent),
    );
  }

  /// 当前页落在第几个单元里（在第一个单元封面之前返回 -1）。
  int get _unitIndex {
    final List<BookUnit> us = widget.book.units;
    int idx = -1;
    for (int i = 0; i < us.length; i++) {
      if (_page >= us[i].page) {
        idx = i;
      } else {
        break;
      }
    }
    return idx;
  }

  Widget _buildUnitRow() {
    final int cur = _unitIndex;
    final int? wordsPage = widget.book.wordsPage;
    final bool hasWords =
        wordsPage != null && wordsPage >= 1 && wordsPage <= _pageCount;
    // 翻到书末单词表那一截时，单元胶囊都不点亮，改亮「单词表」。
    final bool inWords = hasWords && _page >= wordsPage;
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 2, 8, 2),
      // 不横向滚动：放不下就自动折行，单元和单词表一眼全能看到。
      child: Wrap(
        spacing: 4,
        runSpacing: 4,
        children: <Widget>[
          for (int i = 0; i < widget.book.units.length; i++)
            _buildUnitPill(widget.book.units[i], i == cur && !inWords),
          if (hasWords) _buildWordsPill(wordsPage),
        ],
      ),
    );
  }

  Widget _buildUnitPill(BookUnit u, bool active) {
    return Tooltip(
      message: '${u.label}  ${u.title}（第 ${u.page} 页）',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          _goTo(u.page);
          _scrollStripTo(u.page);
        },
        child: Container(
          height: 26,
          padding: const EdgeInsets.symmetric(horizontal: 7),
          decoration: BoxDecoration(
            color: active ? AppTheme.accent : AppTheme.surface,
            borderRadius: BorderRadius.circular(13),
            border: Border.all(
              color: active ? AppTheme.accent : AppTheme.border,
            ),
          ),
          child: Center(
            widthFactor: 1,
            child: Text(
              u.shortLabel,
              style: TextStyle(
                fontSize: 11,
                fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                color: active ? Colors.white : AppTheme.textSecondary,
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 接在单元胶囊后面的「单词表」：一下跳到书末的单元词汇表。
  Widget _buildWordsPill(int page) {
    final bool active = _page >= page;
    final Color fg = active ? Colors.white : AppTheme.accent;
    return Tooltip(
      message: '单词表（第 $page 页）',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          _goTo(page);
          _scrollStripTo(page);
        },
        child: Container(
          height: 26,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          decoration: BoxDecoration(
            color: active
                ? AppTheme.accent
                : AppTheme.accent.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(13),
            border: Border.all(
              color: active
                  ? AppTheme.accent
                  : AppTheme.accent.withValues(alpha: 0.30),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(Icons.menu_book_outlined, size: 13, color: fg),
              const SizedBox(width: 3),
              Text(
                '单词表',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: fg,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 侧栏常驻时不关，全屏浮着的时候点完自动收，免得挡住书页。
  void _pickPage(int page) {
    _goTo(page);
    if (!_chromeVisible) {
      setState(() => _stripOpen = false);
    }
  }

  Widget _buildSideStrip({bool floating = false}) {
    return Container(
      width: _sideStripW,
      decoration: BoxDecoration(
        color: AppTheme.surface.withValues(alpha: floating ? 0.95 : 1.0),
        border: const Border(left: BorderSide(color: AppTheme.border)),
        boxShadow: floating
            ? <BoxShadow>[
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.14),
                  blurRadius: 22,
                  offset: const Offset(-6, 0),
                ),
              ]
            : null,
      ),
      child: SafeArea(
        top: !floating,
        bottom: !floating,
        child: Column(
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 4, 0),
              child: Row(
                children: <Widget>[
                  const Text(
                    '页面',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: AppTheme.textPrimary,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    '$_pageCount 页',
                    style: const TextStyle(
                      fontSize: 11,
                      color: AppTheme.textSecondary,
                    ),
                  ),
                  const Spacer(),
                  IconButton(
                    tooltip: '输入页码',
                    visualDensity: VisualDensity.compact,
                    onPressed: _jumpToPage,
                    icon: const Icon(Icons.keyboard_outlined, size: 16),
                  ),
                  IconButton(
                    tooltip: '收起',
                    visualDensity: VisualDensity.compact,
                    onPressed: () => setState(() => _stripOpen = false),
                    icon: const Icon(Icons.chevron_right, size: 18),
                  ),
                ],
              ),
            ),
            // 人教版新版教材带单元目录，一行胶囊直接跳到某个 Unit。
            if (widget.book.units.isNotEmpty) _buildUnitRow(),
            Expanded(
              child: ScrollConfiguration(
                // 手指、鼠标、Apple Pencil 都能拖着滑，不用只认手指。
                behavior: const _DragScrollBehavior(),
                child: ListView.builder(
                  controller: _stripScroll,
                  padding: const EdgeInsets.fromLTRB(8, 6, 8, 12),
                  itemExtent: _sideItemH,
                  itemCount: _pageCount,
                  itemBuilder: (BuildContext context, int index) =>
                      _buildStripItem(index + 1),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildStripItem(int page) {
    final bool active = page >= _page && page < _page + _shownPages;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _pickPage(page),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Container(
            width: _sideThumbW,
            height: _sideThumbH,
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(
                color: active ? AppTheme.accent : AppTheme.border,
                width: active ? 2 : 1,
              ),
              boxShadow: <BoxShadow>[
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.07),
                  blurRadius: 6,
                  offset: const Offset(0, 2),
                ),
              ],
            ),
            child: _buildThumb(page),
          ),
          const SizedBox(height: 4),
          Text(
            '$page',
            style: TextStyle(
              fontSize: 11,
              color: active ? AppTheme.accent : AppTheme.textSecondary,
              fontWeight: active ? FontWeight.w600 : FontWeight.w400,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildThumb(int page) {
    if (widget.book.isImage) {
      final Uint8List? bytes = _imageBytes[page];
      if (bytes == null) {
        return const SizedBox.shrink();
      }
      return Image.memory(
        bytes,
        fit: BoxFit.cover,
        cacheWidth: 220,
        gaplessPlayback: true,
      );
    }
    final PdfDocument? doc = _doc;
    if (doc == null) {
      return const SizedBox.shrink();
    }
    // 只渲染拇指大小，100 页也不会把内存顶满。
    return PdfPageView(
      document: doc,
      pageNumber: page,
      maximumDpi: 110,
      backgroundColor: Colors.white,
    );
  }
}

class _ToolButton extends StatelessWidget {
  const _ToolButton({
    required this.tool,
    required this.selected,
    required this.onTap,
    this.compact = false,
  });

  final ReaderTool tool;
  final bool selected;
  final VoidCallback onTap;

  /// 细条上用的小号按钮（32×32），展开面板里仍是 40×40。
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final double side = compact ? 32 : 40;
    final double radius = compact ? 9 : 11;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: compact ? 0.5 : 1),
      child: Tooltip(
        message: tool.label,
        child: Material(
          color: selected ? AppTheme.accent : Colors.transparent,
          borderRadius: BorderRadius.circular(radius),
          child: InkWell(
            borderRadius: BorderRadius.circular(radius),
            onTap: onTap,
            child: SizedBox(
              width: side,
              height: side,
              child: tool == ReaderTool.eraser
                  ? Center(
                      child: EraserIcon(
                        size: compact ? 19 : 21,
                        color: selected ? Colors.white : AppTheme.textPrimary,
                      ),
                    )
                  : Icon(
                      tool.icon,
                      size: compact ? 18 : 20,
                      color: selected ? Colors.white : AppTheme.textPrimary,
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

class _IconAction extends StatelessWidget {
  const _IconAction({
    required this.tooltip,
    required this.icon,
    required this.onTap,
    this.active = false,
    this.compact = false,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback? onTap;

  /// 打开状态高亮（比如右侧胶卷条正展开时）。
  final bool active;

  /// 细条上的小号按钮（30×30）。
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: tooltip,
      visualDensity: VisualDensity.compact,
      padding: compact ? EdgeInsets.zero : null,
      constraints: compact
          ? const BoxConstraints.tightFor(width: 30, height: 30)
          : null,
      onPressed: onTap,
      icon: Icon(
        icon,
        size: compact ? 18 : 20,
        color: active
            ? AppTheme.accent
            : (onTap == null
                  ? AppTheme.textSecondary.withValues(alpha: 0.4)
                  : null),
      ),
    );
  }
}

class _VDivider extends StatelessWidget {
  const _VDivider({this.compact = false});

  final bool compact;

  @override
  Widget build(BuildContext context) => Container(
    width: 1,
    height: compact ? 16 : 24,
    margin: EdgeInsets.symmetric(horizontal: compact ? 5 : 8),
    color: AppTheme.border,
  );
}

/// 缩略图条专用：手指、鼠标、笔尖都能拖动滚动。
class _DragScrollBehavior extends MaterialScrollBehavior {
  const _DragScrollBehavior();

  @override
  Set<PointerDeviceKind> get dragDevices => <PointerDeviceKind>{
    PointerDeviceKind.touch,
    PointerDeviceKind.mouse,
    PointerDeviceKind.trackpad,
    PointerDeviceKind.stylus,
    PointerDeviceKind.invertedStylus,
  };
}
