import 'dart:typed_data';

/// 本地教材库（Web 预览版）：只在内存里记一笔，刷新即丢。
///
/// 真正下载教材要在 iPad / 桌面上跑，网页预览只是为了看界面。
class BookStore {
  BookStore._();

  static final BookStore instance = BookStore._();

  final List<Map<String, Object?>> _index = <Map<String, Object?>>[];

  Future<List<Map<String, Object?>>> loadIndex() async =>
      List<Map<String, Object?>>.unmodifiable(_index);

  Future<void> saveIndex(List<Map<String, Object?>> items) async {
    _index
      ..clear()
      ..addAll(items);
  }

  Future<Map<String, Object?>> download({
    required String id,
    required String url,
    required Map<String, Object?> meta,
    void Function(double progress)? onProgress,
  }) async {
    throw UnsupportedError('网页预览不能下载教材，请在 iPad 上用');
  }

  Future<Map<String, Object?>> saveBytes({
    required String id,
    required Uint8List bytes,
    required Map<String, Object?> meta,
  }) async {
    throw UnsupportedError('网页预览不能保存教材，请在 iPad 上用');
  }

  Future<void> delete(String id) async {
    _index.removeWhere((Map<String, Object?> e) => e['id'] == id);
  }

  bool exists(String path) => false;
}
