import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

/// 当前安装版本：必须与 pubspec.yaml 的 version 一起改（1.0.1+2 → 1.0.1 / 2）。
const String kAppVersion = '1.0.1';
const int kAppBuild = 2;

/// 自更新清单地址（EchoSync 隧道公网托管，见 MIKE H:\work\echosync\k12_update.py）。
const String kUpdateManifestUrl = 'https://echosync.top/k12/update.json';

class AppUpdateInfo {
  const AppUpdateInfo({
    required this.version,
    required this.build,
    required this.notes,
    required this.ipaUrl,
    required this.size,
  });

  final String version;
  final int build;
  final String notes;
  final String ipaUrl;
  final int size;

  double get sizeMb => size / 1024 / 1024;
}

class AppUpdater {
  static const MethodChannel _channel = MethodChannel('k12/updater');

  /// 拉取最新版本清单；网络/解析失败抛异常，由调用方提示用户。
  static Future<AppUpdateInfo> fetchLatest() async {
    final HttpClient client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 12);
    try {
      final HttpClientRequest req = await client
          .getUrl(Uri.parse(kUpdateManifestUrl))
          .timeout(const Duration(seconds: 15));
      req.headers.set(HttpHeaders.cacheControlHeader, 'no-cache');
      // Cloudflare 会拦截默认 UA 的脚本请求（error 1010），必须带自己的 UA
      req.headers.set(HttpHeaders.userAgentHeader, 'K12Reader/$kAppVersion (iOS)');
      final HttpClientResponse resp =
          await req.close().timeout(const Duration(seconds: 20));
      if (resp.statusCode != 200) {
        throw HttpException('HTTP ${resp.statusCode}');
      }
      final String text = await resp
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 20));
      final Map<String, dynamic> map = jsonDecode(text) as Map<String, dynamic>;
      return AppUpdateInfo(
        version: (map['version'] ?? '').toString(),
        build: int.tryParse('${map['build'] ?? 0}') ?? 0,
        notes: (map['notes'] ?? '').toString(),
        ipaUrl: (map['ipa_url'] ?? '').toString(),
        size: int.tryParse('${map['size'] ?? 0}') ?? 0,
      );
    } finally {
      client.close(force: true);
    }
  }

  static bool isNewer(AppUpdateInfo info) => info.build > kAppBuild;

  /// 把 IPA 地址交给 TrollStore（apple-magnifier://install?url=...）。
  static Future<bool> installIpa(String ipaUrl) async {
    if (!Platform.isIOS) {
      return false;
    }
    try {
      final bool? ok = await _channel.invokeMethod<bool>(
        'installIpa',
        <String, dynamic>{'ipaUrl': ipaUrl},
      );
      return ok ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }
}