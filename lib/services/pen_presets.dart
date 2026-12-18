import 'package:shared_preferences/shared_preferences.dart';

/// 一支「预设笔」：颜色 + 粗细（粗细用和批注层同一套 1.5~14 的刻度）。
///
/// 阅读器和草稿纸共用这份数据，改一处两边都一样。
class PenPreset {
  const PenPreset({required this.colorValue, required this.width});

  /// ARGB 整数，直接喂给 Color。
  final int colorValue;

  /// 和 _widthValue 同刻度，实际线宽 = width / 1000。
  final double width;

  String encode() => '$colorValue|$width';

  static PenPreset? decode(String raw) {
    final List<String> parts = raw.split('|');
    if (parts.length != 2) {
      return null;
    }
    final int? c = int.tryParse(parts[0]);
    final double? w = double.tryParse(parts[1]);
    if (c == null || w == null || w <= 0) {
      return null;
    }
    return PenPreset(colorValue: c, width: w);
  }
}

/// 预设笔的本地存储。读失败、没存过都退回默认四支。
class PenPresetStore {
  static const String _key = 'k12_pen_presets_v1';

  /// 最多能存几支：再多工具条就太长了（参考图那种排一排的样式）。
  static const int limit = 8;

  /// 至少留两支，不然删到空就没得点了。
  static const int minCount = 2;

  /// 默认四支：黑色细笔写字、红色细笔批注、蓝色中号画线、黄色粗笔标重点。
  static const List<PenPreset> defaults = <PenPreset>[
    PenPreset(colorValue: 0xFF1B1F24, width: 3.0),
    PenPreset(colorValue: 0xFFE5484D, width: 3.4),
    PenPreset(colorValue: 0xFF2F6BFF, width: 6.5),
    PenPreset(colorValue: 0xFFF5B301, width: 9.5),
  ];

  static Future<List<PenPreset>> load() async {
    try {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      final List<String>? raw = prefs.getStringList(_key);
      if (raw == null || raw.isEmpty) {
        return List<PenPreset>.of(defaults);
      }
      final List<PenPreset> list = <PenPreset>[];
      for (final String s in raw) {
        final PenPreset? p = PenPreset.decode(s);
        if (p != null) {
          list.add(p);
        }
      }
      return list.isEmpty ? List<PenPreset>.of(defaults) : list;
    } catch (_) {
      return List<PenPreset>.of(defaults);
    }
  }

  static Future<void> save(List<PenPreset> presets) async {
    try {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(
        _key,
        presets.map((PenPreset p) => p.encode()).toList(growable: false),
      );
    } catch (_) {
      // 存不上就只影响下次启动，不打断当前书写。
    }
  }
}