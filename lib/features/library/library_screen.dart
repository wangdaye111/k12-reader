import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/catalog_repository.dart';
import '../../models/book.dart';
import '../../services/annotation_store.dart';
import '../../services/app_updater.dart';
import '../../services/book_store.dart';
import '../../services/material_library.dart';
import '../../theme/app_theme.dart';
import '../reader/reader_screen.dart';
import 'add_book_sheet.dart';
import 'import_sheet.dart';

/// 教材库首页：学段 / 年级 / 版本 / 科目 / 类型多级筛选 + 关键词搜索。
class LibraryScreen extends StatefulWidget {
  const LibraryScreen({
    super.key,
    required this.repository,
    required this.store,
  });

  final CatalogRepository repository;
  final AnnotationStore store;

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  List<Book> _books = const <Book>[];
  List<Book> _imported = const <Book>[];
  bool _loading = true;
  String? _error;

  /// true = 正在看「我的材料」分区。
  bool _materialsOnly = false;

  final MaterialLibrary _materials = MaterialLibrary();

  Stage? _stage;
  int? _grade;

  /// 小学英语按册次再细分：上册 = A，下册 = B（3A / 3B / 4A …）。
  String? _volume;
  String? _edition;
  String? _subject;
  ResourceType? _type;
  String _keyword = '';

  final TextEditingController _searchController = TextEditingController();

  bool _checkingUpdate = false;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final List<Book> books = await widget.repository.loadBooks();
      final List<Book> local = await _loadLocalBooks();
      final List<Book> imported = await _materials.loadMaterials();
      final Map<String, Book> localById = <String, Book>{
        for (final Book b in local) b.id: b,
      };
      final Set<String> catalogIds = books.map((Book b) => b.id).toSet();
      if (!mounted) {
        return;
      }
      setState(() {
        // 已下载到本机的书，把本地路径接回目录条目上。
        _books = <Book>[
          for (final Book b in books)
            if (localById[b.id]?.localPath != null)
              b.withLocalPath(localById[b.id]!.localPath!)
            else
              b,
          ...local.where((Book b) => !catalogIds.contains(b.id)),
        ];
        _imported = imported;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) {
        return;
      }
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  Future<void> _reloadMaterials() async {
    final List<Book> imported = await _materials.loadMaterials();
    if (!mounted) {
      return;
    }
    setState(() => _imported = imported);
  }

  /// 本机教材库里下载过的书；文件被删掉的条目顺手剔掉。
  Future<List<Book>> _loadLocalBooks() async {
    final List<Map<String, Object?>> index = await BookStore.instance
        .loadIndex();
    return index
        .where((Map<String, Object?> e) {
          final String? path = e['localPath'] as String?;
          return path != null && BookStore.instance.exists(path);
        })
        .map(Book.fromLocalJson)
        .toList(growable: false);
  }

  Future<void> _addBook() async {
    final Book? created = await showAddBookSheet(context);
    if (created == null || !mounted) {
      return;
    }
    await _load();
    if (!mounted) {
      return;
    }
    setState(() {
      _materialsOnly = false;
      _edition = null;
      _subject = null;
      _type = null;
      _grade = null;
      _stage = null;
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('「${created.title}」已加入教材库'),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Future<void> _deleteLocalBook(Book book) async {
    final bool? ok = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('从教材库移除'),
        content: Text('「${book.title}」会从本机删掉，需要时可以重新下载。'),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('移除'),
          ),
        ],
      ),
    );
    if (ok != true) {
      return;
    }
    await BookStore.instance.delete(book.id);
    if (!mounted) {
      return;
    }
    await _load();
  }

  Future<void> _importPhotos() async {
    final List<Book>? created = await showImportSheet(context, _materials);
    if (created == null || created.isEmpty || !mounted) {
      return;
    }
    await _reloadMaterials();
    if (!mounted) {
      return;
    }
    setState(() => _materialsOnly = true);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('已导入 ${created.length} 份材料'),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Future<void> _openBook(Book book) async {
    if (book.needsDownload) {
      final bool? done = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (BuildContext context) => _DownloadDialog(book: book),
      );
      if (done != true || !mounted) {
        return;
      }
      await _load();
      if (!mounted) {
        return;
      }
      final int index = _books.indexWhere((Book b) => b.id == book.id);
      if (index < 0) {
        return;
      }
      book = _books[index];
    }
    if (!mounted) {
      return;
    }
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ReaderScreen(book: book, store: widget.store),
      ),
    );
  }

  Future<void> _deleteMaterial(Book book) async {
    final bool? ok = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('删除这份材料'),
        content: Text('「${book.title}」及其上的手写批注都会被删除。'),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok != true) {
      return;
    }
    await _materials.delete(book);
    await _reloadMaterials();
  }

  /// 当前学段下可选的年级（按教材实际存在的年级展示）。
  List<int> get _grades {
    final Set<int> set = _books
        .where((Book b) => _stage == null || b.stage == _stage)
        .map((Book b) => b.grade)
        .toSet();
    final List<int> list = set.toList()..sort();
    return list;
  }

  /// 小学英语（三～六年级）把上册 / 下册拆成 3A / 3B 这类选项展示。
  bool get _gradeABMode =>
      _subject == '英语' && (_stage == null || _stage == Stage.primary);

  List<(int, String)> get _englishGradeVolumes {
    if (!_gradeABMode) {
      return const <(int, String)>[];
    }
    final Set<(int, String)> set = <(int, String)>{};
    for (final Book b in _books) {
      if (b.stage == Stage.primary &&
          b.subject == '英语' &&
          b.grade >= 1 &&
          b.grade <= 6 &&
          (b.volume == '上册' || b.volume == '下册')) {
        set.add((b.grade, b.volume!));
      }
    }
    final List<(int, String)> list = set.toList();
    list.sort(((int, String) a, (int, String) b) {
      final int c = a.$1.compareTo(b.$1);
      if (c != 0) {
        return c;
      }
      return (a.$2 == '上册' ? 0 : 1).compareTo(b.$2 == '上册' ? 0 : 1);
    });
    return list;
  }

  /// 版本 chip 的固定顺序：先排常用的这几家，其余按目录里实际有的接在后面。
  static const List<String> _kEditionOrder = <String>[
    '人教版',
    '人教精通版',
    '外研版',
    '北师大版',
    '沪教版',
    '沪外教版',
    '译林版',
    '冀教版',
    '重庆大学版',
    '川教版',
    '教科版',
    '湘少版',
    '科普版',
    '接力版',
    '陕旅版',
    '鲁教湘教版',
    '北京版',
  ];

  /// 把目录里的原始版本名归一到 chip 上显示的名字。
  ///
  /// 源目录叫「外研社版」，这里统一显示成「外研版」；人教社的 A/B 两个版本
  /// 在筛选里都算「人教版」，免得同一条线拆成三个按钮。
  static String _editionLabel(String raw) {
    if (raw.startsWith('外研')) {
      return '外研版';
    }
    if (raw.startsWith('人教版')) {
      return '人教版';
    }
    return raw;
  }

  /// 版本 chip 的取数：默认只看学段（版本排在科目上面，不能反过来依赖科目）。
  /// 传了 [subject] 就再按科目收窄，用来校验「换科目后这个版本还成不成立」。
  List<String> _editionList({String? subject}) {
    final Set<String> set = _books
        .where(
          (Book b) =>
              (_stage == null || b.stage == _stage) &&
              // 没选科目时只取数学 / 英语的版本，免得把美术、音乐的版本也铺出来。
              (subject != null
                  ? b.subject == subject
                  : _kSubjects.contains(b.subject)),
        )
        .map((Book b) => _editionLabel(b.edition))
        .toSet();
    final List<String> known = _kEditionOrder
        .where(set.contains)
        .toList(growable: false);
    final List<String> rest =
        set.where((String e) => !_kEditionOrder.contains(e)).toList()..sort();
    return <String>[...known, ...rest];
  }

  List<String> get _editions => _editionList();

  /// 科目筛选只保留这两科：教材库里其余科目（美术、音乐、信息技术等）不上筛选条。
  static const List<String> _kSubjects = <String>['数学', '英语'];

  List<String> get _subjects => _kSubjects;

  List<Book> get _filtered {
    final String kw = _keyword.trim().toLowerCase();
    return _books
        .where((Book b) {
          if (_stage != null && b.stage != _stage) {
            return false;
          }
          if (_grade != null && b.grade != _grade) {
            return false;
          }
          if (_volume != null && b.volume != _volume) {
            return false;
          }
          if (_edition != null && _editionLabel(b.edition) != _edition) {
            return false;
          }
          if (_subject != null && b.subject != _subject) {
            return false;
          }
          if (_type != null && b.type != _type) {
            return false;
          }
          if (kw.isNotEmpty && !b.searchText.toLowerCase().contains(kw)) {
            return false;
          }
          return true;
        })
        .toList(growable: false);
  }

  void _resetFilters() {
    setState(() {
      _stage = null;
      _grade = null;
      _volume = null;
      _edition = null;
      _subject = null;
      _type = null;
      _keyword = '';
      _searchController.clear();
    });
  }

  bool get _hasFilter =>
      _stage != null ||
      _grade != null ||
      _volume != null ||
      _edition != null ||
      _subject != null ||
      _type != null ||
      _keyword.trim().isNotEmpty;

  String _gradeName(int grade) {
    for (final Book b in _books) {
      if (b.grade == grade) {
        return b.gradeLabel;
      }
    }
    return '$grade 年级';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            final bool wide = constraints.maxWidth >= 900;
            if (wide) {
              return Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  SizedBox(
                    width: 300,
                    child: DecoratedBox(
                      decoration: const BoxDecoration(
                        color: AppTheme.surface,
                        border: Border(
                          right: BorderSide(color: AppTheme.border),
                        ),
                      ),
                      child: _buildFilterPanel(scroll: true),
                    ),
                  ),
                  Expanded(child: _buildMainArea()),
                ],
              );
            }
            return Column(
              children: <Widget>[
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 250),
                  child: DecoratedBox(
                    decoration: const BoxDecoration(
                      color: AppTheme.surface,
                      border: Border(
                        bottom: BorderSide(color: AppTheme.border),
                      ),
                    ),
                    child: _buildFilterPanel(scroll: true),
                  ),
                ),
                Expanded(child: _buildMainArea()),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildMainArea() {
    final bool materials = _materialsOnly;
    final List<Book> books = materials ? _imported : _filtered;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 10),
          child: Row(
            children: <Widget>[
              Text(
                materials ? '我的材料' : '教材库',
                style: const TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.w700,
                  color: AppTheme.textPrimary,
                ),
              ),
              const SizedBox(width: 12),
              Text(
                materials ? '共 ${books.length} 份' : '共 ${books.length} 本',
                style: const TextStyle(
                  fontSize: 13,
                  color: AppTheme.textSecondary,
                ),
              ),
              const Spacer(),
              if (!materials && _hasFilter)
                TextButton.icon(
                  onPressed: _resetFilters,
                  icon: const Icon(Icons.filter_alt_off_outlined, size: 18),
                  label: const Text('清空筛选'),
                ),
              const SizedBox(width: 6),
              if (!materials)
                OutlinedButton.icon(
                  onPressed: _addBook,
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    foregroundColor: AppTheme.textPrimary,
                    side: const BorderSide(color: AppTheme.border),
                  ),
                  icon: const Icon(Icons.cloud_download_outlined, size: 18),
                  label: const Text('添加教材'),
                ),
              const SizedBox(width: 8),
              FilledButton.icon(
                onPressed: _importPhotos,
                style: FilledButton.styleFrom(
                  backgroundColor: AppTheme.accent,
                  visualDensity: VisualDensity.compact,
                ),
                icon: const Icon(Icons.add_photo_alternate_outlined, size: 18),
                label: const Text('导入照片'),
              ),
            ],
          ),
        ),
        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : _error != null
              ? _ErrorView(message: _error!, onRetry: _load)
              : books.isEmpty
              ? _EmptyView(
                  text: materials
                      ? '还没有导入的照片\n点右上角「导入照片」，拍试卷或从相册选'
                      : '没有符合条件的资源',
                )
              : GridView.builder(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
                  gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: 210,
                    mainAxisSpacing: 16,
                    crossAxisSpacing: 16,
                    childAspectRatio: 0.60,
                  ),
                  itemCount: books.length,
                  itemBuilder: (BuildContext context, int index) {
                    final Book book = books[index];
                    if (materials) {
                      return _MaterialCard(
                        book: book,
                        loadCover: () => _materials.readPage(book, 1),
                        onTap: () => _openBook(book),
                        onDelete: () => _deleteMaterial(book),
                      );
                    }
                    return _BookCard(
                      book: book,
                      onTap: () => _openBook(book),
                      onDelete: book.isLocal
                          ? () => _deleteLocalBook(book)
                          : null,
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _buildFilterPanel({required bool scroll}) {
    final Widget content = Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          TextField(
            controller: _searchController,
            onChanged: (String value) => setState(() => _keyword = value),
            decoration: const InputDecoration(
              hintText: '搜索书名 / 科目 / 版本',
              prefixIcon: Icon(Icons.search, size: 20),
              isDense: true,
            ),
          ),
          const SizedBox(height: 14),
          Row(
            children: <Widget>[
              Expanded(
                child: _Segment(
                  label: '教材库',
                  count: _books.length,
                  selected: !_materialsOnly,
                  onTap: () => setState(() => _materialsOnly = false),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _Segment(
                  label: '我的材料',
                  count: _imported.length,
                  selected: _materialsOnly,
                  onTap: () => setState(() => _materialsOnly = true),
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),
          if (!_materialsOnly) ...<Widget>[
            _groupTitle('学段'),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                _Chip(
                  label: '全部',
                  selected: _stage == null,
                  onTap: () => setState(() {
                    _stage = null;
                    _grade = null;
                    _volume = null;
                  }),
                ),
                for (final Stage s in Stage.values)
                  _Chip(
                    label: s.label,
                    selected: _stage == s,
                    onTap: () => setState(() {
                      _stage = s;
                      _grade = null;
                      _volume = null;
                      _subject = null;
                      _edition = null;
                    }),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            // 顺序：学段 → 版本 → 科目 → 年级 → 类型（先定版本，再挑科目和年级）。
            _groupTitle('版本'),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                _Chip(
                  label: '全部',
                  selected: _edition == null,
                  onTap: () => setState(() => _edition = null),
                ),
                for (final String e in _editions)
                  _Chip(
                    label: e,
                    selected: _edition == e,
                    onTap: () => setState(() {
                      _edition = e;
                      // 版本和科目是交叉的：挑中的版本这科没有，就顺手把科目让开。
                      if (_subject != null &&
                          !_editionList(subject: _subject!).contains(e)) {
                        _subject = null;
                      }
                    }),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            _groupTitle('科目'),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                _Chip(
                  label: '全部',
                  selected: _subject == null,
                  onTap: () => setState(() {
                    _subject = null;
                    _volume = null;
                    if (_edition != null && !_editions.contains(_edition)) {
                      _edition = null;
                    }
                  }),
                ),
                for (final String s in _subjects)
                  _Chip(
                    label: s,
                    selected: _subject == s,
                    onTap: () => setState(() {
                      if (_subject != s &&
                          s == '英语' &&
                          _grade != null &&
                          _grade! >= 1 &&
                          _grade! <= 6 &&
                          _volume == null) {
                        // 从别的科目切到英语：原来选的是「三年级」，
                        // 英语按 3A / 3B 分册，旧的年级选项不再适用，先清掉。
                        _grade = null;
                      }
                      _subject = s;
                      if (s != '英语') {
                        _volume = null;
                      }
                      // 换科目后如果当前版本这科没有，就退回「全部」，
                      // 不然会看到 0 本还以为是加载失败。
                      if (_edition != null &&
                          !_editionList(subject: s).contains(_edition)) {
                        _edition = null;
                      }
                    }),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            _groupTitle('年级'),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                _Chip(
                  label: '全部',
                  selected: _grade == null,
                  onTap: () => setState(() {
                    _grade = null;
                    _volume = null;
                  }),
                ),
                if (_englishGradeVolumes.isNotEmpty) ...<Widget>[
                  for (final (int g, String vol) in _englishGradeVolumes)
                    _Chip(
                      label: '$g${vol == '上册' ? 'A' : 'B'}',
                      selected: _grade == g && _volume == vol,
                      onTap: () => setState(() {
                        _grade = g;
                        _volume = vol;
                      }),
                    ),
                  if (_stage == null)
                    for (final int g in _grades.where((int g) => g > 6))
                      _Chip(
                        label: _gradeName(g),
                        selected: _grade == g && _volume == null,
                        onTap: () => setState(() {
                          _grade = g;
                          _volume = null;
                        }),
                      ),
                ] else
                  for (final int g in _grades)
                    _Chip(
                      label: _gradeName(g),
                      selected: _grade == g,
                      onTap: () => setState(() {
                        _grade = g;
                        _volume = null;
                      }),
                    ),
              ],
            ),
            const SizedBox(height: 16),
            _groupTitle('类型'),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                _Chip(
                  label: '全部',
                  selected: _type == null,
                  onTap: () => setState(() => _type = null),
                ),
                for (final ResourceType t in ResourceType.values)
                  _Chip(
                    label: t.label,
                    selected: _type == t,
                    onTap: () => setState(() => _type = t),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 20),
          Container(height: 1, color: AppTheme.border),
          const SizedBox(height: 14),
          _buildUpdateEntry(),
        ],
      ),
    );
    if (!scroll) {
      return content;
    }
    return SingleChildScrollView(child: content);
  }

  Widget _buildUpdateEntry() {
    return SizedBox(
      width: double.infinity,
      child: OutlinedButton.icon(
        onPressed: _checkingUpdate ? null : _checkUpdate,
        style: OutlinedButton.styleFrom(
          visualDensity: VisualDensity.compact,
          foregroundColor: AppTheme.textSecondary,
          side: const BorderSide(color: AppTheme.border),
          alignment: Alignment.centerLeft,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        ),
        icon: _checkingUpdate
            ? const SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(Icons.system_update_alt, size: 16),
        label: Text(
          _checkingUpdate ? '正在检查更新…' : '检查更新  ·  v$kAppVersion',
          style: const TextStyle(fontSize: 12),
        ),
      ),
    );
  }

  Future<void> _checkUpdate() async {
    if (_checkingUpdate) {
      return;
    }
    setState(() => _checkingUpdate = true);
    try {
      AppUpdateInfo info;
      try {
        info = await AppUpdater.fetchLatest();
      } catch (e) {
        if (!mounted) {
          return;
        }
        await showDialog<void>(
          context: context,
          builder: (BuildContext context) => AlertDialog(
            title: const Text('检查更新失败'),
            content: Text('连不上更新服务器，请检查网络后再试。\n$e'),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('知道了'),
              ),
            ],
          ),
        );
        return;
      }
      if (!mounted) {
        return;
      }
      if (!AppUpdater.isNewer(info)) {
        await showDialog<void>(
          context: context,
          builder: (BuildContext context) => AlertDialog(
            title: const Text('已是最新版本'),
            content: Text('当前版本 v$kAppVersion（build $kAppBuild），没有可用的更新。'),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('好的'),
              ),
            ],
          ),
        );
        return;
      }
      final String notes = info.notes.trim();
      final bool? go = await showDialog<bool>(
        context: context,
        builder: (BuildContext context) => AlertDialog(
          title: Text('发现新版本 v${info.version}'),
          content: Text(
            '${notes.isEmpty ? '更新内容：细节优化与修复。' : notes}\n\n'
            '大小约 ${info.sizeMb.toStringAsFixed(0)} MB。\n'
            '点击「立即更新」会交给 TrollStore 下载并覆盖安装，教材、笔记和批注都会保留。',
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('稍后'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              style: FilledButton.styleFrom(backgroundColor: AppTheme.accent),
              child: const Text('立即更新'),
            ),
          ],
        ),
      );
      if (go != true) {
        return;
      }
      final String downloadUrl = await AppUpdater.pickIpaUrl(info);
      final bool ok = await AppUpdater.installIpa(downloadUrl);
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            ok
                ? '已交给 TrollStore 下载安装，完成后会弹出安装确认，数据会保留。'
                : '没能唤起 TrollStore：请到 TrollStore 设置里打开「URL Scheme Enabled」后重试。',
          ),
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _checkingUpdate = false);
      }
    }
  }

  Widget _groupTitle(String text) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Text(
      text,
      style: const TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w600,
        color: AppTheme.textSecondary,
        letterSpacing: 0.5,
      ),
    ),
  );
}

/// 顶部两段式切换：教材库 / 我的材料。
class _Segment extends StatelessWidget {
  const _Segment({
    required this.label,
    required this.count,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final int count;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected ? AppTheme.accent : AppTheme.background,
      borderRadius: BorderRadius.circular(11),
      child: InkWell(
        borderRadius: BorderRadius.circular(11),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: selected ? Colors.white : AppTheme.textPrimary,
                  ),
                ),
              ),
              const SizedBox(width: 5),
              Text(
                '$count',
                style: TextStyle(
                  fontSize: 11,
                  color: selected
                      ? Colors.white.withValues(alpha: 0.85)
                      : AppTheme.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 导入的照片材料卡片：封面就是第一张照片。
class _MaterialCard extends StatelessWidget {
  const _MaterialCard({
    required this.book,
    required this.loadCover,
    required this.onTap,
    required this.onDelete,
  });

  final Book book;
  final Future<Uint8List?> Function() loadCover;
  final VoidCallback onTap;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppTheme.surface,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        onLongPress: onDelete,
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: AppTheme.border),
          ),
          padding: const EdgeInsets.all(10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: Stack(
                    fit: StackFit.expand,
                    children: <Widget>[
                      FutureBuilder<Uint8List?>(
                        future: loadCover(),
                        builder:
                            (
                              BuildContext context,
                              AsyncSnapshot<Uint8List?> snapshot,
                            ) {
                              final Uint8List? bytes = snapshot.data;
                              if (bytes == null) {
                                return const ColoredBox(
                                  color: AppTheme.background,
                                  child: Center(
                                    child: Icon(
                                      Icons.image_outlined,
                                      color: AppTheme.textSecondary,
                                    ),
                                  ),
                                );
                              }
                              return Image.memory(
                                bytes,
                                fit: BoxFit.cover,
                                filterQuality: FilterQuality.low,
                              );
                            },
                      ),
                      Positioned(
                        top: 6,
                        right: 6,
                        child: Material(
                          color: Colors.black.withValues(alpha: 0.45),
                          shape: const CircleBorder(),
                          child: InkWell(
                            customBorder: const CircleBorder(),
                            onTap: onDelete,
                            child: const Padding(
                              padding: EdgeInsets.all(5),
                              child: Icon(
                                Icons.delete_outline,
                                size: 15,
                                color: Colors.white,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 10),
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
              const SizedBox(height: 4),
              Text(
                book.subtitle,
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
      ),
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected ? AppTheme.accent : AppTheme.background,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          child: Text(
            label,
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

class _BookCard extends StatelessWidget {
  const _BookCard({required this.book, required this.onTap, this.onDelete});

  final Book book;
  final VoidCallback onTap;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final Color base = AppTheme.subjectColor(book.subject);
    return Material(
      color: AppTheme.surface,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: AppTheme.border),
          ),
          padding: const EdgeInsets.all(10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: Stack(
                    fit: StackFit.expand,
                    children: <Widget>[
                      // 有封面就用教材第一页的封面图，没有才退回科目色块占位。
                      if (book.cover != null)
                        Image.asset(
                          book.cover!,
                          fit: BoxFit.cover,
                          alignment: Alignment.topCenter,
                          errorBuilder: (
                            BuildContext _,
                            Object _,
                            StackTrace? _,
                          ) => _placeholderCover(base),
                        )
                      else
                        _placeholderCover(base),
                      if (book.cover != null) ...<Widget>[
                        // 封面颜色杂，顶部压一层淡淡的暗色让角标看得清。
                        Positioned(
                          top: 0,
                          left: 0,
                          right: 0,
                          height: 34,
                          child: IgnorePointer(
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topCenter,
                                  end: Alignment.bottomCenter,
                                  colors: <Color>[
                                    Colors.black.withValues(alpha: 0.34),
                                    Colors.black.withValues(alpha: 0),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                      Positioned(
                        top: 8,
                        left: 8,
                        child: Row(
                          children: <Widget>[
                            if (book.needsDownload)
                              _tag('待下载', Icons.cloud_download_outlined),
                            if (!book.needsDownload && book.note != null)
                              _tag(book.note!, Icons.new_releases_outlined),
                            if (book.isLocal &&
                                book.remoteUrl != null &&
                                book.note == null)
                              _tag('已下载', Icons.check_circle_outline),
                            if (book.isLocal && book.remoteUrl == null)
                              _tag('本地', Icons.smartphone),
                            if (book.placeholder) _tag('待接入', Icons.schedule),
                          ],
                        ),
                      ),
                      Positioned(
                        top: 8,
                        right: 8,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.34),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            book.type.label,
                            style: const TextStyle(
                              fontSize: 11,
                              color: Colors.white,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                      if (book.cover != null)
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: 0,
                          height: 32,
                          child: IgnorePointer(
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.bottomCenter,
                                  end: Alignment.topCenter,
                                  colors: <Color>[
                                    Colors.black.withValues(alpha: 0.42),
                                    Colors.black.withValues(alpha: 0),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      Positioned(
                        left: 8,
                        bottom: 8,
                        right: 8,
                        child: Row(
                          children: <Widget>[
                            if (book.volume != null)
                              Text(
                                book.volume!,
                                style: TextStyle(
                                  fontSize: 11,
                                  color: Colors.white.withValues(alpha: 0.9),
                                ),
                              ),
                            const Spacer(),
                            if (onDelete != null)
                              Material(
                                color: Colors.black.withValues(alpha: 0.28),
                                shape: const CircleBorder(),
                                child: InkWell(
                                  customBorder: const CircleBorder(),
                                  onTap: onDelete,
                                  child: const Padding(
                                    padding: EdgeInsets.all(4),
                                    child: Icon(
                                      Icons.delete_outline,
                                      size: 13,
                                      color: Colors.white,
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 10),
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
              const SizedBox(height: 4),
              Text(
                book.subtitle,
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
      ),
    );
  }

  /// 没有封面图时用的占位封皮：科目色块 + 科目名。
  Widget _placeholderCover(Color base) {
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[base, Color.lerp(base, Colors.black, 0.28)!],
        ),
      ),
      child: Center(
        child: Text(
          book.subject,
          style: const TextStyle(
            fontSize: 34,
            fontWeight: FontWeight.w700,
            color: Colors.white,
          ),
        ),
      ),
    );
  }

  Widget _tag(String text, IconData icon) {
    return Container(
      margin: const EdgeInsets.only(right: 4),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.34),
        borderRadius: BorderRadius.circular(7),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(icon, size: 10, color: Colors.white),
          const SizedBox(width: 3),
          Text(
            text,
            style: const TextStyle(
              fontSize: 10,
              color: Colors.white,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _DownloadDialog extends StatefulWidget {
  const _DownloadDialog({required this.book});

  final Book book;

  @override
  State<_DownloadDialog> createState() => _DownloadDialogState();
}

class _DownloadDialogState extends State<_DownloadDialog> {
  double _progress = 0;
  String? _error;

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    setState(() {
      _error = null;
      _progress = 0;
    });
    final Book b = widget.book;
    try {
      await BookStore.instance.download(
        id: b.id,
        url: b.remoteUrl!,
        meta: <String, Object?>{
          'title': b.title,
          'stage': b.stage.name,
          'grade': b.grade,
          'edition': b.edition,
          'subject': b.subject,
          'type': b.type.name,
          'volume': b.volume,
          'note': b.note,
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
      Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) {
        setState(() => _error = '$e');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final bool running = _error == null;
    final String? size = widget.book.sizeLabel;
    return AlertDialog(
      title: Text(widget.book.title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          if (running) ...<Widget>[
            Text(
              _progress > 0
                  ? '正在下载 ${(_progress * 100).toStringAsFixed(0)}%'
                  : '正在连接…',
              style: const TextStyle(fontSize: 13),
            ),
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: _progress > 0 ? _progress : null,
                minHeight: 6,
              ),
            ),
            const SizedBox(height: 10),
            Text(
              '${size ?? ''} 存在本机，下完就一直在了，下次点开直接翻。',
              style: const TextStyle(
                fontSize: 12,
                color: AppTheme.textSecondary,
              ),
            ),
          ] else ...<Widget>[
            Text(
              '下载没成功：$_error',
              style: const TextStyle(fontSize: 13, color: Colors.redAccent),
            ),
            const SizedBox(height: 6),
            const Text(
              '已经自动重试、换镜像了还是不行：检查一下网络，或者这本先跳过，用「添加教材」换个链接。',
              style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
            ),
          ],
        ],
      ),
      actions: <Widget>[
        if (!running) TextButton(onPressed: _start, child: const Text('重试')),
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(running ? '后台继续' : '关闭'),
        ),
      ],
    );
  }
}

class _EmptyView extends StatelessWidget {
  const _EmptyView({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          const Icon(
            Icons.inbox_outlined,
            size: 44,
            color: AppTheme.textSecondary,
          ),
          const SizedBox(height: 10),
          Text(
            text,
            textAlign: TextAlign.center,
            style: const TextStyle(color: AppTheme.textSecondary, height: 1.6),
          ),
        ],
      ),
    );
  }
}

class _ErrorView extends StatelessWidget {
  const _ErrorView({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const Icon(Icons.error_outline, size: 44, color: Colors.redAccent),
            const SizedBox(height: 10),
            Text('加载失败：$message', textAlign: TextAlign.center),
            const SizedBox(height: 12),
            FilledButton(onPressed: onRetry, child: const Text('重试')),
          ],
        ),
      ),
    );
  }
}
