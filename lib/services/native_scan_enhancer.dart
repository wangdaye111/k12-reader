import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// iOS 原生成片矫正增强（苹果 Vision 找边 + Core Image 透视拉正/增强）。
///
/// 只负责把已经拍好的照片交给原生处理，返回处理后的图片字节；
/// 原生不可用、超时或处理失败时返回 null，由调用方退回纯 Dart 的
/// [ScanEnhancer]，保证照片一定能留下。
class NativeScanEnhancer {
  const NativeScanEnhancer._();

  static const MethodChannel _channel = MethodChannel('k12/native_scan');

  /// 大图 + 首次加载 Core Image 滤镜，给足 15 秒。
  static const Duration _timeout = Duration(seconds: 15);

  static bool get isSupported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  /// 对拍好的照片做透视矫正 + 提白增强。
  ///
  /// [manualQuad] 为相机页手动拖过的四角（TL,TR,BR,BL 归一化坐标），
  /// 只有与照片宽高比基本一致时原生才会采用；[frameAspect] 是取景框比例。
  /// 返回处理后的图片字节，失败返回 null。
  static Future<Uint8List?> enhanceFile({
    required String path,
    required bool blackWhite,
    List<double>? manualQuad,
    double? frameAspect,
    List<double>? visionQuad,
  }) async {
    if (!isSupported || path.isEmpty) {
      return null;
    }
    String? outPath;
    try {
      outPath = await _channel.invokeMethod<String>('enhanceFile', <String, Object?>{
        'path': path,
        'blackWhite': blackWhite,
        'manualQuad': manualQuad,
        'frameAspect': frameAspect,
        'visionQuad': visionQuad,
      }).timeout(_timeout);
      if (outPath == null || outPath.isEmpty) {
        return null;
      }
      final Uint8List bytes = await File(outPath).readAsBytes();
      return bytes.isEmpty ? null : bytes;
    } catch (_) {
      return null;
    } finally {
      if (outPath != null && outPath.isNotEmpty) {
        try {
          await File(outPath).delete();
        } catch (_) {
          // 临时文件清理失败不影响成片
        }
      }
    }
  }
}