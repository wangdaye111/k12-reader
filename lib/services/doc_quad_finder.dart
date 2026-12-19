import 'dart:math' as math;
import 'dart:typed_data';

/// 一个二维点（纯 Dart，不依赖 Flutter，UI 层和后台 isolate 都能用）。
class DocPoint {
  const DocPoint(this.x, this.y);

  final double x;
  final double y;
}

/// 找到的纸张四边形：[左上, 右上, 右下, 左下]，坐标归一化到 0~1。
class DocQuad {
  const DocQuad(this.points, {this.fullFrame = false});

  final List<DocPoint> points;

  /// 纸已经铺满整幅画面：不需要再框边（相机页用固定安全框提示）。
  final bool fullFrame;
}

/// 在灰度图里找纸张/物体四边。
///
/// 做法：多档阈值（应对阴影、背光、深色边带）分别取最大亮块 → 外轮廓凸包 →
/// 多边形逼近出四条主边 → 用边界点做稳健直线拟合，相邻边交点作为最终四角。
/// 候选之间按「四条边上的图像梯度」打分，优先选真正贴合边缘且面积够大的框。
/// 找不到可靠四边形时返回 null，宁可不出框也不乱框。
class DocQuadFinder {
  const DocQuadFinder._();

  /// 各档阈值相对 Otsu 阈值的比例。
  static const List<double> _thresholdScales = <double>[
    1.0,
    0.88,
    0.76,
    0.65,
    1.12,
  ];

  static DocQuad? find(Uint8List gray, int w, int h) {
    if (w < 32 || h < 32 || gray.length < w * h) {
      return null;
    }
    final int n = w * h;
    final Uint8List blur = _blur3(gray, w, h);
    final Float32List gm = _gradMag(blur, w, h);
    final int t0 = _otsu(blur);
    List<_P>? bestPts;
    double bestScore = -1;
    bool sawFullFrame = false;

    for (final double scale in _thresholdScales) {
      int thr = (t0 * scale).round();
      if (thr < 25) thr = 25;
      if (thr > 230) thr = 230;
      Uint8List mask = Uint8List(n);
      int bright = 0;
      for (int i = 0; i < n; i++) {
        if (blur[i] >= thr) {
          mask[i] = 1;
          bright++;
        }
      }
      final double brightFrac = bright / n;
      if (brightFrac >= 0.94) {
        sawFullFrame = true;
        continue;
      }
      if (brightFrac < 0.04) {
        continue;
      }
      mask = _openClose(mask, w, h);
      final _Comp? comp = _largestComponent(mask, w, h);
      if (comp == null || comp.area < n * 0.06) {
        continue;
      }
      final List<_P>? boundary =
          _outerBoundary(comp.labels, comp.label, w, h);
      if (boundary == null || boundary.length < 8) {
        continue;
      }
      final List<_P> hull = _convexHull(boundary);
      if (hull.length < 4) {
        continue;
      }
      List<_P>? approx = hull.length == 4 ? hull : _approxQuad(hull);
      if (approx == null) {
        continue;
      }
      approx = _orderQuad(approx);
      final List<_P> quad = _refineQuad(approx, boundary) ?? approx;
      if (!_isConvex(quad)) {
        continue;
      }
      final double diag = _dist(quad[0], quad[2]);
      final double minSide = math.min(w, h) * 0.12;
      bool sidesOk = true;
      for (int i = 0; i < 4; i++) {
        if (_dist(quad[i], quad[(i + 1) % 4]) < minSide) {
          sidesOk = false;
          break;
        }
      }
      if (!sidesOk || diag < 1) {
        continue;
      }
      final double areaFrac = _polyArea(quad) / n;
      if (areaFrac < 0.05) {
        continue;
      }
      // 角点稍微出画（边缘被画面裁掉）可以接受，太离谱的重合就不算数。
      bool inRange = true;
      for (final _P p in quad) {
        if (p.x < -0.12 * w ||
            p.x > 1.12 * w ||
            p.y < -0.12 * h ||
            p.y > 1.12 * h) {
          inRange = false;
          break;
        }
      }
      if (!inRange) {
        continue;
      }
      final double edge = _edgeScore(quad, gm, w, h);
      final double score =
          edge * (0.55 + 0.45 * math.min(1.0, areaFrac / 0.45));
      if (score > bestScore) {
        bestScore = score;
        bestPts = quad;
      }
    }

    if (bestPts == null) {
      if (sawFullFrame) {
        return const DocQuad(<DocPoint>[
          DocPoint(0.03, 0.03),
          DocPoint(0.97, 0.03),
          DocPoint(0.97, 0.97),
          DocPoint(0.03, 0.97),
        ], fullFrame: true);
      }
      return null;
    }
    final double fx = (w - 1).toDouble();
    final double fy = (h - 1).toDouble();
    return DocQuad(<DocPoint>[
      for (final _P p in bestPts)
        DocPoint(
          (p.x / fx).clamp(0.0, 1.0),
          (p.y / fy).clamp(0.0, 1.0),
        ),
    ]);
  }

  // ---------------------------------------------------------------------------
  // 预处理：3x3 高斯模糊（核 1-2-1）与梯度
  // ---------------------------------------------------------------------------

  static Uint8List _blur3(Uint8List src, int w, int h) {
    final Uint8List tmp = Uint8List(w * h);
    for (int y = 0; y < h; y++) {
      final int row = y * w;
      for (int x = 0; x < w; x++) {
        final int l = x > 0 ? src[row + x - 1] : src[row + x];
        final int c = src[row + x];
        final int r = x + 1 < w ? src[row + x + 1] : c;
        tmp[row + x] = (l + 2 * c + r + 2) >> 2;
      }
    }
    final Uint8List out = Uint8List(w * h);
    for (int y = 0; y < h; y++) {
      final int row = y * w;
      final int u = y > 0 ? row - w : row;
      final int d = y + 1 < h ? row + w : row;
      for (int x = 0; x < w; x++) {
        out[row + x] = (tmp[u + x] + 2 * tmp[row + x] + tmp[d + x] + 2) >> 2;
      }
    }
    return out;
  }

  static Float32List _gradMag(Uint8List g, int w, int h) {
    final Float32List out = Float32List(w * h);
    for (int y = 0; y < h; y++) {
      final int ym = y > 0 ? y - 1 : y;
      final int yp = y + 1 < h ? y + 1 : y;
      for (int x = 0; x < w; x++) {
        final int xm = x > 0 ? x - 1 : x;
        final int xp = x + 1 < w ? x + 1 : x;
        final int a = g[ym * w + xm];
        final int b = g[ym * w + x];
        final int c = g[ym * w + xp];
        final int d = g[y * w + xm];
        final int f = g[y * w + xp];
        final int i = g[yp * w + xm];
        final int j = g[yp * w + x];
        final int k = g[yp * w + xp];
        final int gx = (c + 2 * f + k) - (a + 2 * d + i);
        final int gy = (i + 2 * j + k) - (a + 2 * b + c);
        out[y * w + x] = math.sqrt((gx * gx + gy * gy).toDouble());
      }
    }
    return out;
  }

  static int _otsu(Uint8List gray) {
    final Int32List hist = Int32List(256);
    for (int i = 0; i < gray.length; i++) {
      hist[gray[i]]++;
    }
    final int total = gray.length;
    double sum = 0;
    for (int i = 0; i < 256; i++) {
      sum += i * hist[i];
    }
    double sumB = 0;
    int wB = 0;
    double best = -1;
    int threshold = 128;
    for (int t = 0; t < 256; t++) {
      wB += hist[t];
      if (wB == 0) {
        continue;
      }
      final int wF = total - wB;
      if (wF == 0) {
        break;
      }
      sumB += t * hist[t];
      final double mB = sumB / wB;
      final double mF = (sum - sumB) / wF;
      final double between = wB.toDouble() * wF * (mB - mF) * (mB - mF);
      if (between > best) {
        best = between;
        threshold = t;
      }
    }
    return threshold;
  }

  // ---------------------------------------------------------------------------
  // 形态学开运算 + 闭运算（3x3，边缘复制）
  // ---------------------------------------------------------------------------

  static Uint8List _openClose(Uint8List mask, int w, int h) {
    Uint8List m = _morph(mask, w, h, true);
    m = _morph(m, w, h, false);
    m = _morph(m, w, h, false);
    m = _morph(m, w, h, true);
    return m;
  }

  static Uint8List _morph(Uint8List src, int w, int h, bool erode) {
    final Uint8List tmp = Uint8List(w * h);
    for (int y = 0; y < h; y++) {
      final int row = y * w;
      for (int x = 0; x < w; x++) {
        final int c = src[row + x];
        final int l = x > 0 ? src[row + x - 1] : c;
        final int r = x + 1 < w ? src[row + x + 1] : c;
        if (erode) {
          tmp[row + x] = c & l & r;
        } else {
          tmp[row + x] = c | l | r;
        }
      }
    }
    final Uint8List out = Uint8List(w * h);
    for (int y = 0; y < h; y++) {
      final int row = y * w;
      final int u = y > 0 ? row - w : row;
      final int d = y + 1 < h ? row + w : row;
      for (int x = 0; x < w; x++) {
        final int c = tmp[row + x];
        final int a = tmp[u + x];
        final int b = tmp[d + x];
        if (erode) {
          out[row + x] = c & a & b;
        } else {
          out[row + x] = c | a | b;
        }
      }
    }
    return out;
  }

  // ---------------------------------------------------------------------------
  // 连通块与边界提取
  // ---------------------------------------------------------------------------

  static _Comp? _largestComponent(Uint8List mask, int w, int h) {
    final int n = w * h;
    final Int32List labels = Int32List(n);
    final Int32List stack = Int32List(n);
    int next = 0;
    int bestLabel = 0;
    int bestArea = 0;
    for (int start = 0; start < n; start++) {
      if (mask[start] == 0 || labels[start] != 0) {
        continue;
      }
      next++;
      int sp = 0;
      stack[sp++] = start;
      labels[start] = next;
      int area = 0;
      while (sp > 0) {
        final int idx = stack[--sp];
        area++;
        final int x = idx % w;
        final int y = idx ~/ w;
        if (x > 0) {
          final int m = idx - 1;
          if (mask[m] == 1 && labels[m] == 0) {
            labels[m] = next;
            stack[sp++] = m;
          }
        }
        if (x + 1 < w) {
          final int m = idx + 1;
          if (mask[m] == 1 && labels[m] == 0) {
            labels[m] = next;
            stack[sp++] = m;
          }
        }
        if (y > 0) {
          final int m = idx - w;
          if (mask[m] == 1 && labels[m] == 0) {
            labels[m] = next;
            stack[sp++] = m;
          }
        }
        if (y + 1 < h) {
          final int m = idx + w;
          if (mask[m] == 1 && labels[m] == 0) {
            labels[m] = next;
            stack[sp++] = m;
          }
        }
      }
      if (area > bestArea) {
        bestArea = area;
        bestLabel = next;
      }
    }
    if (bestLabel == 0) {
      return null;
    }
    return _Comp(labels, bestLabel, bestArea);
  }

  /// 只取外边界（内部文字/图案形成的孔洞不计入）。
  static List<_P>? _outerBoundary(
    Int32List labels,
    int label,
    int w,
    int h,
  ) {
    final int n = w * h;
    final Uint8List outside = Uint8List(n);
    final Int32List queue = Int32List(n);
    int head = 0;
    int tail = 0;
    void trySeed(int idx) {
      if (labels[idx] != label && outside[idx] == 0) {
        outside[idx] = 1;
        queue[tail++] = idx;
      }
    }

    for (int x = 0; x < w; x++) {
      trySeed(x);
      trySeed((h - 1) * w + x);
    }
    for (int y = 0; y < h; y++) {
      trySeed(y * w);
      trySeed(y * w + w - 1);
    }
    while (head < tail) {
      final int idx = queue[head++];
      final int x = idx % w;
      final int y = idx ~/ w;
      if (x > 0) {
        final int m = idx - 1;
        if (labels[m] != label && outside[m] == 0) {
          outside[m] = 1;
          queue[tail++] = m;
        }
      }
      if (x + 1 < w) {
        final int m = idx + 1;
        if (labels[m] != label && outside[m] == 0) {
          outside[m] = 1;
          queue[tail++] = m;
        }
      }
      if (y > 0) {
        final int m = idx - w;
        if (labels[m] != label && outside[m] == 0) {
          outside[m] = 1;
          queue[tail++] = m;
        }
      }
      if (y + 1 < h) {
        final int m = idx + w;
        if (labels[m] != label && outside[m] == 0) {
          outside[m] = 1;
          queue[tail++] = m;
        }
      }
    }

    final List<_P> pts = <_P>[];
    for (int y = 0; y < h; y++) {
      for (int x = 0; x < w; x++) {
        final int idx = y * w + x;
        if (labels[idx] != label) {
          continue;
        }
        final bool border = x == 0 ||
            y == 0 ||
            x == w - 1 ||
            y == h - 1 ||
            outside[idx - 1] == 1 ||
            outside[idx + 1] == 1 ||
            outside[idx - w] == 1 ||
            outside[idx + w] == 1;
        if (border) {
          pts.add(_P(x.toDouble(), y.toDouble()));
        }
      }
    }
    return pts;
  }

  // ---------------------------------------------------------------------------
  // 凸包与四边形逼近
  // ---------------------------------------------------------------------------

  static List<_P> _convexHull(List<_P> pts) {
    final List<_P> p = List<_P>.of(pts);
    p.sort((_P a, _P b) {
      final int c = a.x.compareTo(b.x);
      return c != 0 ? c : a.y.compareTo(b.y);
    });
    final List<_P> uniq = <_P>[];
    for (final _P q in p) {
      if (uniq.isEmpty || (uniq.last.x - q.x).abs() > 1e-9 ||
          (uniq.last.y - q.y).abs() > 1e-9) {
        uniq.add(q);
      }
    }
    if (uniq.length <= 2) {
      return uniq;
    }
    final List<_P> lower = <_P>[];
    for (final _P q in uniq) {
      while (lower.length >= 2 &&
          _cross(lower[lower.length - 2], lower.last, q) <= 1e-9) {
        lower.removeLast();
      }
      lower.add(q);
    }
    final List<_P> upper = <_P>[];
    for (int i = uniq.length - 1; i >= 0; i--) {
      final _P q = uniq[i];
      while (upper.length >= 2 &&
          _cross(upper[upper.length - 2], upper.last, q) <= 1e-9) {
        upper.removeLast();
      }
      upper.add(q);
    }
    lower.removeLast();
    upper.removeLast();
    return <_P>[...lower, ...upper];
  }

  static List<_P>? _approxQuad(List<_P> hull) {
    double peri = 0;
    for (int i = 0; i < hull.length; i++) {
      peri += _dist(hull[i], hull[(i + 1) % hull.length]);
    }
    if (peri <= 0) {
      return null;
    }
    double eps = 0.02 * peri;
    for (int i = 0; i < 16; i++) {
      final List<_P> poly = _simplifyClosed(hull, eps);
      if (poly.length == 4) {
        return poly;
      }
      if (poly.length > 4) {
        eps *= 1.3;
      } else {
        eps *= 0.72;
      }
    }
    return null;
  }

  static List<_P> _simplifyClosed(List<_P> hull, double eps) {
    if (hull.length <= 2) {
      return hull;
    }
    // 选一对离得最远的顶点把闭环拆成两条链，各自做 Douglas-Peucker。
    int a = 0;
    double best = -1;
    for (int i = 1; i < hull.length; i++) {
      final double d = _dist2(hull[0], hull[i]);
      if (d > best) {
        best = d;
        a = i;
      }
    }
    final List<_P> chain1 = <_P>[];
    for (int i = 0; i <= a; i++) {
      chain1.add(hull[i]);
    }
    final List<_P> chain2 = <_P>[];
    for (int i = a; i < hull.length; i++) {
      chain2.add(hull[i]);
    }
    chain2.add(hull[0]);
    final List<_P> s1 = _rdp(chain1, eps);
    final List<_P> s2 = _rdp(chain2, eps);
    final List<_P> out = <_P>[];
    for (int i = 0; i < s1.length - 1; i++) {
      out.add(s1[i]);
    }
    for (int i = 0; i < s2.length - 1; i++) {
      out.add(s2[i]);
    }
    return out;
  }

  static List<_P> _rdp(List<_P> pts, double eps) {
    if (pts.length < 3) {
      return pts;
    }
    final _P a = pts.first;
    final _P b = pts.last;
    int idx = -1;
    double maxD = -1;
    for (int i = 1; i < pts.length - 1; i++) {
      final double d = _pointSegDist(pts[i], a, b);
      if (d > maxD) {
        maxD = d;
        idx = i;
      }
    }
    if (maxD > eps && idx > 0) {
      final List<_P> left = _rdp(pts.sublist(0, idx + 1), eps);
      final List<_P> right = _rdp(pts.sublist(idx), eps);
      return <_P>[...left.sublist(0, left.length - 1), ...right];
    }
    return <_P>[a, b];
  }

  /// 顺时针排列，并把最靠左上的角放到第 0 位：[左上, 右上, 右下, 左下]。
  static List<_P> _orderQuad(List<_P> pts) {
    double cx = 0;
    double cy = 0;
    for (final _P p in pts) {
      cx += p.x;
      cy += p.y;
    }
    cx /= pts.length;
    cy /= pts.length;
    final List<_P> sorted = List<_P>.of(pts);
    sorted.sort((_P a, _P b) {
      final double aa = math.atan2(a.y - cy, a.x - cx);
      final double ab = math.atan2(b.y - cy, b.x - cx);
      return aa.compareTo(ab);
    });
    int start = 0;
    double best = double.infinity;
    for (int i = 0; i < sorted.length; i++) {
      final double s = sorted[i].x + sorted[i].y;
      if (s < best) {
        best = s;
        start = i;
      }
    }
    return <_P>[
      for (int i = 0; i < sorted.length; i++) sorted[(start + i) % sorted.length],
    ];
  }

  // ---------------------------------------------------------------------------
  // 边界直线拟合，求相邻边交点作为精确角点
  // ---------------------------------------------------------------------------

  static List<_P>? _refineQuad(List<_P> approx, List<_P> boundary) {
    if (boundary.length < 16) {
      return null;
    }
    final List<_P> centers = <_P>[];
    final List<_P> dirs = <_P>[];
    final List<_P> units = <_P>[];
    for (int i = 0; i < 4; i++) {
      final _P a = approx[i];
      final _P b = approx[(i + 1) % 4];
      final double len = _dist(a, b);
      if (len < 5) {
        return null;
      }
      final _P u = _P((b.x - a.x) / len, (b.y - a.y) / len);
      final _P nrm = _P(-u.y, u.x);
      units.add(u);
      final double band = math.max(2.0, math.min(8.0, len * 0.06));
      final List<_P> inBand = <_P>[];
      for (final _P p in boundary) {
        final double rx = p.x - a.x;
        final double ry = p.y - a.y;
        final double along = rx * u.x + ry * u.y;
        if (along < len * 0.12 || along > len * 0.88) {
          continue;
        }
        final double perp = (rx * nrm.x + ry * nrm.y).abs();
        if (perp < band) {
          inBand.add(p);
        }
      }
      if (inBand.length < math.max(8, (len * 0.25).round())) {
        return null;
      }
      // 稳健拟合：PCA 求主方向，按垂直残差去掉离群点后再拟合。
      List<_P> work = inBand;
      _P c = _mean(work);
      _P d = _pcaDir(work, c, u);
      for (int it = 0; it < 2; it++) {
        final _P nn = _P(-d.y, d.x);
        final List<double> res = <double>[
          for (final _P p in work) ((p.x - c.x) * nn.x + (p.y - c.y) * nn.y).abs(),
        ];
        res.sort();
        final double med = res[res.length ~/ 2];
        final double lim = math.max(1.5, med * 2.5);
        final List<_P> kept = <_P>[];
        for (int k = 0; k < work.length; k++) {
          final _P p = work[k];
          final double r = ((p.x - c.x) * nn.x + (p.y - c.y) * nn.y).abs();
          if (r <= lim) {
            kept.add(p);
          }
        }
        if (kept.length < 6 || kept.length < work.length ~/ 2) {
          break;
        }
        work = kept;
        c = _mean(work);
        d = _pcaDir(work, c, u);
      }
      centers.add(c);
      dirs.add(d);
    }
    final List<_P> out = <_P>[];
    for (int i = 0; i < 4; i++) {
      final _P? p = _intersect(
        centers[(i + 3) % 4],
        dirs[(i + 3) % 4],
        centers[i],
        dirs[i],
      );
      if (p == null) {
        return null;
      }
      out.add(p);
    }
    final double diag = _dist(approx[0], approx[2]);
    final double maxMove = math.max(10.0, diag * 0.12);
    for (int i = 0; i < 4; i++) {
      if (_dist(out[i], approx[i]) > maxMove) {
        return null;
      }
    }
    return out;
  }

  static _P _mean(List<_P> pts) {
    double sx = 0;
    double sy = 0;
    for (final _P p in pts) {
      sx += p.x;
      sy += p.y;
    }
    return _P(sx / pts.length, sy / pts.length);
  }

  static _P _pcaDir(List<_P> pts, _P c, _P ref) {
    double sxx = 0;
    double sxy = 0;
    double syy = 0;
    for (final _P p in pts) {
      final double dx = p.x - c.x;
      final double dy = p.y - c.y;
      sxx += dx * dx;
      sxy += dx * dy;
      syy += dy * dy;
    }
    _P d;
    if (sxy.abs() < 1e-9) {
      d = sxx >= syy ? const _P(1, 0) : const _P(0, 1);
    } else {
      final double theta = 0.5 * math.atan2(2 * sxy, sxx - syy);
      d = _P(math.cos(theta), math.sin(theta));
    }
    if (d.x * ref.x + d.y * ref.y < 0) {
      d = _P(-d.x, -d.y);
    }
    return d;
  }

  static _P? _intersect(_P p1, _P d1, _P p2, _P d2) {
    final double det = d1.x * (-d2.y) - d1.y * (-d2.x);
    if (det.abs() < 1e-9) {
      return null;
    }
    final double rx = p2.x - p1.x;
    final double ry = p2.y - p1.y;
    final double a = (rx * (-d2.y) - ry * (-d2.x)) / det;
    return _P(p1.x + d1.x * a, p1.y + d1.y * a);
  }

  // ---------------------------------------------------------------------------
  // 打分与校验
  // ---------------------------------------------------------------------------

  static double _edgeScore(List<_P> quad, Float32List gm, int w, int h) {
    double sum = 0;
    int count = 0;
    for (int i = 0; i < 4; i++) {
      final _P a = quad[i];
      final _P b = quad[(i + 1) % 4];
      final double len = _dist(a, b);
      final int steps = math.max(10, (len / 3).round());
      for (int k = 0; k < steps; k++) {
        final double t = 0.06 + 0.88 * k / (steps - 1);
        final int x = (a.x + (b.x - a.x) * t).round();
        final int y = (a.y + (b.y - a.y) * t).round();
        if (x < 0 || y < 0 || x >= w || y >= h) {
          continue;
        }
        double best = 0;
        final int y0 = y > 0 ? y - 1 : y;
        final int y1 = y + 1 < h ? y + 1 : y;
        final int x0 = x > 0 ? x - 1 : x;
        final int x1 = x + 1 < w ? x + 1 : x;
        for (int yy = y0; yy <= y1; yy++) {
          for (int xx = x0; xx <= x1; xx++) {
            final double v = gm[yy * w + xx];
            if (v > best) best = v;
          }
        }
        sum += best;
        count++;
      }
    }
    return count > 0 ? sum / count : 0;
  }

  static double _polyArea(List<_P> p) {
    double s = 0;
    for (int i = 0; i < p.length; i++) {
      final _P a = p[i];
      final _P b = p[(i + 1) % p.length];
      s += a.x * b.y - b.x * a.y;
    }
    return s.abs() / 2;
  }

  static bool _isConvex(List<_P> p) {
    int sign = 0;
    for (int i = 0; i < p.length; i++) {
      final _P a = p[i];
      final _P b = p[(i + 1) % p.length];
      final _P c = p[(i + 2) % p.length];
      final double cr =
          (b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x);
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
    return sign != 0;
  }

  static double _cross(_P a, _P b, _P c) {
    return (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x);
  }

  static double _pointSegDist(_P p, _P a, _P b) {
    final double dx = b.x - a.x;
    final double dy = b.y - a.y;
    final double len2 = dx * dx + dy * dy;
    if (len2 < 1e-12) {
      return _dist(p, a);
    }
    double t = ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2;
    if (t < 0) t = 0;
    if (t > 1) t = 1;
    final double px = a.x + dx * t;
    final double py = a.y + dy * t;
    final double ex = p.x - px;
    final double ey = p.y - py;
    return math.sqrt(ex * ex + ey * ey);
  }

  static double _dist(_P a, _P b) {
    final double dx = a.x - b.x;
    final double dy = a.y - b.y;
    return math.sqrt(dx * dx + dy * dy);
  }

  static double _dist2(_P a, _P b) {
    final double dx = a.x - b.x;
    final double dy = a.y - b.y;
    return dx * dx + dy * dy;
  }
}

class _P {
  const _P(this.x, this.y);

  final double x;
  final double y;
}

class _Comp {
  const _Comp(this.labels, this.label, this.area);

  final Int32List labels;
  final int label;
  final int area;
}