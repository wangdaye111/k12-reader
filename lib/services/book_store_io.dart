import 'dart:async';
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
  ///
  /// 国内网络直连 raw.githubusercontent.com 经常被中途掐断（connection reset），
  /// 所以这里做了两件事：
  /// 1. 断了就带 `Range: bytes=已下载-` 接着下，已经下的不白费；
  /// 2. 直连不通时自动换镜像（gh-proxy.com / jsdelivr）重试同一本。
  Future<Map<String, Object?>> download({
    required String id,
    required String url,
    required Map<String, Object?> meta,
    void Function(double progress)? onProgress,
  }) async {
    final Directory dir = await _dir();
    final File target = File(p.join(dir.path, '$id.pdf'));
    final File temp = File(p.join(dir.path, '$id.downloading'));

    final List<String> candidates = _candidateUrls(url);
    int received = 0;
    int total = -1;
    int candidate = 0;
    int failuresHere = 0;
    Object? lastError;

    while (candidate < candidates.length) {
      final String from = candidates[candidate];
      final HttpClient client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 20)
        ..idleTimeout = const Duration(seconds: 25)
        ..userAgent = 'Mozilla/5.0 (iPad; CPU OS 17_0 like Mac OS X)';
      var restarted = false;
      try {
        final HttpClientRequest request = await client.getUrl(Uri.parse(from));
        request.headers.set(
          HttpHeaders.refererHeader,
          'https://jsjy.mtc.edu.cn/',
        );
        if (received > 0) {
          request.headers.set(
            HttpHeaders.rangeHeader,
            'bytes=$received-',
          );
        }
        final HttpClientResponse response = await request.close();
        final int status = response.statusCode;
        if (status == 416) {
          // Range 越界：多半是上次其实已经下完，跳出去做校验。
          await response.drain<void>();
          break;
        }
        if (status != 200 && status != 206) {
          await response.drain<void>();
          throw HttpException('服务器返回 $status');
        }
        // 服务器不认 Range（回了 200）就从 0 重下。
        if (received > 0 && status == 200) {
          received = 0;
          restarted = true;
        }
        // 总长：优先从 Content-Range（bytes 0-99/16598098）里拿。
        final String? cr = response.headers.value(
          HttpHeaders.contentRangeHeader,
        );
        if (cr != null) {
          final int slash = cr.lastIndexOf('/');
          final int? parsed =
              slash >= 0 ? int.tryParse(cr.substring(slash + 1)) : null;
          if (parsed != null && parsed > 0) {
            total = parsed;
          }
        }
        if (total <= 0 && response.contentLength > 0) {
          total = received + response.contentLength;
        }

        final IOSink sink = temp.openWrite(
          mode: restarted || received == 0 ? FileMode.write : FileMode.append,
        );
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

        // 没报错但连接提前结束（流断了）：接着续传。
        if (total > 0 && received < total) {
          throw const HttpException('连接提前中断');
        }
        if (total <= 0 && received <= 0) {
          throw const HttpException('没有收到数据');
        }
        break; // 下完了
      } catch (e) {
        lastError = e;
        failuresHere++;
        // 同一个源连续失败 2 次就换下一个镜像；换源时从头开始（不同源的 Range 不可靠）。
        if (failuresHere >= 2) {
          candidate++;
          failuresHere = 0;
          received = 0;
          total = -1;
        } else {
          await Future<void>.delayed(const Duration(milliseconds: 600));
        }
      } finally {
        client.close(force: true);
      }
    }

    try {
      if (candidate >= candidates.length && lastError != null) {
        throw lastError;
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
      if (temp.existsSync()) {
        try {
          temp.deleteSync();
        } catch (_) {}
      }
    }
  }

  /// 把原始链接排成候选列表。
  ///
  /// 只对 GitHub 的地址加镜像；别的链接原样试。
  /// raw.githubusercontent.com 在国内直连经常只有十几 KB/s 还会被掐断，
  /// 所以先走加速镜像，镜像不行再退回直连，最后用 jsDelivr。
  static List<String> _candidateUrls(String url) {
    if (url.startsWith('https://raw.githubusercontent.com/')) {
      final List<String> out = <String>['https://gh-proxy.com/$url', url];
      // jsDelivr 也有 GitHub 镜像，单文件 20MB 以内可用。
      final String path = url.substring(
        'https://raw.githubusercontent.com/'.length,
      );
      final List<String> segs = path.split('/');
      if (segs.length >= 4) {
        final String owner = segs[0];
        final String repo = segs[1];
        final String branch = segs[2];
        final String rest = segs.sublist(3).join('/');
        out.add('https://cdn.jsdelivr.net/gh/$owner/$repo@$branch/$rest');
      }
      return out;
    }
    if (url.startsWith('https://github.com/')) {
      return <String>['https://gh-proxy.com/$url', url];
    }
    return <String>[url];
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
