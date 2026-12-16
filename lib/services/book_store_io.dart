import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// 本地教材库（真实文件系统版）。
///
/// 目录结构：`<应用支持目录>/library/`
/// - `index.json`：下载过哪些书
/// - `<书id>.pdf`：书本身
class BookStore {
  BookStore._();

  static final BookStore instance = BookStore._();

  Directory? _root;

  Future<Directory> _dir() async {
    final Directory? cached = _root;
    if (cached != null) {
      return cached;
    }
    final Directory base = await getApplicationSupportDirectory();
    final Directory dir = Directory(p.join(base.path, 'library'));
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
    }
    return _root = dir;
  }

  File _indexFile(Directory dir) => File(p.join(dir.path, 'index.json'));

  Future<List<Map<String, Object?>>> loadIndex() async {
    final File file = _indexFile(await _dir());
    if (!file.existsSync()) {
      return <Map<String, Object?>>[];
    }
    try {
      final Object? decoded = jsonDecode(await file.readAsString());
      if (decoded is List) {
        return decoded.whereType<Map<String, Object?>>().toList();
      }
    } catch (_) {
      // 索引坏了当作空，别让书库打不开。
    }
    return <Map<String, Object?>>[];
  }

  Future<void> saveIndex(List<Map<String, Object?>> items) async {
    await _indexFile(await _dir()).writeAsString(jsonEncode(items));
  }

  /// 下载 [url] 存成一本书，返回落地信息。
  ///
  /// [onProgress] 回调 0~1 的进度；拿不到总长度时回调 -1。
  Future<Map<String, Object?>> download({
    required String id,
    required String url,
    required Map<String, Object?> meta,
    void Function(double progress)? onProgress,
  }) async {
    final Directory dir = await _dir();
    final File target = File(p.join(dir.path, '$id.pdf'));
    final File temp = File(p.join(dir.path, '$id.downloading'));

    final HttpClient client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 30)
      ..userAgent = 'Mozilla/5.0 (iPad; CPU OS 17_0 like Mac OS X)';
    try {
      final HttpClientRequest request = await client.getUrl(Uri.parse(url));
      request.headers.set(
        HttpHeaders.refererHeader,
        'https://jsjy.mtc.edu.cn/',
      );
      final HttpClientResponse response = await request.close();
      if (response.statusCode != 200) {
        throw HttpException('服务器返回 ${response.statusCode}');
      }
      final int total = response.contentLength;
      int received = 0;
      final IOSink sink = temp.openWrite();
      try {
        await for (final List<int> chunk in response) {
          sink.add(chunk);
          received += chunk.length;
          if (onProgress != null) {
            onProgress(total > 0 ? received / total : -1);
          }
        }
      } finally {
        await sink.flush();
        await sink.close();
      }
      if (received < 10240) {
        throw const HttpException('下载到的内容太小，可能不是 PDF');
      }
      // 校验文件头，防止下回来一个登录页 HTML。
      final RandomAccessFile raf = await temp.open();
      final Uint8List head = await raf.read(4);
      await raf.close();
      final String magic = String.fromCharCodes(head);
      if (magic != '%PDF') {
        throw const HttpException('这个链接返回的不是 PDF 文件');
      }
      if (target.existsSync()) {
        target.deleteSync();
      }
      temp.renameSync(target.path);

      final Map<String, Object?> entry = <String, Object?>{
        ...meta,
        'id': id,
        'localPath': target.path,
        'bytes': received,
      };
      final List<Map<String, Object?>> index = await loadIndex();
      index.removeWhere((Map<String, Object?> e) => e['id'] == id);
      index.add(entry);
      await saveIndex(index);
      return entry;
    } finally {
      client.close(force: true);
      if (temp.existsSync()) {
        try {
          temp.deleteSync();
        } catch (_) {}
      }
    }
  }

  /// 把已有的 PDF 字节存成一本书（用于本地导入）。
  Future<Map<String, Object?>> saveBytes({
    required String id,
    required Uint8List bytes,
    required Map<String, Object?> meta,
  }) async {
    final Directory dir = await _dir();
    final File target = File(p.join(dir.path, '$id.pdf'));
    await target.writeAsBytes(bytes, flush: true);
    final Map<String, Object?> entry = <String, Object?>{
      ...meta,
      'id': id,
      'localPath': target.path,
      'bytes': bytes.length,
    };
    final List<Map<String, Object?>> index = await loadIndex();
    index.removeWhere((Map<String, Object?> e) => e['id'] == id);
    index.add(entry);
    await saveIndex(index);
    return entry;
  }

  Future<void> delete(String id) async {
    final Directory dir = await _dir();
    final File file = File(p.join(dir.path, '$id.pdf'));
    if (file.existsSync()) {
      file.deleteSync();
    }
    final List<Map<String, Object?>> index = await loadIndex();
    index.removeWhere((Map<String, Object?> e) => e['id'] == id);
    await saveIndex(index);
  }

  /// 索引里登记的路径是否还在（用户可能手动删过文件）。
  bool exists(String path) => File(path).existsSync();
}
