import 'package:material_ui/material_ui.dart';

import 'data/catalog_repository.dart';
import 'features/library/library_screen.dart';
import 'features/pad/app_shell.dart';
import 'services/annotation_store.dart';
import 'theme/app_theme.dart';

/// 应用入口 Widget。
class K12ReaderApp extends StatelessWidget {
  const K12ReaderApp({super.key, required this.store});

  final AnnotationStore store;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '教材库',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light(),
      // AppShell 叠在所有页面之上：全局墨迹 + 草稿纸。
      builder: (BuildContext context, Widget? child) =>
          AppShell(store: store, child: child ?? const SizedBox.shrink()),
      home: LibraryScreen(repository: const CatalogRepository(), store: store),
    );
  }
}
