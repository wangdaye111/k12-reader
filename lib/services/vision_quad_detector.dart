import 'dart:async';
import 'dart:math' as math;

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// iOS 原生 Vision 文档边框检测。
///
/// 走 `VNDetectDocumentSegmentationRequest`（iOS 15+，苹果训练好的文档分割模型，
/// VisionKit 系统扫描仪也用它），成片和实时帧都能给出归一化四角坐标。
/// 原生不可用、调用超时或格式不支持时由调用方退回纯 Dart 的 [DocQuadFinder]。
class VisionQuadDetector {
  const VisionQuadDetector._();

  static const MethodChannel _channel = MethodChannel('k12/vision_quad');

  /// 实时帧送给原生前先缩到这个长边，减少 MethodChannel 拷贝量。
  static const int _frameTargetSide = 480;

  /// 实时检测超时；超时后让调用方退回 Dart，避免预览卡住。
  static const Duration _frameTimeout = Duration(milliseconds: 400);

  /// 成片检测给足时间（大图 + 首帧模型加载）。
  static const Duration _fileTimeout = Duration(milliseconds: 1800);

  /// 只有 iOS 原生侧实现了这条通道。
  static bool get isSupported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  /// 对已经拍好的照片文件做文档四角检测。
  ///
  /// 返回 [左上, 右上, 右下, 左下]，坐标为 0~1 的归一化比例（左上角为原点，
  /// 已按 EXIF 方向摆正）。检测不到或调用失败返回 null。
  static Future<List<Offset>?> detectFile(String path) async {
    if (!isSupported || path.isEmpty) {
      return null;
    }
    try {
      final Object? raw = await _channel
          .invokeMethod<Object?>('detectFile', <String, Object?>{'path': path})
          .timeout(_fileTimeout);
      return _parse(raw);
    } catch (_) {
      return null;
    }
  }

  /// 对相机实时帧做文档四角检测。
  ///
  /// 原生通道异常/超时会抛出，交给 [DocEdgeDetector] 决定是否退回 Dart；
  /// 原生正常执行但没找到文档时返回 null。
  static Future<List<Offset>?> detectFrame(CameraImage image) async {
    if (!isSupported) {
      throw UnsupportedError('VisionQuadDetector 只在 iOS 可用');
    }
    if (image.planes.length != 1 ||
        image.width < 32 ||
        image.height < 32) {
      throw UnsupportedError('不支持的相机帧格式');
    }
    final _BgraFrame? frame = _downscaleBgra(image);
    if (frame == null) {
      throw UnsupportedError('不支持的相机帧像素格式');
    }
    final Object? raw = await _channel
        .invokeMethod<Object?>('detectFrame', <String, Object?>{
          'bytes': frame.bytes,
          'width': frame.width,
          'height': frame.height,
          'bytesPerRow': frame.width * 4,
        })
        .timeout(_frameTimeout);
    return _parse(raw);
  }

  /// 把 BGRA 相机帧隔点缩到长边 480 的 BGRA 字节流。
  static _BgraFrame? _downscaleBgra(CameraImage image) {
    final Plane plane = image.planes.first;
    final Uint8List src = plane.bytes;
    final int w = image.width;
    final int h = image.height;
    final int rowStride = plane.bytesPerRow;
    final int pixelStride = plane.bytesPerPixel ?? 4;
    if (pixelStride < 3 || rowStride < w * pixelStride) {
      return null;
    }
    final double scale = math.min(1.0, _frameTargetSide / math.max(w, h));
    final int sw = math.max(16, (w * scale).round());
    final int sh = math.max(16, (h * scale).round());
    final Uint8List out = Uint8List(sw * sh * 4);
    int o = 0;
    for (int sy = 0; sy < sh; sy++) {
      final int py = math.min(h - 1, sy * h ~/ sh);
      final int row = py * rowStride;
      for (int sx = 0; sx < sw; sx++) {
        final int px = math.min(w - 1, sx * w ~/ sw);
        final int off = row + px * pixelStride;
        if (off + 2 < src.length) {
          out[o] = src[off];
          out[o + 1] = src[off + 1];
          out[o + 2] = src[off + 2];
          out[o + 3] = 255;
        } else {
          out[o + 3] = 255;
        }
        o += 4;
      }
    }
    return _BgraFrame(out, sw, sh);
  }

  /// 解析原生返回的 8 个数并做基本几何校验。
  static List<Offset>? _parse(Object? raw) {
    if (raw is! List || raw.length != 8) {
      return null;
    }
    final List<Offset> pts = <Offset>[];
    for (int i = 0; i < 4; i++) {
      final Object? x = raw[i * 2];
      final Object? y = raw[i * 2 + 1];
      if (x is! num || y is! num) {
        return null;
      }
      final double dx = x.toDouble();
      final double dy = y.toDouble();
      if (!dx.isFinite || !dy.isFinite) {
        return null;
      }
      pts.add(Offset(dx.clamp(0.0, 1.0), dy.clamp(0.0, 1.0)));
    }
    if (!_isSaneQuad(pts)) {
      return null;
    }
    return pts;
  }

  /// 面积别太小/别占满整幅，四个角按 TL→TR→BR→BL 保持凸四边形。
  static bool _isSaneQuad(List<Offset> pts) {
    double area = 0;
    for (int i = 0; i < 4; i++) {
      final Offset a = pts[i];
      final Offset b = pts[(i + 1) % 4];
      area += a.dx * b.dy - b.dx * a.dy;
    }
    area = area.abs() * 0.5;
    if (area < 0.04 || area > 0.985) {
      return false;
    }
    double sign = 0;
    for (int i = 0; i < 4; i++) {
      final Offset a = pts[i];
      final Offset b = pts[(i + 1) % 4];
      final Offset c = pts[(i + 2) % 4];
      final double cross =
          (b.dx - a.dx) * (c.dy - b.dy) - (b.dy - a.dy) * (c.dx - b.dx);
      if (cross.abs() < 1e-6) {
        return false;
      }
      if (sign == 0) {
        sign = cross.sign;
      } else if (cross.sign != sign) {
        return false;
      }
    }
    return true;
  }
}

class _BgraFrame {
  const _BgraFrame(this.bytes, this.width, this.height);

  final Uint8List bytes;
  final int width;
  final int height;
}