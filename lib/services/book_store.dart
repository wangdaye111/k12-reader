/// 本地教材库：从网上按需下载的教材存在哪儿。
///
/// 桌面 / iOS 走真实文件系统，Web 预览只放内存（刷新即丢）。
library;

export 'book_store_memory.dart' if (dart.library.io) 'book_store_io.dart';
