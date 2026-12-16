/// 照片材料的存储工厂。
///
/// 移动端 / 桌面走真实文件系统，网页版（仅本地预览）走内存。
library;

export 'material_storage_memory.dart'
    if (dart.library.io) 'material_storage_io.dart';
