import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Offset;

import 'package:camera/camera.dart';

/// 相机实时取景帧里找纸张四边。
///
/// 每秒只处理十来帧低分辨率灰度图：把画面分成亮区、取最大一块亮区，
/// 用极值法找四个角。找不到就返回 null，宁可不出框也不乱框。
class DocEdgeDetector {
  const DocEdgeDetector._();

  /// 检测用的长边像素数（越小越快，180 足够看出一张纸）。
  static const int _targetSide = 180;

  /// 返回 [左上, 右上, 右下, 左下]，坐标是 0~1 的画幅比例（左上角为原点）。
  static List<Offset>? detect(CameraImage image) {
    final int w = image.width;
    final int h = image.height;
    if (w < 32 || h < 32 || image.planes.isEmpty) {
      return null;
    }
    final int step = math.max(1, (math.max(w, h) / _targetSide).floor());
    final int sw = math.max(16, (w + step - 1) ~/ step);
    final int sh = math.max(16, (h + step - 1) ~/ step);
    final Uint8List? gray = _grayFrom(image, sw, sh, step);
    if (gray == null) {
      return null;
    }

    final int t = _otsu(gray);
    final int thr = math.max(t, 100);
    final Uint8List mask = Uint8List(sw * sh);
    int bright = 0;
    for (int i = 0; i < sw * sh; i++) {
      if (gray[i] >= thr) {
        mask[i] = 1;
        bright++;
      }
    }
    final double brightFrac = bright / (sw * sh);
    // 纸已经铺满画面：直接沿画面边缘留一点安全边。
    if (brightFrac >= 0.94) {
      return const <Offset>[
        Offset(0.03, 0.03),
        Offset(0.97, 0.03),
        Offset(0.97, 0.97),
        Offset(0.03, 0.97),
      ];
    }
    if (brightFrac < 0.05) {
      return null;
    }

    final Int32List labels = Int32List(sw * sh);
    final Int32List stack = Int32List(sw * sh);
    int bestLabel = 0;
    int bestArea = 0;
    int nextLabel = 0;
    for (int start = 0; start < sw * sh; start++) {
      if (mask[start] == 0 || labels[start] != 0) {
        continue;
      }
      nextLabel++;
      int sp = 0;
      stack[sp++] = start;
      labels[start] = nextLabel;
      int area = 0;
      while (sp > 0) {
        final int idx = stack[--sp];
        area++;
        final int x = idx % sw;
        final int y = idx ~/ sw;
        if (x > 0) {
          final int n = idx - 1;
          if (mask[n] == 1 && labels[n] == 0) {
            labels[n] = nextLabel;
            stack[sp++] = n;
          }
        }
        if (x + 1 < sw) {
          final int n = idx + 1;
          if (mask[n] == 1 && labels[n] == 0) {
            labels[n] = nextLabel;
            stack[sp++] = n;
          }
        }
        if (y > 0) {
          final int n = idx - sw;
          if (mask[n] == 1 && labels[n] == 0) {
            labels[n] = nextLabel;
            stack[sp++] = n;
          }
        }
        if (y + 1 < sh) {
          final int n = idx + sw;
          if (mask[n] == 1 && labels[n] == 0) {
            labels[n] = nextLabel;
            stack[sp++] = n;
          }
        }
      }
      if (area > bestArea) {
        bestArea = area;
        bestLabel = nextLabel;
      }
    }
    if (bestLabel == 0 || bestArea < sw * sh * 0.05) {
      return null;
    }

    int tlX = -1, tlY = 0, trX = -1, trY = 0;
    int brX = -1, brY = 0, blX = -1, blY = 0;
    double tlV = double.infinity, trV = -double.infinity;
    double brV = -double.infinity, blV = double.infinity;
    for (int y = 0; y < sh; y++) {
      for (int x = 0; x < sw; x++) {
        if (labels[y * sw + x] != bestLabel) {
          continue;
        }
        final double sum = (x + y).toDouble();
        final double dif = (x - y).toDouble();
        if (sum < tlV) {
          tlV = sum;
          tlX = x;
          tlY = y;
        }
        if (dif > trV) {
          trV = dif;
          trX = x;
          trY = y;
        }
        if (sum > brV) {
          brV = sum;
          brX = x;
          brY = y;
        }
        if (dif < blV) {
          blV = dif;
          blX = x;
          blY = y;
        }
      }
    }
    if (tlX < 0 || trX < 0 || brX < 0 || blX < 0) {
      return null;
    }
    final List<Offset> s = <Offset>[
      Offset(tlX.toDouble(), tlY.toDouble()),
      Offset(trX.toDouble(), trY.toDouble()),
      Offset(brX.toDouble(), brY.toDouble()),
      Offset(blX.toDouble(), blY.toDouble()),
    ];
    final double area = _polyArea(s);
    if (area < sw * sh * 0.06) {
      return null;
    }
    if (!_isConvex(s)) {
      return null;
    }
    final double minSide = math.min(sw, sh) * 0.18;
    if (_dist(s[0], s[1]) < minSide ||
        _dist(s[1], s[2]) < minSide ||
        _dist(s[2], s[3]) < minSide ||
        _dist(s[3], s[0]) < minSide) {
      return null;
    }

    final double fx = (sw - 1).toDouble();
    final double fy = (sh - 1).toDouble();
    return <Offset>[
      for (final Offset p in s)
        Offset((p.dx / fx).clamp(0.0, 1.0), (p.dy / fy).clamp(0.0, 1.0)),
    ];
  }

  static Uint8List? _grayFrom(CameraImage img, int sw, int sh, int step) {
    final Uint8List g = Uint8List(sw * sh);
    final int w = img.width;
    final int h = img.height;
    if (img.planes.length == 1) {
      final Plane plane = img.planes.first;
      final Uint8List b = plane.bytes;
      final int rs = plane.bytesPerRow;
      final int ps = plane.bytesPerPixel ?? 4;
      for (int sy = 0; sy < sh; sy++) {
        final int py = sy * step;
        if (py >= h) {
          break;
        }
        final int row = py * rs;
        for (int sx = 0; sx < sw; sx++) {
          final int px = sx * step;
          if (px >= w) {
            break;
          }
          final int off = row + px * ps;
          if (off + 2 >= b.length) {
            g[sy * sw + sx] = 255;
            continue;
          }
          final int bb = b[off];
          final int gg = b[off + 1];
          final int rr = b[off + 2];
          g[sy * sw + sx] = (rr * 77 + gg * 151 + bb * 28) >> 8;
        }
      }
      return g;
    }
    // YUV420：第一块平面就是亮度 Y，不用算颜色。
    final Plane plane = img.planes.first;
    final Uint8List b = plane.bytes;
    final int rs = plane.bytesPerRow;
    final int ps = plane.bytesPerPixel ?? 1;
    for (int sy = 0; sy < sh; sy++) {
      final int py = sy * step;
      if (py >= h) {
        break;
      }
      final int row = py * rs;
      for (int sx = 0; sx < sw; sx++) {
        final int px = sx * step;
        if (px >= w) {
          break;
        }
        final int off = row + px * ps;
        g[sy * sw + sx] = off < b.length ? b[off] : 255;
      }
    }
    return g;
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

  static double _polyArea(List<Offset> p) {
    double s = 0;
    for (int i = 0; i < p.length; i++) {
      final Offset a = p[i];
      final Offset b = p[(i + 1) % p.length];
      s += a.dx * b.dy - b.dx * a.dy;
    }
    return s.abs() / 2;
  }

  static bool _isConvex(List<Offset> p) {
    int sign = 0;
    for (int i = 0; i < p.length; i++) {
      final Offset a = p[i];
      final Offset b = p[(i + 1) % p.length];
      final Offset c = p[(i + 2) % p.length];
      final double cr = (b.dx - a.dx) * (c.dy - b.dy) -
          (b.dy - a.dy) * (c.dx - b.dx);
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

  static double _dist(Offset a, Offset b) {
    final double dx = a.dx - b.dx;
    final double dy = a.dy - b.dy;
    return math.sqrt(dx * dx + dy * dy);
  }
}