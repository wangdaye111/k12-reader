import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import 'doc_quad_finder.dart';

/// 把随手拍的试卷照片处理成「扫描件」：
/// 找纸张四角 → 透视拉正 → 去阴影 → 二值化成黑白。
///
/// 全程本地计算，不联网。任何一步判断不可靠（比如照片里找不到纸）
/// 就返回 null，调用方退回原图，绝不把内容弄丢。
class ScanEnhancer {
  const ScanEnhancer._();

  /// 输出长边上限。再大对投屏没意义，只会更慢。
  static const int _outLongSide = 2000;

  /// 找纸张轮廓时用的长边上限（越小越快，560 足够认出一张纸）。
  static const int _detectLongSide = 560;

  /// 最近一次处理的诊断信息（导入失败时给用户一句人话提示用）。
  static String lastNote = '';

  /// 处理一张图，成功返回黑白 PNG 字节，失败返回 null。
  ///
  /// [manualQuad]：相机页里手动拖过的四角（8 个数：x0,y0,...,x3,y3，归一化），
  /// [frameAspect]：取景框宽高比；两者都有且与照片比例一致时优先按它裁切。
  /// [visionQuad]：iOS Vision 在成片原图上检测的四角（已是成片归一化坐标）。
  static Uint8List? run(
    Uint8List source, {
    List<double>? manualQuad,
    double? frameAspect,
    List<double>? visionQuad,
  }) {
    lastNote = '';
    try {
      return _process(source, manualQuad, frameAspect, visionQuad);
    } catch (e) {
      lastNote = 'exception: $e';
      return null;
    }
  }

  /// 彩色超清模式：透视拉正 + 去阴影提白 + 轻微锐化，保留原色，返回 JPEG。
  static Uint8List? runColor(
    Uint8List source, {
    List<double>? manualQuad,
    double? frameAspect,
    List<double>? visionQuad,
  }) {
    lastNote = '';
    try {
      return _processColor(source, manualQuad, frameAspect, visionQuad);
    } catch (e) {
      lastNote = 'exception: $e';
      return null;
    }
  }

  /// 解码并把照片自带的 EXIF 旋转摆正，再统一缩到工作尺寸。
  static img.Image? _decodeUpright(Uint8List source, int longSide) {
    final img.Image? raw = img.decodeImage(source);
    if (raw == null) {
      return null;
    }
    final img.Image decoded = img.bakeOrientation(raw);
    final int maxSide = math.max(decoded.width, decoded.height);
    if (maxSide <= longSide) {
      return decoded;
    }
    final double s = longSide / maxSide;
    return img.copyResize(
      decoded,
      width: math.max(1, (decoded.width * s).round()),
      height: math.max(1, (decoded.height * s).round()),
      interpolation: img.Interpolation.average,
    );
  }

  static Uint8List? _process(
    Uint8List source,
    List<double>? manualQuad,
    double? frameAspect,
    List<double>? visionQuad,
  ) {
    final img.Image? base = _decodeUpright(source, _outLongSide);
    if (base == null) {
      return null;
    }

    final int w = base.width;
    final int h = base.height;
    final Uint8List rgb = base.getBytes(order: img.ChannelOrder.rgb);
    final Uint8List gray = _grayOf(rgb, w, h);

    // ---- 1. 找纸张四角 ----
    final _Quad? quad =
        _resolveQuad(gray, w, h, manualQuad, frameAspect, visionQuad);

    // ---- 2. 透视拉正 ----
    late int dw;
    late int dh;
    Uint8List warped;
    if (quad == null) {
      dw = w;
      dh = h;
      warped = gray;
    } else {
      dw = quad.outWidth.clamp(64, _outLongSide * 2);
      dh = quad.outHeight.clamp(64, _outLongSide * 2);
      warped = _warpPerspective(gray, w, h, quad, dw, dh);
      // 纸边往往带一条桌面或阴影，往里收一点更干净
      final (Uint8List cropped, int cw, int ch) = _cropInset(warped, dw, dh);
      warped = cropped;
      dw = cw;
      dh = ch;
    }

    // ---- 3. 去阴影 ----
    final Uint8List flat = _removeShadow(warped, dw, dh);

    // ---- 4. 二值化 ----
    final Uint8List bw = _binarize(flat, dw, dh);

    // ---- 5. 清掉孤立的黑点 ----
    final Uint8List clean = _dropSpecks(bw, dw, dh);

    // ---- 6. 编码 ----
    final Uint8List rgbOut = Uint8List(dw * dh * 3);
    for (int i = 0; i < dw * dh; i++) {
      final int v = clean[i];
      final int o = i * 3;
      rgbOut[o] = v;
      rgbOut[o + 1] = v;
      rgbOut[o + 2] = v;
    }
    final img.Image out = img.Image.fromBytes(
      width: dw,
      height: dh,
      bytes: rgbOut.buffer,
      numChannels: 3,
      order: img.ChannelOrder.rgb,
    );
    return Uint8List.fromList(img.encodePng(out, level: 6));
  }

  static Uint8List? _processColor(
    Uint8List source,
    List<double>? manualQuad,
    double? frameAspect,
    List<double>? visionQuad,
  ) {
    final img.Image? base = _decodeUpright(source, _outLongSide);
    if (base == null) {
      return null;
    }
    final int w = base.width;
    final int h = base.height;
    final Uint8List rgb = base.getBytes(order: img.ChannelOrder.rgb);
    final Uint8List gray = _grayOf(rgb, w, h);
    final _Quad? quad =
        _resolveQuad(gray, w, h, manualQuad, frameAspect, visionQuad);

    late int dw;
    late int dh;
    Uint8List warped;
    if (quad == null) {
      dw = w;
      dh = h;
      warped = rgb;
    } else {
      dw = quad.outWidth.clamp(64, _outLongSide * 2);
      dh = quad.outHeight.clamp(64, _outLongSide * 2);
      warped = _warpPerspectiveRgb(rgb, w, h, quad, dw, dh);
      final (Uint8List cropped, int cw, int ch) = _cropInsetRgb(warped, dw, dh);
      warped = cropped;
      dw = cw;
      dh = ch;
    }

    final Uint8List flat = _flattenColor(warped, dw, dh);
    _sharpenColor(flat, dw, dh);
    final img.Image out = img.Image.fromBytes(
      width: dw,
      height: dh,
      bytes: flat.buffer,
      numChannels: 3,
      order: img.ChannelOrder.rgb,
    );
    return Uint8List.fromList(img.encodeJpg(out, quality: 90));
  }

  // ---------------------------------------------------------------------------
  // 基础工具
  // ---------------------------------------------------------------------------

  static Uint8List _grayOf(Uint8List rgb, int w, int h) {
    final Uint8List g = Uint8List(w * h);
    for (int i = 0; i < w * h; i++) {
      final int o = i * 3;
      // 亮度权重（整数近似）
      g[i] = ((rgb[o] * 77 + rgb[o + 1] * 151 + rgb[o + 2] * 28) >> 8)
          .clamp(0, 255);
    }
    return g;
  }

  
  // ---------------------------------------------------------------------------
  // 纸张轮廓
  // ---------------------------------------------------------------------------

  static _Quad? _resolveQuad(
    Uint8List gray,
    int w,
    int h,
    List<double>? manualQuad,
    double? frameAspect,
    List<double>? visionQuad,
  ) {
    final _Quad? manual =
        _quadFromManual(manualQuad, frameAspect, w, h);
    if (manual != null) {
      lastNote = 'quad-manual';
      return manual;
    }
    final _Quad? vision = _quadFromNormalized(visionQuad, w, h);
    if (vision != null) {
      lastNote = 'quad-vision';
      return vision;
    }
    return _findPaperQuad(gray, w, h);
  }

  /// 用户在相机取景页手动拖过的四角：照片比例和取景框一致时直接采用。
  static _Quad? _quadFromManual(
    List<double>? norm,
    double? frameAspect,
    int w,
    int h,
  ) {
    if (norm == null ||
        norm.length != 8 ||
        frameAspect == null ||
        frameAspect <= 0) {
      return null;
    }
    final double imgAspect = w / h;
    if ((imgAspect / frameAspect - 1).abs() > 0.04) {
      return null;
    }
    return _quadFromNormalized(norm, w, h);
  }

  /// 归一化四角（8 个数，TL→TR→BR→BL）换算到当前工作图并校验几何合法性。
  static _Quad? _quadFromNormalized(List<double>? norm, int w, int h) {
    if (norm == null || norm.length != 8) {
      return null;
    }
    final List<_Pt> pts = <_Pt>[
      for (int i = 0; i < 4; i++)
        _Pt(
          norm[i * 2].clamp(0.0, 1.0) * (w - 1),
          norm[i * 2 + 1].clamp(0.0, 1.0) * (h - 1),
        ),
    ];
    final double area = _polyArea(pts);
    if (area < w * h * 0.05 || area > w * h * 0.97) {
      return null;
    }
    if (!_isConvex(pts)) {
      return null;
    }
    final double topLen = _dist(pts[0], pts[1]);
    final double bottomLen = _dist(pts[3], pts[2]);
    final double leftLen = _dist(pts[0], pts[3]);
    final double rightLen = _dist(pts[1], pts[2]);
    final double minSide = math.min(w, h) * 0.15;
    if (topLen < minSide ||
        bottomLen < minSide ||
        leftLen < minSide ||
        rightLen < minSide) {
      return null;
    }
    final double ow = math.max(topLen, bottomLen);
    final double oh = math.max(leftLen, rightLen);
    return _Quad(
      pts,
      ow.round().clamp(64, _outLongSide * 2),
      oh.round().clamp(64, _outLongSide * 2),
    );
  }

  static _Quad? _findPaperQuad(Uint8List gray, int w, int h) {
    if (w < 40 || h < 40) {
      lastNote = 'too-small';
      return null;
    }
    // 缩小到检测分辨率
    final double s = _detectLongSide / math.max(w, h);
    final int sw = math.max(32, (w * (s < 1 ? s : 1)).round());
    final int sh = math.max(32, (h * (s < 1 ? s : 1)).round());
    final Uint8List small = _resampleGray(gray, w, h, sw, sh);

    final DocQuad? found = DocQuadFinder.find(small, sw, sh);
    if (found == null) {
      lastNote = 'quad-not-found';
      return null;
    }
    if (found.fullFrame) {
      lastNote = 'full-frame';
      return null;
    }
    final List<_Pt> pts = <_Pt>[
      for (final DocPoint p in found.points)
        _Pt(p.x * (w - 1), p.y * (h - 1)),
    ];
    // 四个点必须围成一块像样的四边形
    final double area = _polyArea(pts);
    if (area < w * h * 0.12) {
      lastNote = 'paper-too-small';
      return null;
    }
    if (!_isConvex(pts)) {
      lastNote = 'not-convex';
      return null;
    }
    final double topLen = _dist(pts[0], pts[1]);
    final double bottomLen = _dist(pts[3], pts[2]);
    final double leftLen = _dist(pts[0], pts[3]);
    final double rightLen = _dist(pts[1], pts[2]);
    final double minSide = math.min(w, h) * 0.25;
    if (topLen < minSide ||
        bottomLen < minSide ||
        leftLen < minSide ||
        rightLen < minSide) {
      lastNote = 'side-short ${topLen.round()}/${bottomLen.round()}/${leftLen.round()}/${rightLen.round()} < ${minSide.round()}';
      return null;
    }
    if (area > w * h * 0.97) {
      lastNote = 'quad-nearly-full';
      return null;
    }
    lastNote = 'quad-ok';
    final double ow = math.max(topLen, bottomLen);
    final double oh = math.max(leftLen, rightLen);
    return _Quad(pts, ow.round(), oh.round());
  }

  static Uint8List _resampleGray(Uint8List src, int w, int h, int dw, int dh) {
    final img.Image tmp = img.Image.fromBytes(
      width: w,
      height: h,
      bytes: Uint8List.fromList(_expandTo3(src, w * h)).buffer,
      numChannels: 3,
      order: img.ChannelOrder.rgb,
    );
    final img.Image rs = img.copyResize(
      tmp,
      width: dw,
      height: dh,
      interpolation: img.Interpolation.average,
    );
    return _grayOf(rs.getBytes(order: img.ChannelOrder.rgb), dw, dh);
  }

  static Uint8List _expandTo3(Uint8List g, int n) {
    final Uint8List rgb = Uint8List(n * 3);
    for (int i = 0; i < n; i++) {
      final int v = g[i];
      rgb[i * 3] = v;
      rgb[i * 3 + 1] = v;
      rgb[i * 3 + 2] = v;
    }
    return rgb;
  }

  static double _polyArea(List<_Pt> p) {
    double s = 0;
    for (int i = 0; i < p.length; i++) {
      final _Pt a = p[i];
      final _Pt b = p[(i + 1) % p.length];
      s += a.x * b.y - b.x * a.y;
    }
    return s.abs() / 2;
  }

  static bool _isConvex(List<_Pt> p) {
    int sign = 0;
    for (int i = 0; i < p.length; i++) {
      final _Pt a = p[i];
      final _Pt b = p[(i + 1) % p.length];
      final _Pt c = p[(i + 2) % p.length];
      final double cr = (b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x);
      if (cr.abs() < 1e-6) {
        continue;
      }
      final int s = cr > 0 ? 1 : -1;
      if (sign == 0) {
        sign = s;
      } else if (s != sign) {
        return false;
      }
    }
    return true;
  }

  static double _dist(_Pt a, _Pt b) {
    final double dx = a.x - b.x;
    final double dy = a.y - b.y;
    return math.sqrt(dx * dx + dy * dy);
  }

  // ---------------------------------------------------------------------------
  // 透视变换
  // ---------------------------------------------------------------------------

  /// 把 [quad] 圈出来的区域拉正到 dw×dh。
  static Uint8List _warpPerspective(
    Uint8List gray,
    int w,
    int h,
    _Quad quad,
    int dw,
    int dh,
  ) {
    // 求 dst → src 的映射（反向采样，不出空洞）
    final List<double> srcXY = <double>[];
    for (final _Pt p in quad.points) {
      srcXY
        ..add(p.x)
        ..add(p.y);
    }
    final List<double> dstXY = <double>[
      0, 0,
      (dw - 1).toDouble(), 0,
      (dw - 1).toDouble(), (dh - 1).toDouble(),
      0, (dh - 1).toDouble(),
    ];
    final List<double>? hm = _homography(dstXY, srcXY);
    final Uint8List out = Uint8List(dw * dh);
    if (hm == null) {
      for (int i = 0; i < dw * dh && i < gray.length; i++) {
        out[i] = gray[i];
      }
      return out;
    }
    final double h11 = hm[0], h12 = hm[1], h13 = hm[2];
    final double h21 = hm[3], h22 = hm[4], h23 = hm[5];
    final double h31 = hm[6], h32 = hm[7];

    for (int y = 0; y < dh; y++) {
      final double yy = y.toDouble();
      for (int x = 0; x < dw; x++) {
        final double xx = x.toDouble();
        final double den = h31 * xx + h32 * yy + 1.0;
        if (den.abs() < 1e-9) {
          continue;
        }
        final double sx = (h11 * xx + h12 * yy + h13) / den;
        final double sy = (h21 * xx + h22 * yy + h23) / den;
        out[y * dw + x] = _bilinear(gray, w, h, sx, sy);
      }
    }
    return out;
  }

  static int _bilinear(Uint8List g, int w, int h, double x, double y) {
    if (x < 0 || y < 0 || x > w - 1 || y > h - 1) {
      return 255;
    }
    final int x0 = x.floor();
    final int y0 = y.floor();
    final int x1 = math.min(x0 + 1, w - 1);
    final int y1 = math.min(y0 + 1, h - 1);
    final double fx = x - x0;
    final double fy = y - y0;
    final double v00 = g[y0 * w + x0].toDouble();
    final double v10 = g[y0 * w + x1].toDouble();
    final double v01 = g[y1 * w + x0].toDouble();
    final double v11 = g[y1 * w + x1].toDouble();
    final double top = v00 + (v10 - v00) * fx;
    final double bot = v01 + (v11 - v01) * fx;
    return (top + (bot - top) * fy).round().clamp(0, 255);
  }

  /// 解 8 元一次方程组，返回 [h11,h12,h13,h21,h22,h23,h31,h32]。
  static List<double>? _homography(List<double> src, List<double> dst) {
    final List<List<double>> a = List<List<double>>.generate(
      8,
      (int i) => List<double>.filled(9, 0),
    );
    for (int i = 0; i < 4; i++) {
      final double x = src[i * 2];
      final double y = src[i * 2 + 1];
      final double u = dst[i * 2];
      final double v = dst[i * 2 + 1];
      a[i * 2]
        ..[0] = x
        ..[1] = y
        ..[2] = 1
        ..[6] = -x * u
        ..[7] = -y * u
        ..[8] = u;
      a[i * 2 + 1]
        ..[3] = x
        ..[4] = y
        ..[5] = 1
        ..[6] = -x * v
        ..[7] = -y * v
        ..[8] = v;
    }
    for (int col = 0; col < 8; col++) {
      int pivot = col;
      for (int r = col + 1; r < 8; r++) {
        if (a[r][col].abs() > a[pivot][col].abs()) {
          pivot = r;
        }
      }
      if (a[pivot][col].abs() < 1e-12) {
        return null;
      }
      if (pivot != col) {
        final List<double> tmp = a[pivot];
        a[pivot] = a[col];
        a[col] = tmp;
      }
      final double pv = a[col][col];
      for (int c = col; c < 9; c++) {
        a[col][c] /= pv;
      }
      for (int r = 0; r < 8; r++) {
        if (r == col) {
          continue;
        }
        final double f = a[r][col];
        if (f == 0) {
          continue;
        }
        for (int c = col; c < 9; c++) {
          a[r][c] -= f * a[col][c];
        }
      }
    }
    return <double>[
      for (int i = 0; i < 8; i++) a[i][8],
    ];
  }

  // ---------------------------------------------------------------------------
  // 去阴影 + 二值化
  // ---------------------------------------------------------------------------

  /// 用大窗口局部均值当「背景」，原图除以背景，光照就平了。
  static Uint8List _removeShadow(Uint8List g, int w, int h) {
    final int win = _oddOf(math.max(21, (math.min(w, h) / 8).round()));
    final Float64List integral = _integral(g, w, h);
    final Uint8List out = Uint8List(w * h);
    final int r = win ~/ 2;
    for (int y = 0; y < h; y++) {
      final int y0 = math.max(0, y - r);
      final int y1 = math.min(h - 1, y + r);
      for (int x = 0; x < w; x++) {
        final int x0 = math.max(0, x - r);
        final int x1 = math.min(w - 1, x + r);
        final double mean = _windowMean(integral, w, x0, y0, x1, y1);
        final double v = g[y * w + x].toDouble();
        final double nv = (v / math.max(mean, 8.0)) * 236.0;
        out[y * w + x] = nv.round().clamp(0, 255);
      }
    }
    return out;
  }

  /// 局部自适应阈值二值化：阈值 = 局部均值 - C。
  /// 文档类图片这样最稳，细笔画不会被吃掉。
  static Uint8List _binarize(Uint8List g, int w, int h) {
    final int win = _oddOf(math.max(15, (math.min(w, h) / 38).round()));
    final Float64List i1 = _integral(g, w, h);
    final Uint8List out = Uint8List(w * h);
    final int r = win ~/ 2;
    for (int y = 0; y < h; y++) {
      final int y0 = math.max(0, y - r);
      final int y1 = math.min(h - 1, y + r);
      for (int x = 0; x < w; x++) {
        final int x0 = math.max(0, x - r);
        final int x1 = math.min(w - 1, x + r);
        final double m = _windowMean(i1, w, x0, y0, x1, y1);
        final double t = m - 10.0;
        out[y * w + x] = g[y * w + x] > t ? 255 : 0;
      }
    }
    return out;
  }

  /// 彩色版透视变换（三个通道一起拉正）。
  static Uint8List _warpPerspectiveRgb(
    Uint8List rgb,
    int w,
    int h,
    _Quad quad,
    int dw,
    int dh,
  ) {
    final List<double> srcXY = <double>[];
    for (final _Pt p in quad.points) {
      srcXY
        ..add(p.x)
        ..add(p.y);
    }
    final List<double> dstXY = <double>[
      0, 0,
      (dw - 1).toDouble(), 0,
      (dw - 1).toDouble(), (dh - 1).toDouble(),
      0, (dh - 1).toDouble(),
    ];
    final List<double>? hm = _homography(dstXY, srcXY);
    final Uint8List out = Uint8List(dw * dh * 3);
    if (hm == null) {
      for (int i = 0; i < dw * dh * 3 && i < rgb.length; i++) {
        out[i] = rgb[i];
      }
      return out;
    }
    final double h11 = hm[0], h12 = hm[1], h13 = hm[2];
    final double h21 = hm[3], h22 = hm[4], h23 = hm[5];
    final double h31 = hm[6], h32 = hm[7];
    for (int y = 0; y < dh; y++) {
      final double yy = y.toDouble();
      for (int x = 0; x < dw; x++) {
        final double xx = x.toDouble();
        final double den = h31 * xx + h32 * yy + 1.0;
        if (den.abs() < 1e-9) {
          continue;
        }
        final double sx = (h11 * xx + h12 * yy + h13) / den;
        final double sy = (h21 * xx + h22 * yy + h23) / den;
        final int o = (y * dw + x) * 3;
        for (int c = 0; c < 3; c++) {
          out[o + c] = _bilinearChannel(rgb, w, h, sx, sy, c);
        }
      }
    }
    return out;
  }

  static int _bilinearChannel(
    Uint8List rgb,
    int w,
    int h,
    double x,
    double y,
    int c,
  ) {
    if (x < 0 || y < 0 || x > w - 1 || y > h - 1) {
      return 255;
    }
    final int x0 = x.floor();
    final int y0 = y.floor();
    final int x1 = math.min(x0 + 1, w - 1);
    final int y1 = math.min(y0 + 1, h - 1);
    final double fx = x - x0;
    final double fy = y - y0;
    final double v00 = rgb[(y0 * w + x0) * 3 + c].toDouble();
    final double v10 = rgb[(y0 * w + x1) * 3 + c].toDouble();
    final double v01 = rgb[(y1 * w + x0) * 3 + c].toDouble();
    final double v11 = rgb[(y1 * w + x1) * 3 + c].toDouble();
    final double top = v00 + (v10 - v00) * fx;
    final double bot = v01 + (v11 - v01) * fx;
    return (top + (bot - top) * fy).round().clamp(0, 255);
  }

  static (Uint8List, int, int) _cropInsetRgb(Uint8List rgb, int w, int h) {
    final int ix = math.max(2, (w * 0.013).round());
    final int iy = math.max(2, (h * 0.013).round());
    final int nw = w - ix * 2;
    final int nh = h - iy * 2;
    if (nw < 32 || nh < 32) {
      return (rgb, w, h);
    }
    final Uint8List out = Uint8List(nw * nh * 3);
    for (int y = 0; y < nh; y++) {
      final int src = ((y + iy) * w + ix) * 3;
      out.setRange(y * nw * 3, (y + 1) * nw * 3, rgb, src);
    }
    return (out, nw, nh);
  }

  /// 分通道用大窗口局部均值当背景，把光照拉平、纸面提白，同时保留文字原色。
  static Uint8List _flattenColor(Uint8List rgb, int w, int h) {
    final Uint8List out = Uint8List.fromList(rgb);
    final int win = _oddOf(math.max(21, (math.min(w, h) / 8).round()));
    final int r = win ~/ 2;
    final Float64List integral = Float64List((w + 1) * (h + 1));
    final Uint8List ch = Uint8List(w * h);
    for (int c = 0; c < 3; c++) {
      for (int i = 0; i < w * h; i++) {
        ch[i] = rgb[i * 3 + c];
      }
      _buildIntegral(ch, w, h, integral);
      for (int y = 0; y < h; y++) {
        final int y0 = math.max(0, y - r);
        final int y1 = math.min(h - 1, y + r);
        for (int x = 0; x < w; x++) {
          final int x0 = math.max(0, x - r);
          final int x1 = math.min(w - 1, x + r);
          final double m = _windowMean(integral, w, x0, y0, x1, y1);
          final int o = (y * w + x) * 3 + c;
          final double nv = rgb[o] * 238.0 / math.max(m, 12.0);
          out[o] = nv.round().clamp(0, 255);
        }
      }
    }
    return out;
  }

  /// 用 3x3 亮度均值做一点锐化，字边缘更清楚，也不容易出白边。
  static void _sharpenColor(Uint8List rgb, int w, int h) {
    final Uint8List lum = Uint8List(w * h);
    for (int i = 0; i < w * h; i++) {
      final int o = i * 3;
      lum[i] = ((rgb[o] * 77 + rgb[o + 1] * 151 + rgb[o + 2] * 28) >> 8)
          .clamp(0, 255);
    }
    final Float64List integral = Float64List((w + 1) * (h + 1));
    _buildIntegral(lum, w, h, integral);
    for (int y = 0; y < h; y++) {
      final int y0 = math.max(0, y - 1);
      final int y1 = math.min(h - 1, y + 1);
      for (int x = 0; x < w; x++) {
        final int x0 = math.max(0, x - 1);
        final int x1 = math.min(w - 1, x + 1);
        final double m = _windowMean(integral, w, x0, y0, x1, y1);
        final double d = (lum[y * w + x] - m) * 0.7;
        final int o = (y * w + x) * 3;
        rgb[o] = (rgb[o] + d).round().clamp(0, 255);
        rgb[o + 1] = (rgb[o + 1] + d).round().clamp(0, 255);
        rgb[o + 2] = (rgb[o + 2] + d).round().clamp(0, 255);
      }
    }
  }

  static void _buildIntegral(Uint8List g, int w, int h, Float64List s) {
    for (int x = 0; x <= w; x++) {
      s[x] = 0;
    }
    for (int y = 0; y < h; y++) {
      double rowSum = 0;
      final int row = (y + 1) * (w + 1);
      final int prev = y * (w + 1);
      for (int x = 0; x < w; x++) {
        rowSum += g[y * w + x];
        s[row + x + 1] = s[prev + x + 1] + rowSum;
      }
    }
  }

  static Uint8List _dropSpecks(Uint8List bw, int w, int h) {
    final Uint8List mask = Uint8List(w * h);
    for (int i = 0; i < bw.length; i++) {
      mask[i] = bw[i] == 0 ? 1 : 0;
    }
    final _Blob? blob = _largestBlob(mask, w, h, wantValue: 1, allLabels: true);
    if (blob == null) {
      return bw;
    }
    // 面积阈值随分辨率缩放：去掉铅笔灰、纸张纤维这类小点
    final int minArea = math.max(16, (w * h / 120000).round());
    final Uint8List out = Uint8List.fromList(bw);
    final Int32List labels = blob.labels;
    final Int32List sizes = blob.sizes;
    for (int i = 0; i < w * h; i++) {
      final int lb = labels[i];
      if (lb > 0 && sizes[lb] < minArea) {
        out[i] = 255;
      }
    }
    return out;
  }

  static Float64List _integral(Uint8List g, int w, int h) {
    final Float64List s = Float64List((w + 1) * (h + 1));
    for (int y = 0; y < h; y++) {
      double rowSum = 0;
      for (int x = 0; x < w; x++) {
        rowSum += g[y * w + x];
        s[(y + 1) * (w + 1) + x + 1] = s[y * (w + 1) + x + 1] + rowSum;
      }
    }
    return s;
  }

  static double _windowMean(
    Float64List s,
    int w,
    int x0,
    int y0,
    int x1,
    int y1,
  ) {
    final int stride = w + 1;
    final double sum = s[(y1 + 1) * stride + x1 + 1] -
        s[y0 * stride + x1 + 1] -
        s[(y1 + 1) * stride + x0] +
        s[y0 * stride + x0];
    final double area = ((x1 - x0 + 1) * (y1 - y0 + 1)).toDouble();
    return sum / area;
  }

  static int _oddOf(int v) => v.isOdd ? v : v + 1;

  /// 四边各收掉一点，把纸张外沿那条黑边切掉。
  static (Uint8List, int, int) _cropInset(Uint8List g, int w, int h) {
    final int ix = math.max(2, (w * 0.013).round());
    final int iy = math.max(2, (h * 0.013).round());
    final int nw = w - ix * 2;
    final int nh = h - iy * 2;
    if (nw < 32 || nh < 32) {
      return (g, w, h);
    }
    final Uint8List out = Uint8List(nw * nh);
    for (int y = 0; y < nh; y++) {
      final int src = (y + iy) * w + ix;
      out.setRange(y * nw, y * nw + nw, g, src);
    }
    return (out, nw, nh);
  }

  // ---------------------------------------------------------------------------
  // 连通域
  // ---------------------------------------------------------------------------

  static _Blob? _largestBlob(
    Uint8List mask,
    int w,
    int h, {
    required int wantValue,
    bool allLabels = false,
  }) {
    final Int32List labels = Int32List(w * h);
    final List<int> parent = <int>[0];
    final List<int> size = <int>[0];

    int find(int a) {
      int r = a;
      while (parent[r] != r) {
        r = parent[r];
      }
      int c = a;
      while (parent[c] != c) {
        final int nxt = parent[c];
        parent[c] = r;
        c = nxt;
      }
      return r;
    }

    int union(int a, int b) {
      int ra = find(a);
      int rb = find(b);
      if (ra == rb) {
        return ra;
      }
      if (size[ra] < size[rb]) {
        final int t = ra;
        ra = rb;
        rb = t;
      }
      parent[rb] = ra;
      size[ra] += size[rb];
      return ra;
    }

    for (int y = 0; y < h; y++) {
      for (int x = 0; x < w; x++) {
        final int i = y * w + x;
        if (mask[i] != wantValue) {
          continue;
        }
        final int left = x > 0 ? labels[i - 1] : 0;
        final int up = y > 0 ? labels[i - w] : 0;
        if (left == 0 && up == 0) {
          final int nl = parent.length;
          parent.add(nl);
          size.add(1);
          labels[i] = nl;
        } else if (left != 0 && up != 0) {
          labels[i] = union(left, up);
        } else {
          labels[i] = left != 0 ? left : up;
          size[find(labels[i])]++;
        }
      }
    }
    if (parent.length == 1) {
      return null;
    }
    // 统计各根的总面积
    final Int32List total = Int32List(parent.length);
    for (int i = 0; i < w * h; i++) {
      final int l = labels[i];
      if (l != 0) {
        total[find(l)]++;
      }
    }
    int bestLabel = 0;
    int bestArea = 0;
    for (int l = 1; l < parent.length; l++) {
      if (find(l) != l) {
        continue;
      }
      if (total[l] > bestArea) {
        bestArea = total[l];
        bestLabel = l;
      }
    }
    if (bestLabel == 0) {
      return null;
    }
    for (int i = 0; i < w * h; i++) {
      if (labels[i] != 0) {
        labels[i] = find(labels[i]);
      }
    }
    return _Blob(
      label: bestLabel,
      area: bestArea,
      labels: labels,
      sizes: total,
    );
  }
}

class _Pt {
  const _Pt(this.x, this.y);

  final double x;
  final double y;
}

class _Quad {
  const _Quad(this.points, this.outWidth, this.outHeight);

  final List<_Pt> points;
  final int outWidth;
  final int outHeight;
}

class _Blob {
  const _Blob({
    required this.label,
    required this.area,
    required this.labels,
    required this.sizes,
  });

  final int label;
  final int area;
  final Int32List labels;
  final Int32List sizes;
}