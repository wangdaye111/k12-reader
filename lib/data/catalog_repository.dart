import 'dart:convert';

import 'package:flutter/services.dart';

import '../models/book.dart';

/// 读取资源清单 assets/catalog.json。
///
/// 目前教材以 assets 形式随应用打包；后续若改为云端或本地文件，
/// 只需替换本类的数据来源，上层页面不用改。
class CatalogRepository {
  const CatalogRepository({this.assetPath = 'assets/catalog.json'});

  final String assetPath;

  Future<List<Book>> loadBooks() async {
    final String raw = await rootBundle.loadString(assetPath);
    final Object? decoded = jsonDecode(raw);
    if (decoded is! Map<String, Object?>) {
      throw const FormatException('catalog.json 格式错误：顶层应为对象');
    }
    final Object? list = decoded['books'];
    if (list is! List<Object?>) {
      throw const FormatException('catalog.json 格式错误：缺少 books 数组');
    }
    return list
        .whereType<Map<String, Object?>>()
        .map(Book.fromJson)
        .toList(growable: false);
  }
}
