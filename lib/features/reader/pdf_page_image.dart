import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';

/// 一块页面位图：渲染好的图片 + 它的像素宽度（用来判断够不够清晰）。
class _PageBitmap {
  _PageBitmap(this.image) : pixelWidth = image.width;

  final ui.Image image;
  final int pixelWidth;
}

/// 页面位图缓存：按页存放、后台重渲染、到点换图。
///
/// 为什么不直接用 pdfrx 的 `PdfPageView`：换页 / 缩放时它会把旧图清掉从头渲染，
/// 渲染完之前就是一张白纸；而且它跟着布局尺寸走，捏合松手重排一次就抖一下。
/// 这里改成：旧图一直留着兜底，新图渲染好了再原地换上去，布局不动、不闪白。
class PdfPageImageStore extends ChangeNotifier {
  PdfPageImageStore(this.document);

  final PdfDocument document;

  /// 以插入顺序当 LRU：最近看过的排最后。
  final Map<int, _PageBitmap> _images = <int, _PageBitmap>{};

  /// 每页的渲染代号：新请求会让旧请求作废。
  final Map<int, int> _gen = <int, int>{};

  /// 正在渲染中的取消令牌：被更清晰的请求顶掉时直接取消旧渲染。
  final Map<int, PdfPageRenderCancellationToken> _tokens =
      <int, PdfPageRenderCancellationToken>{};

  /// 正在渲染中的目标像素宽。
  final Map<int, double> _pending = <int, double>{};

  /// 上次渲染失败的目标像素宽，避免同一个尺寸反复重试死循环。
  final Map<int, double> _failed = <int, double>{};

  bool _disposed = false;

  /// 清晰度上限：和之前 PdfPageView 的 maximumDpi 一致。
  static const double _maxDpi = 400;

  /// 最多留几页的位图（当前两页 + 前后各一屏预渲染 + 余量）。
  static const int _keepCount = 6;

  /// 取某页当前可用的位图（顺便刷新 LRU 顺序）。
  _PageBitmap? _imageOf(int page) {
    final _PageBitmap? b = _images[page];
    if (b != null) {
      _images.remove(page);
      _images[page] = b;
    }
    return b;
  }

  /// 确保 [page] 有一张至少 [wantPx] 像素宽的图；不够就在后台重渲染。
  ///
  /// 已有图比目标小也先继续显示，新图好了再换，所以永远不会出现白页。
  void ensure(int page, double wantPx) {
    if (_disposed) return;
    if (page < 1 || page > document.pages.length) return;
    if (wantPx <= 0 || !wantPx.isFinite) return;

    final PdfPage p = document.pages[page - 1];
    final double maxPx = p.width / 72.0 * _maxDpi;
    double target = math.min(wantPx, maxPx);
    if (target < 64) target = 64;

    final _PageBitmap? cur = _images[page];
    // 已经够清晰（差 8% 以内就当够）。
    if (cur != null && cur.pixelWidth >= target * 0.92) return;
    // 比需要的还清晰很多（比如放大后退回 1 倍），没必要重渲染一张小的。
    if (cur != null && cur.pixelWidth > target * 1.6) return;

    final double? pending = _pending[page];
    if (pending != null && pending >= target * 0.92) return;

    final double? failed = _failed[page];
    if (failed != null && failed >= target * 0.92) return;

    _pending[page] = target;
    _tokens.remove(page)?.cancel();
    final int gen = (_gen[page] ?? 0) + 1;
    _gen[page] = gen;
    final PdfPageRenderCancellationToken token = p.createCancellationToken();
    _tokens[page] = token;
    unawaited(_render(page, target, gen, token));
  }

  Future<void> _render(
    int page,
    double target,
    int gen,
    PdfPageRenderCancellationToken token,
  ) async {
    ui.Image? img;
    try {
      final PdfPage p = document.pages[page - 1];
      final double scale = target / p.width;
      img = await p.renderForDisplay(
        fullWidth: (p.width * scale).roundToDouble(),
        fullHeight: (p.height * scale).roundToDouble(),
        cancellationToken: token,
      );
    } catch (_) {
      img = null;
    }
    if (_disposed || _gen[page] != gen) {
      img?.dispose();
      return;
    }
    if (identical(_tokens[page], token)) {
      _tokens.remove(page);
    }
    _pending.remove(page);
    if (img == null) {
      _failed[page] = target;
      return;
    }
    _failed.remove(page);
    final _PageBitmap? old = _images.remove(page);
    _images[page] = _PageBitmap(img);
    _evict();
    notifyListeners();
    if (old != null) {
      // 等这一帧用新图画完，再释放旧图。
      SchedulerBinding.instance.addPostFrameCallback((_) {
        old.image.dispose();
      });
    }
  }

  void _evict() {
    while (_images.length > _keepCount) {
      final int oldest = _images.keys.first;
      final _PageBitmap b = _images.remove(oldest)!;
      SchedulerBinding.instance.addPostFrameCallback((_) {
        b.image.dispose();
      });
    }
  }

  @override
  void dispose() {
    _disposed = true;
    for (final PdfPageRenderCancellationToken t in _tokens.values) {
      t.cancel();
    }
    _tokens.clear();
    _pending.clear();
    _gen.clear();
    for (final _PageBitmap b in _images.values) {
      b.image.dispose();
    }
    _images.clear();
    super.dispose();
  }
}

/// 一页 PDF 的显示层。
///
/// 布局尺寸永远跟着页面框走（不随缩放变化），缩放交给外面的 InteractiveViewer
/// 做视觉变换；这里只负责按 [zoom] 去后台要一张足够清晰的图，好了原地换上去。
/// 换页 / 放大时旧图一直显示着，不会白屏，也不会因为重排抖一下。
class PdfPageImage extends StatefulWidget {
  const PdfPageImage({
    super.key,
    required this.store,
    required this.page,
    required this.zoom,
  });

  final PdfPageImageStore store;
  final int page;

  /// 当前视觉缩放倍数：1.0 就是整页贴合时的清晰度。
  final double zoom;

  @override
  State<PdfPageImage> createState() => _PdfPageImageState();
}

class _PdfPageImageState extends State<PdfPageImage> {
  double _wantPx = 0;

  @override
  void initState() {
    super.initState();
    widget.store.addListener(_onStore);
  }

  @override
  void didUpdateWidget(covariant PdfPageImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.store != widget.store) {
      oldWidget.store.removeListener(_onStore);
      widget.store.addListener(_onStore);
    }
    if (oldWidget.page != widget.page) {
      // 换了页：重新按当前尺寸提需求。
      _wantPx = 0;
    }
  }

  @override
  void dispose() {
    widget.store.removeListener(_onStore);
    super.dispose();
  }

  void _onStore() {
    if (mounted) {
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final double dpr = MediaQuery.devicePixelRatioOf(context);
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double logicalW =
            constraints.maxWidth.isFinite ? constraints.maxWidth : 0;
        final double want = logicalW * dpr * widget.zoom;
        if (want > 0 && (want - _wantPx).abs() > 8) {
          _wantPx = want;
          // 构建里不直接动状态：排到这一帧结束后去启动后台渲染。
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) {
              widget.store.ensure(widget.page, want);
            }
          });
        }
        final _PageBitmap? bmp = widget.store._imageOf(widget.page);
        if (bmp == null) {
          return const SizedBox.expand();
        }
        return RawImage(
          image: bmp.image,
          fit: BoxFit.fill,
          filterQuality: FilterQuality.medium,
        );
      },
    );
  }
}