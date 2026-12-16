import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// 照片材料存哪儿：App 私有目录下的 materials/。
///
/// - index.json 记录有哪些材料
/// - <材料id>/p001.jpg 是每页的原始照片
class MaterialStorage {
  MaterialStorage._();

  static final MaterialStorage instance = MaterialStorage._();

  Directory? _root;

  Future<Directory> _dir() async {
    final Directory? cached = _root;
    if (cached != null) {
      return cached;
    }
    final Directory base = await getApplicationSupportDirectory();
    final Directory dir = Directory(p.join(base.path, 'materials'));
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
    }
    return _root = dir;
  }

  Future<List<Map<String, Object?>>> loadIndex() async {
    final File file = File(p.join((await _dir()).path, 'index.json'));
    if (!file.existsSync()) {
      return <Map<String, Object?>>[];
    }
    try {
      final Object? decoded = jsonDecode(await file.readAsString());
      if (decoded is List) {
        return decoded.whereType<Map<String, Object?>>().toList();
      }
    } catch (_) {
      // 索引坏了就当没有，别让 App 打不开。
    }
    return <Map<String, Object?>>[];
  }

  Future<void> saveIndex(List<Map<String, Object?>> items) async {
    final File file = File(p.join((await _dir()).path, 'index.json'));
    await file.writeAsString(jsonEncode(items));
  }

  Future<String> saveImage(
    String materialId,
    int index,
    Uint8List bytes,
    String ext,
  ) async {
    final Directory dir = Directory(p.join((await _dir()).path, materialId));
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
    }
    final String name = 'p${index.toString().padLeft(3, '0')}.$ext';
    await File(p.join(dir.path, name)).writeAsBytes(bytes);
    return '$materialId/$name';
  }

  Future<Uint8List?> readImage(String locator) async {
    final File file = File(p.join((await _dir()).path, locator));
    if (!file.existsSync()) {
      return null;
    }
    return file.readAsBytes();
  }

  Future<void> deleteMaterial(String materialId) async {
    final Directory dir = Directory(p.join((await _dir()).path, materialId));
    if (dir.existsSync()) {
      await dir.delete(recursive: true);
    }
  }
}
