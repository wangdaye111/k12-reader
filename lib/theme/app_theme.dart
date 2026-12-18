import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

/// 全局配色与主题：浅色、简约、圆角卡片。
class AppTheme {
  const AppTheme._();

  static const Color background = Color(0xFFF4F6F9);
  static const Color surface = Color(0xFFFFFFFF);
  static const Color border = Color(0x1A0B1220);
  static const Color textPrimary = Color(0xFF111827);
  static const Color textSecondary = Color(0xFF6B7280);
  static const Color accent = Color(0xFF2F6BFF);

  static ThemeData light() {
    final ColorScheme scheme = ColorScheme.fromSeed(
      seedColor: accent,
      brightness: Brightness.light,
    );
    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      // Web 预览用打包的黑体显示中文；iOS 用系统字体。
      fontFamily: kIsWeb ? 'PreviewCJK' : null,
      scaffoldBackgroundColor: background,
      appBarTheme: const AppBarTheme(
        backgroundColor: surface,
        foregroundColor: textPrimary,
        elevation: 0,
        scrolledUnderElevation: 0.5,
        centerTitle: false,
      ),
      cardTheme: CardThemeData(
        color: surface,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: const BorderSide(color: border),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: surface,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 14,
          vertical: 10,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: accent, width: 1.4),
        ),
      ),
      dividerTheme: const DividerThemeData(
        color: border,
        space: 1,
        thickness: 1,
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      ),
    );
  }

  /// 科目封面色（按科目名取固定颜色，保证视觉稳定）。
  static Color subjectColor(String subject) {
    return switch (subject) {
      '语文' => const Color(0xFFE5484D),
      '数学' => const Color(0xFF2F6BFF),
      '英语' => const Color(0xFF12A594),
      '物理' => const Color(0xFF8E4EC6),
      '化学' => const Color(0xFFF76B15),
      '生物' || '生物学' => const Color(0xFF46A758),
      '历史' => const Color(0xFFB08A3E),
      '地理' || '地理图册' => const Color(0xFF0090B8),
      '政治' || '思想政治' || '道德与法治' => const Color(0xFFD6409F),
      '科学' => const Color(0xFF4F46E5),
      '音乐' => const Color(0xFFE05297),
      '美术' => const Color(0xFF9B59B6),
      '体育与健康' => const Color(0xFF00A35C),
      '信息技术' => const Color(0xFF0E7490),
      '通用技术' => const Color(0xFF64748B),
      '艺术' => const Color(0xFFD97706),
      _ => const Color(0xFF6B7280),
    };
  }
}
