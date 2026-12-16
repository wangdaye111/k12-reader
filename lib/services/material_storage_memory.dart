import 'dart:typed_data';

/// 网页版（只用于本地预览）没有可写文件系统，材料暂存在内存里。
/// 刷新页面即丢失；iPad 真机走 material_storage_io.dart，是真正落盘的。
class MaterialStorage {
  MaterialStorage._();

  static final MaterialStorage instance = MaterialStorage._();

  static final Map<String, Uint8List> _blobs = <String, Uint8List>{};
  static List<Map<String, Object?>> _index = <Map<String, Object?>>[];

  Future<List<Map<String, Object?>>> loadIndex() async =>
      List<Map<String, Object?>>.of(_index);

  Future<void> saveIndex(List<Map<String, Object?>> items) async {
    _index = List<Map<String, Object?>>.of(items);
  }

  Future<String> saveImage(
    String materialId,
    int index,
    Uint8List bytes,
    String ext,
  ) async {
    final String key = '$materialId/p$index.$ext';
    _blobs[key] = bytes;
    return key;
  }

  Future<Uint8List?> readImage(String locator) async => _blobs[locator];

  Future<void> deleteMaterial(String materialId) async {
    _blobs.removeWhere((String k, _) => k.startsWith('$materialId/'));
  }
}
