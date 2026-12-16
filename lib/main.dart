import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';

import 'app.dart';
import 'services/annotation_store.dart';

Future<void> main() async {
  // pdfrx 需要先初始化（内部会调用 WidgetsFlutterBinding.ensureInitialized）。
  await pdfrxFlutterInitialize();

  final KeyValueBackend backend = await createDefaultBackend();
  final AnnotationStore store = AnnotationStore(backend);

  runApp(K12ReaderApp(store: store));
}
