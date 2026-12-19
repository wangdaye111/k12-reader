import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Offset;

import 'package:camera/camera.dart';

import 'doc_quad_finder.dart';
import 'vision_quad_detector.dart';

/// 相机实时取景帧里找纸张四边。
///
/// iOS 优先走原生 Vision 文档分割（[VisionQuadDetector]）；不可用/超时时
/// 退回纯 Dart 算法：按块平均缩到约 240 像素长边的灰度图（比隔点抽样更稳、
/// 边缘更准），再交给 [DocQuadFinder] 做多阈值亮块 + 凸包/直线拟合找四角。
/// 找不到就返回 null，宁可不出框也不乱框。
class DocEdgeDetector {
  const DocEdgeDetector._();

  /// 检测用的长边像素数（足够看清边框，又不会拖慢实时预览）。
  static const int _targetSide = 240;

  /// 实时检测：iOS 先用 Vision，原生异常时退回 Dart；其它平台直接走 Dart。
  ///
  /// 返回 [左上, 右上, 右下, 左下]，坐标是 0~1 的画幅比例（左上角为原点）。
  static Future<List<Offset>?> detect(CameraImage image) async {
    if (VisionQuadDetector.isSupported) {
      try {
        // 原生正常执行但没框到文档时返回 null，此时不再用 Dart 硬猜一个框。
        return await VisionQuadDetector.detectFrame(image);
      } catch (_) {
        // 原生通道不可用、格式不支持或超时：退回 Dart 检测。
      }
    }
    return detectDart(image);
  }

  /// 纯 Dart 实时检测（Android 主路径，也是 iOS 原生失败时的兜底）。
  static List<Offset>? detectDart(CameraImage image) {
    final int w = image.width;
    final int h = image.height;
    if (w < 32 || h < 32 || image.planes.isEmpty) {
      return null;
    }
    final int step = math.max(1, (math.max(w, h) / _targetSide).round());
    final int sw = math.max(16, (w + step - 1) ~/ step);
    final int sh = math.max(16, (h + step - 1) ~/ step);
    final Uint8List? gray = _grayFrom(image, sw, sh, step);
    if (gray == null) {
      return null;
    }
    final DocQuad? found = DocQuadFinder.find(gray, sw, sh);
    if (found == null) {
      return null;
    }
    return <Offset>[
      for (final DocPoint p in found.points) Offset(p.x, p.y),
    ];
  }

  /// 按 step×step 方块求平均亮度，得到抗锯齿的缩略灰度图。
  static Uint8List? _grayFrom(CameraImage img, int sw, int sh, int step) {
    final int w = img.width;
    final int h = img.height;
    final Uint8List g = Uint8List(sw * sh);
    if (img.planes.length == 1) {
      final Plane plane = img.planes.first;
      final Uint8List b = plane.bytes;
      final int rs = plane.bytesPerRow;
      final int ps = plane.bytesPerPixel ?? 4;
      for (int sy = 0; sy < sh; sy++) {
        final int py0 = sy * step;
        final int py1 = math.min(py0 + step, h);
        for (int sx = 0; sx < sw; sx++) {
          final int px0 = sx * step;
          final int px1 = math.min(px0 + step, w);
          int sum = 0;
          int cnt = 0;
          for (int py = py0; py < py1; py++) {
            final int row = py * rs;
            for (int px = px0; px < px1; px++) {
              final int off = row + px * ps;
              if (off + 2 >= b.length) {
                sum += 255;
              } else {
                final int bb = b[off];
                final int gg = b[off + 1];
                final int rr = b[off + 2];
                sum += (rr * 77 + gg * 151 + bb * 28) >> 8;
              }
              cnt++;
            }
          }
          g[sy * sw + sx] = cnt > 0 ? (sum / cnt).round() : 255;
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
      final int py0 = sy * step;
      final int py1 = math.min(py0 + step, h);
      for (int sx = 0; sx < sw; sx++) {
        final int px0 = sx * step;
        final int px1 = math.min(px0 + step, w);
        int sum = 0;
        int cnt = 0;
        for (int py = py0; py < py1; py++) {
          final int row = py * rs;
          for (int px = px0; px < px1; px++) {
            final int off = row + px * ps;
            sum += off < b.length ? b[off] : 255;
            cnt++;
          }
        }
        g[sy * sw + sx] = cnt > 0 ? (sum / cnt).round() : 255;
      }
    }
    return g;
  }
}