import 'dart:ui' show Offset;

import 'package:flutter/foundation.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;

import '../models/book.dart';
import 'material_storage.dart';
import 'native_scan_enhancer.dart';
import 'scan_enhancer.dart';
import 'vision_quad_detector.dart';

/// 照片材料：把相机拍的照片 / 相册里的图挂到一本「书」上，好让阅读器直接在图上写字。
class MaterialLibrary {
  MaterialLibrary({ImagePicker? picker}) : _picker = picker ?? ImagePicker();

  final ImagePicker _picker;

  /// 能不能直接调相机。
  /// 网页版在 iPad / 手机上同样可用：image_picker 的 web 实现会给文件选择器带上
  /// capture="environment"，点开就是系统相机；桌面浏览器没有相机，只留相册。
  static bool get cameraAvailable =>
      defaultTargetPlatform == TargetPlatform.iOS ||
      defaultTargetPlatform == TargetPlatform.android;

  /// 相册多选。
  Future<List<XFile>> pickFromGallery() async {
    return _picker.pickMultiImage(imageQuality: 92, maxWidth: 2800);
  }

  /// 相机直拍。
  Future<XFile?> takePhoto() async {
    return _picker.pickImage(
      source: ImageSource.camera,
      imageQuality: 92,
      maxWidth: 2800,
    );
  }

  /// 把选好的照片存成材料。
  ///
  /// [merge] 为真时全部照片合成一份（按顺序翻页），为假时每张各成一份。
  /// 返回新建的材料（合成时 1 份，独立时 N 份）。
  Future<List<Book>> saveAsMaterials({
    required List<XFile> files,
    required String title,
    required bool merge,
    List<bool>? blackWhite,
    List<List<double>?>? quads,
    List<double?>? frameAspects,
    List<List<double>?>? visionQuads,
  }) async {
    if (files.isEmpty) {
      return <Book>[];
    }
    final MaterialStorage storage = MaterialStorage.instance;
    final List<Map<String, Object?>> index = await storage.loadIndex();
    final List<Book> created = <Book>[];
    final int stamp = DateTime.now().millisecondsSinceEpoch;

    Future<Book> writeOne(
      List<XFile> group,
      String name,
      String id,
      List<int> sourceIndexes,
    ) async {
      final List<String> locators = <String>[];
      for (var i = 0; i < group.length; i++) {
        Uint8List bytes = await group[i].readAsBytes();
        String ext = _extOf(group[i].name);
        final int src = i < sourceIndexes.length ? sourceIndexes[i] : i;
        final bool bw = blackWhite == null ||
            src >= blackWhite.length ||
            blackWhite[src];
        // 相机取景页里手动拖过的四角（没有就是 null，由成片时自动检测）。
        final List<double>? manualQuad =
            quads != null && src < quads.length ? quads[src] : null;
        final double? frameAspect = frameAspects != null &&
                src < frameAspects.length
            ? frameAspects[src]
            : null;
        // iOS 先在成片原图上跑一次 Vision 检测（手动四角优先，Vision 作兜底）；
        // 检测不到或非 iOS 就留 null，进后台 isolate 后再走 Dart 兜底。
        List<double>? visionQuad = visionQuads != null &&
                src < visionQuads.length
            ? visionQuads[src]
            : null;
        if (visionQuad == null && VisionQuadDetector.isSupported) {
          final List<Offset>? detected =
              await VisionQuadDetector.detectFile(group[i].path);
          if (detected != null && detected.length == 4) {
            visionQuad = <double>[
              for (final Offset pt in detected) ...<double>[pt.dx, pt.dy],
            ];
          }
        }
        // 拍完直接用成扫描件：自动裁正、去阴影。
        // iOS 优先交给苹果原生 Vision + Core Image 处理（透视拉正、提白、锐化）；
        // 原生不可用/失败再退回纯 Dart 的 ScanEnhancer，原图始终兜底。
        Uint8List? scanned;
        if (NativeScanEnhancer.isSupported) {
          scanned = await NativeScanEnhancer.enhanceFile(
            path: group[i].path,
            blackWhite: bw,
            manualQuad: manualQuad,
            frameAspect: frameAspect,
            visionQuad: visionQuad,
          );
        }
        scanned ??= await compute(_scanTask, <String, Object?>{
          'bytes': bytes,
          'bw': bw,
          'quad': manualQuad,
          'aspect': frameAspect,
          'visionQuad': visionQuad,
        });
        if (scanned != null && scanned.isNotEmpty) {
          bytes = scanned;
          ext = bw ? 'png' : 'jpg';
        }
        locators.add(await storage.saveImage(id, i + 1, bytes, ext));
      }
      final Map<String, Object?> item = <String, Object?>{
        'id': id,
        'title': name,
        'images': locators,
        'importedAt': stamp,
      };
      index.add(item);
      return Book.fromImported(item);
    }

    if (merge) {
      final String id = 'mat_$stamp';
      created.add(
        await writeOne(
          files,
          title,
          id,
          List<int>.generate(files.length, (int i) => i),
        ),
      );
    } else {
      for (var i = 0; i < files.length; i++) {
        final String id = 'mat_${stamp}_$i';
        final String name = files.length == 1 ? title : '$title (${i + 1})';
        created.add(await writeOne(<XFile>[files[i]], name, id, <int>[i]));
      }
    }
    await storage.saveIndex(index);
    return created;
  }

  /// 读取所有材料，按导入时间倒序。
  Future<List<Book>> loadMaterials() async {
    final List<Map<String, Object?>> index = await MaterialStorage.instance
        .loadIndex();
    final List<Book> books = <Book>[];
    for (final Map<String, Object?> item in index) {
      try {
        books.add(Book.fromImported(item));
      } catch (_) {
        // 单条坏了跳过，不影响其它材料。
      }
    }
    books.sort(
      (Book a, Book b) => (b.importedAt ?? 0).compareTo(a.importedAt ?? 0),
    );
    return books;
  }

  Future<void> delete(Book book) async {
    final MaterialStorage storage = MaterialStorage.instance;
    final List<Map<String, Object?>> index = await storage.loadIndex();
    index.removeWhere((Map<String, Object?> e) => e['id'] == book.id);
    await storage.saveIndex(index);
    await storage.deleteMaterial(book.id);
  }

  Future<Uint8List?> readPage(Book book, int page) async {
    final List<String>? paths = book.imagePaths;
    if (paths == null || page < 1 || page > paths.length) {
      return null;
    }
    return MaterialStorage.instance.readImage(paths[page - 1]);
  }

  static String _extOf(String name) {
    final String ext = p.extension(name).replaceFirst('.', '').toLowerCase();
    if (ext == 'png' || ext == 'webp' || ext == 'heic') {
      return ext;
    }
    return 'jpg';
  }
}

/// 后台 isolate 入口：把照片增强成扫描件（可带相机页手动调过的四角或 Vision 四角）。
Uint8List? _scanTask(Map<String, Object?> args) {
  final Uint8List bytes = args['bytes']! as Uint8List;
  final bool bw = args['bw']! as bool;
  final List<double>? quad = args['quad'] as List<double>?;
  final double? aspect = args['aspect'] as double?;
  final List<double>? visionQuad = args['visionQuad'] as List<double>?;
  return bw
      ? ScanEnhancer.run(
          bytes,
          manualQuad: quad,
          frameAspect: aspect,
          visionQuad: visionQuad,
        )
      : ScanEnhancer.runColor(
          bytes,
          manualQuad: quad,
          frameAspect: aspect,
          visionQuad: visionQuad,
        );
}

/// 默认标题：试卷 12-15 18:32
String defaultMaterialTitle([DateTime? now]) {
  final DateTime t = now ?? DateTime.now();
  String two(int v) => v.toString().padLeft(2, '0');
  return '试卷 ${two(t.month)}-${two(t.day)} ${two(t.hour)}:${two(t.minute)}';
}
