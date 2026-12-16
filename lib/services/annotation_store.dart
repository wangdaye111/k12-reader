/// 批注持久化：按「书 + 页」保存每页笔迹。
///
/// 存储后端可替换：
///   - iOS / Android / 桌面：应用沙盒 Documents/annotations 下的 JSON 文件
///   - Web（本地预览用）：SharedPreferences
/// 后续要同步到云端时，只需再实现一个 [KeyValueBackend]。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/annotation.dart';

/// 键值存储后端。
abstract class KeyValueBackend {
  Future<String?> read(String key);

  Future<void> write(String key, String value);

  Future<void> remove(String key);
}

/// 基于 SharedPreferences 的后端（Web 本地预览使用）。
class PrefsBackend implements KeyValueBackend {
  PrefsBackend(this._prefs);

  final SharedPreferences _prefs;

  @override
  Future<String?> read(String key) async => _prefs.getString(key);

  @override
  Future<void> write(String key, String value) async {
    await _prefs.setString(key, value);
  }

  @override
  Future<void> remove(String key) async {
    await _prefs.remove(key);
  }
}

/// 基于本地文件的后端（iOS / Android / 桌面使用）。
class FileBackend implements KeyValueBackend {
  FileBackend(this._dir);

  final Directory _dir;

  File _fileFor(String key) =>
      File(p.join(_dir.path, '${_safeName(key)}.json'));

  @override
  Future<String?> read(String key) async {
    final file = _fileFor(key);
    if (!await file.exists()) {
      return null;
    }
    return file.readAsString();
  }

  @override
  Future<void> write(String key, String value) async {
    final file = _fileFor(key);
    await file.parent.create(recursive: true);
    await file.writeAsString(value, flush: true);
  }

  @override
  Future<void> remove(String key) async {
    final file = _fileFor(key);
    if (await file.exists()) {
      await file.delete();
    }
  }

  static String _safeName(String key) =>
      key.replaceAll(RegExp(r'[^A-Za-z0-9_.-]'), '_');
}

/// 创建当前平台默认的存储后端。
Future<KeyValueBackend> createDefaultBackend() async {
  if (kIsWeb) {
    return PrefsBackend(await SharedPreferences.getInstance());
  }
  final docs = await getApplicationDocumentsDirectory();
  final dir = Directory(p.join(docs.path, 'annotations'));
  if (!await dir.exists()) {
    await dir.create(recursive: true);
  }
  return FileBackend(dir);
}

/// 批注仓库。
class AnnotationStore {
  AnnotationStore(this._backend);

  final KeyValueBackend _backend;

  String _key(String bookId, int page) => '${bookId}__p$page';

  Future<PageAnnotation> load(String bookId, int page) async {
    final raw = await _backend.read(_key(bookId, page));
    if (raw == null || raw.isEmpty) {
      return PageAnnotation.empty;
    }
    return PageAnnotation.fromJsonString(raw);
  }

  Future<void> save(String bookId, int page, PageAnnotation data) async {
    await _backend.write(_key(bookId, page), jsonEncode(data.toJson()));
  }

  Future<void> clearPage(String bookId, int page) async {
    await _backend.remove(_key(bookId, page));
  }
}
