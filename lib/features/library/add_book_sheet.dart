import 'package:material_ui/material_ui.dart';

import '../../data/catalog_repository.dart';
import '../../models/book.dart';
import '../../services/book_store.dart';
import '../../theme/app_theme.dart';

/// 「添加教材」面板：
/// - 「GitHub 试卷」：直接列出 GitHub 开源教材库（ChinaTextbook）里的试卷，
///   点一条就开始下载，存进本机教材库的「试卷」里；
/// - 「手动粘贴直链」：粘一个 PDF 直链下载进来（兜底，想加别的版本时用）。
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
  static const CatalogRepository _catalog = CatalogRepository();

  final TextEditingController _urlController = TextEditingController();
  final TextEditingController _titleController = TextEditingController();

  /// true = 正在看「GitHub 试卷」列表；false = 手动粘贴直链。
  bool _githubTab = true;

  List<Book> _githubExams = const <Book>[];
  bool _loadingExams = true;

  /// 已经下载到本机的书 id。
  Set<String> _downloaded = <String>{};

  /// 正在下载的 GitHub 试卷 id。
  String? _downloadingId;
  double _downloadProgress = 0;

  Stage _stage = Stage.primary;
  int _grade = 3;
  String _subject = '英语';
  String _edition = '人教版';

  bool _busy = false;
  double _progress = 0;
  String? _error;
  bool _titleEdited = false;

  @override
  void initState() {
    super.initState();
    _loadGithubExams();
  }

  @override
  void dispose() {
    _urlController.dispose();
    _titleController.dispose();
    super.dispose();
  }

  bool get _anyBusy => _busy || _downloadingId != null;

  /// 从资源清单里挑出挂在 GitHub 上的试卷（ChinaTextbook）。
  Future<void> _loadGithubExams() async {
    try {
      final List<Book> books = await _catalog.loadBooks();
      final List<Map<String, Object?>> index = await BookStore.instance
          .loadIndex();
      final Set<String> downloaded = <String>{
        for (final Map<String, Object?> e in index)
          if (e['id'] is String &&
              e['localPath'] is String &&
              BookStore.instance.exists(e['localPath']! as String))
            e['id']! as String,
      };
      if (!mounted) {
        return;
      }
      setState(() {
        _githubExams = books
            .where(
              (Book b) =>
                  b.type == ResourceType.exam &&
                  !b.bundled &&
                  (b.remoteUrl?.isNotEmpty ?? false),
            )
            .toList(growable: false);
        _downloaded = downloaded;
        _loadingExams = false;
      });
    } catch (_) {
      if (mounted) {
        setState(() => _loadingExams = false);
      }
    }
  }

  /// 点一条 GitHub 试卷：直接开始下载，下完自动加进教材库。
  Future<void> _downloadExam(Book book) async {
    if (_anyBusy) {
      return;
    }
    if (_downloaded.contains(book.id)) {
      // 已经下过了，直接返回，书库里本来就是这本。
      Navigator.of(context).pop(book);
      return;
    }
    setState(() {
      _downloadingId = book.id;
      _downloadProgress = 0;
      _error = null;
    });
    try {
      final Map<String, Object?> entry = await BookStore.instance.download(
        id: book.id,
        url: book.remoteUrl!,
        meta: <String, Object?>{
          'title': book.title,
          'stage': book.stage.name,
          'grade': book.grade,
          'edition': book.edition,
          'subject': book.subject,
          'type': book.type.name,
          'volume': book.volume,
          'note': book.note,
        },
        onProgress: (double value) {
          if (mounted) {
            setState(() => _downloadProgress = value);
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
          _downloadingId = null;
          _downloadProgress = 0;
          _error = '「${book.title}」下载失败：$e';
        });
      }
    }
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
    if (_anyBusy) {
      return;
    }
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
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.86,
      ),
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
            const SizedBox(height: 8),
            Row(
              children: <Widget>[
                Expanded(
                  child: _tab(
                    'GitHub 试卷',
                    icon: Icons.assignment_outlined,
                    selected: _githubTab,
                    onTap: () => setState(() {
                      _githubTab = true;
                      _error = null;
                    }),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _tab(
                    '手动粘贴直链',
                    icon: Icons.link,
                    selected: !_githubTab,
                    onTap: () => setState(() {
                      _githubTab = false;
                      _error = null;
                    }),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            if (_githubTab) ..._buildGithubTab() else ..._buildManualTab(),
          ],
        ),
      ),
    );
  }

  List<Widget> _buildGithubTab() {
    return <Widget>[
      const Text(
        '来自 GitHub 开源教材库（ChinaTextbook）的初中数学试卷，点一条就直接下载，存进本机教材库的「试卷」里，下次打开不用再下。',
        style: TextStyle(
          fontSize: 12,
          height: 1.6,
          color: AppTheme.textSecondary,
        ),
      ),
      const SizedBox(height: 12),
      if (_loadingExams)
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 24),
          child: Center(
            child: SizedBox(
              width: 22,
              height: 22,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          ),
        )
      else if (_githubExams.isEmpty)
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 20),
          child: Text(
            '暂时没有可下载的试卷。',
            style: TextStyle(fontSize: 13, color: AppTheme.textSecondary),
          ),
        )
      else
        for (final Book b in _githubExams) ...<Widget>[
          _examRow(b),
          const SizedBox(height: 8),
        ],
      if (_error != null && _githubTab) ...<Widget>[
        const SizedBox(height: 4),
        Text(
          _error!,
          style: const TextStyle(fontSize: 12, color: Colors.redAccent),
        ),
      ],
    ];
  }

  Widget _examRow(Book book) {
    final bool active = _downloadingId == book.id;
    final bool done = _downloaded.contains(book.id);
    final List<String> parts = <String>[
      book.gradeLabel,
      if (book.edition != '其他') book.edition,
      ?book.sizeLabel,
    ];
    return Material(
      color: AppTheme.background,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: _anyBusy ? null : () => _downloadExam(book),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Row(
                children: <Widget>[
                  const Icon(
                    Icons.picture_as_pdf_outlined,
                    size: 20,
                    color: AppTheme.textSecondary,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          book.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: AppTheme.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          parts.join(' · '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 12,
                            color: AppTheme.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (active)
                    Text(
                      _downloadProgress > 0
                          ? '${(_downloadProgress * 100).toStringAsFixed(0)}%'
                          : '连接中',
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppTheme.accent,
                        fontWeight: FontWeight.w600,
                      ),
                    )
                  else if (done)
                    const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Icon(
                          Icons.check_circle_outline,
                          size: 16,
                          color: AppTheme.accent,
                        ),
                        SizedBox(width: 4),
                        Text(
                          '已下载',
                          style: TextStyle(
                            fontSize: 12,
                            color: AppTheme.accent,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    )
                  else
                    const Icon(
                      Icons.cloud_download_outlined,
                      size: 20,
                      color: AppTheme.accent,
                    ),
                ],
              ),
              if (active) ...<Widget>[
                const SizedBox(height: 8),
                ClipRRect(
                  borderRadius: BorderRadius.circular(3),
                  child: LinearProgressIndicator(
                    value: _downloadProgress > 0 ? _downloadProgress : null,
                    minHeight: 4,
                    backgroundColor: AppTheme.surface,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _buildManualTab() {
    return <Widget>[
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
        enabled: !_anyBusy,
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
        enabled: !_anyBusy,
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
          for (final String e in <String>['人教版', '外研版', '其他']) ...<Widget>[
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
    ];
  }

  Widget _tab(
    String text, {
    required IconData icon,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return Material(
      color: selected ? AppTheme.accent : AppTheme.background,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 9),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              Icon(
                icon,
                size: 16,
                color: selected ? Colors.white : AppTheme.textSecondary,
              ),
              const SizedBox(width: 6),
              Text(
                text,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                  color: selected ? Colors.white : AppTheme.textPrimary,
                ),
              ),
            ],
          ),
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