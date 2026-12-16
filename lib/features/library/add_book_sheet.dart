import 'package:material_ui/material_ui.dart';

import '../../models/book.dart';
import '../../services/book_store.dart';
import '../../theme/app_theme.dart';

/// 「添加教材」面板：粘一个 PDF 直链，下载进自己的教材库。
///
/// 内置的 21 本人教版英语是跟着 App 打包的；以后想加别的版本
/// （外研版、北师大版、别的册次），把网上的 PDF 直链粘进来即可。
Future<Book?> showAddBookSheet(BuildContext context) {
  return showModalBottomSheet<Book>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (BuildContext context) => const _AddBookSheet(),
  );
}

class _AddBookSheet extends StatefulWidget {
  const _AddBookSheet();

  @override
  State<_AddBookSheet> createState() => _AddBookSheetState();
}

class _AddBookSheetState extends State<_AddBookSheet> {
  final TextEditingController _urlController = TextEditingController();
  final TextEditingController _titleController = TextEditingController();

  Stage _stage = Stage.primary;
  int _grade = 3;
  String _subject = '英语';
  String _edition = '人教版';

  bool _busy = false;
  double _progress = 0;
  String? _error;
  bool _titleEdited = false;

  @override
  void dispose() {
    _urlController.dispose();
    _titleController.dispose();
    super.dispose();
  }

  String get _guessName {
    final String title = _titleController.text.trim();
    if (title.isNotEmpty) {
      return title;
    }
    final String url = _urlController.text.trim();
    if (url.isEmpty) {
      return '';
    }
    String name = Uri.tryParse(url)?.pathSegments.lastOrNull ?? '';
    if (name.isEmpty) {
      name = '新教材';
    }
    if (name.toLowerCase().endsWith('.pdf')) {
      name = name.substring(0, name.length - 4);
    }
    return Uri.decodeComponent(name);
  }

  Future<void> _submit() async {
    final String url = _urlController.text.trim();
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      setState(() => _error = '请填一个以 http 开头的 PDF 直链');
      return;
    }
    final String title = _guessName;
    if (title.isEmpty) {
      setState(() => _error = '给这本教材起个名字吧');
      return;
    }
    setState(() {
      _busy = true;
      _progress = 0;
      _error = null;
    });
    final String id = 'local_${DateTime.now().millisecondsSinceEpoch}';
    try {
      final Map<String, Object?> entry = await BookStore.instance.download(
        id: id,
        url: url,
        meta: <String, Object?>{
          'title': title,
          'stage': _stage.name,
          'grade': _grade,
          'subject': _subject,
          'edition': _edition,
          'type': ResourceType.textbook.name,
          'volume': _volumeFor(_grade, title),
        },
        onProgress: (double value) {
          if (mounted) {
            setState(() => _progress = value);
          }
        },
      );
      if (!mounted) {
        return;
      }
      Navigator.of(context).pop(Book.fromLocalJson(entry));
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = '下载失败：$e';
        });
      }
    }
  }

  static String? _volumeFor(int grade, String title) {
    if (title.contains('上')) {
      return '上册';
    }
    if (title.contains('下')) {
      return '下册';
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final double bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    return Container(
      decoration: const BoxDecoration(
        color: AppTheme.surface,
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      padding: EdgeInsets.fromLTRB(20, 10, 20, 20 + bottomInset),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Center(
              child: Container(
                width: 38,
                height: 4,
                margin: const EdgeInsets.only(bottom: 12),
                decoration: BoxDecoration(
                  color: AppTheme.border,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            Row(
              children: <Widget>[
                const Text(
                  '添加教材',
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w600,
                    color: AppTheme.textPrimary,
                  ),
                ),
                const Spacer(),
                IconButton(
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close, size: 20),
                ),
              ],
            ),
            const SizedBox(height: 2),
            const Text(
              '把网上找到的教材 PDF 直链粘进来，下载后存在本机，下次打开就在教材库里，不用再下。',
              style: TextStyle(
                fontSize: 12,
                height: 1.6,
                color: AppTheme.textSecondary,
              ),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _urlController,
              enabled: !_busy,
              keyboardType: TextInputType.url,
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(
                labelText: 'PDF 直链',
                hintText: 'https://…/教材.pdf',
                prefixIcon: Icon(Icons.link, size: 20),
                isDense: true,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _titleController,
              enabled: !_busy,
              onChanged: (_) {
                _titleEdited = true;
                setState(() {});
              },
              decoration: InputDecoration(
                labelText: '教材名称',
                hintText: _titleEdited ? '' : '留空则用链接里的文件名',
                prefixIcon: const Icon(Icons.menu_book_outlined, size: 20),
                isDense: true,
              ),
            ),
            const SizedBox(height: 16),
            Row(
              children: <Widget>[
                _label('学段'),
                const SizedBox(width: 10),
                for (final Stage s in Stage.values) ...<Widget>[
                  _pill(
                    s.label,
                    _stage == s,
                    () => setState(() {
                      _stage = s;
                      _grade = s.gradeRange.$1;
                    }),
                  ),
                  const SizedBox(width: 8),
                ],
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: <Widget>[
                _label('年级'),
                const SizedBox(width: 10),
                Expanded(
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: <Widget>[
                      for (
                        int g = _stage.gradeRange.$1;
                        g <= _stage.gradeRange.$2;
                        g++
                      )
                        _pill(
                          g >= 10 ? '高${g - 9}' : '$g年级',
                          _grade == g,
                          () => setState(() => _grade = g),
                        ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: <Widget>[
                _label('科目'),
                const SizedBox(width: 10),
                for (final String s in <String>['英语', '数学']) ...<Widget>[
                  _pill(s, _subject == s, () => setState(() => _subject = s)),
                  const SizedBox(width: 8),
                ],
                _label('版本'),
                const SizedBox(width: 10),
                for (final String e in <String>[
                  '人教版',
                  '外研版',
                  '其他',
                ]) ...<Widget>[
                  _pill(e, _edition == e, () => setState(() => _edition = e)),
                  const SizedBox(width: 8),
                ],
              ],
            ),
            if (_error != null) ...<Widget>[
              const SizedBox(height: 12),
              Text(
                _error!,
                style: const TextStyle(fontSize: 12, color: Colors.redAccent),
              ),
            ],
            const SizedBox(height: 16),
            if (_busy) ...<Widget>[
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: _progress > 0 ? _progress : null,
                  minHeight: 6,
                  backgroundColor: AppTheme.background,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                _progress > 0
                    ? '正在下载 ${(_progress * 100).toStringAsFixed(0)}%'
                    : '正在下载…',
                style: const TextStyle(
                  fontSize: 12,
                  color: AppTheme.textSecondary,
                ),
              ),
            ] else
              FilledButton(
                onPressed: _submit,
                style: FilledButton.styleFrom(
                  backgroundColor: AppTheme.accent,
                  minimumSize: const Size.fromHeight(46),
                ),
                child: const Text('下载并加入教材库'),
              ),
          ],
        ),
      ),
    );
  }

  Widget _label(String text) => SizedBox(
    width: 34,
    child: Text(
      text,
      style: const TextStyle(fontSize: 13, color: AppTheme.textSecondary),
    ),
  );

  Widget _pill(String text, bool selected, VoidCallback onTap) {
    return Material(
      color: selected ? AppTheme.accent : AppTheme.background,
      borderRadius: BorderRadius.circular(9),
      child: InkWell(
        borderRadius: BorderRadius.circular(9),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: Text(
            text,
            style: TextStyle(
              fontSize: 13,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
              color: selected ? Colors.white : AppTheme.textPrimary,
            ),
          ),
        ),
      ),
    );
  }
}
