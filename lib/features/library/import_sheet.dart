import 'dart:typed_data';

import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/book.dart';
import '../../services/material_library.dart';
import '../../theme/app_theme.dart';

/// 弹出「导入照片」面板。导入成功返回新建的材料。
Future<List<Book>?> showImportSheet(
  BuildContext context,
  MaterialLibrary library,
) {
  return showModalBottomSheet<List<Book>>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (BuildContext context) => _ImportSheet(library: library),
  );
}

class _ImportSheet extends StatefulWidget {
  const _ImportSheet({required this.library});

  final MaterialLibrary library;

  @override
  State<_ImportSheet> createState() => _ImportSheetState();
}

class _ImportSheetState extends State<_ImportSheet> {
  final List<XFile> _files = <XFile>[];
  final TextEditingController _title = TextEditingController(
    text: defaultMaterialTitle(),
  );

  bool _merge = true;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _title.dispose();
    super.dispose();
  }

  Future<void> _pickGallery() async {
    try {
      final List<XFile> files = await widget.library.pickFromGallery();
      if (!mounted || files.isEmpty) {
        return;
      }
      setState(() {
        _files
          ..clear()
          ..addAll(files);
        _error = null;
      });
    } catch (e) {
      if (mounted) {
        setState(() => _error = '打不开相册：$e');
      }
    }
  }

  Future<void> _takePhoto() async {
    try {
      final XFile? file = await widget.library.takePhoto();
      if (!mounted || file == null) {
        return;
      }
      setState(() {
        _files.add(file);
        _error = null;
      });
    } catch (e) {
      if (mounted) {
        setState(() => _error = '打不开相机：$e');
      }
    }
  }

  Future<void> _submit() async {
    if (_files.isEmpty || _busy) {
      return;
    }
    setState(() => _busy = true);
    try {
      final List<Book> created = await widget.library.saveAsMaterials(
        files: _files,
        title: _title.text.trim().isEmpty
            ? defaultMaterialTitle()
            : _title.text.trim(),
        merge: _merge || _files.length == 1,
      );
      if (!mounted) {
        return;
      }
      Navigator.of(context).pop(created);
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = '保存失败：$e';
        });
      }
    }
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
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Center(
                child: Container(
                  width: 38,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 14),
                  decoration: BoxDecoration(
                    color: AppTheme.border,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              Row(
                children: <Widget>[
                  const Text(
                    '导入照片讲题',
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
              const SizedBox(height: 4),
              if (_files.isEmpty) ...<Widget>[
                _buildPickers(),
                const SizedBox(height: 12),
                const Text(
                  '照片会自动拉正、去掉阴影、转成黑白扫描件，不用再修图。'
                  '拍好或选好后可以改名称，并选择「合成一份」按顺序翻页，或「各自独立」一页一份。',
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.6,
                    color: AppTheme.textSecondary,
                  ),
                ),
              ] else
                _buildPreview(),
              if (_error != null) ...<Widget>[
                const SizedBox(height: 10),
                Text(
                  _error!,
                  style: const TextStyle(fontSize: 12, color: Colors.redAccent),
                ),
              ],
              const SizedBox(height: 16),
              if (_files.isNotEmpty)
                FilledButton(
                  onPressed: _busy ? null : _submit,
                  style: FilledButton.styleFrom(
                    backgroundColor: AppTheme.accent,
                    minimumSize: const Size.fromHeight(48),
                  ),
                  child: Text(_busy ? '正在处理照片…' : '导入'),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPickers() {
    return Row(
      children: <Widget>[
        if (MaterialLibrary.cameraAvailable) ...<Widget>[
          Expanded(
            child: _PickTile(
              icon: Icons.photo_camera_outlined,
              title: '拍照',
              subtitle: '直接打开相机',
              onTap: _takePhoto,
            ),
          ),
          const SizedBox(width: 12),
        ],
        Expanded(
          child: _PickTile(
            icon: Icons.photo_library_outlined,
            title: '相册',
            subtitle: '从相册里选，可多选',
            onTap: _pickGallery,
          ),
        ),
      ],
    );
  }

  Widget _buildPreview() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        SizedBox(
          height: 92,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: _files.length,
            separatorBuilder: (BuildContext _, int _) =>
                const SizedBox(width: 8),
            itemBuilder: (BuildContext context, int i) {
              return ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: SizedBox(
                  width: 74,
                  child: FutureBuilder<Uint8List>(
                    future: _files[i].readAsBytes(),
                    builder:
                        (
                          BuildContext context,
                          AsyncSnapshot<Uint8List> snapshot,
                        ) {
                          final Uint8List? bytes = snapshot.data;
                          if (bytes == null) {
                            return const ColoredBox(
                              color: AppTheme.background,
                              child: Center(
                                child: SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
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
                ),
              );
            },
          ),
        ),
        const SizedBox(height: 6),
        Row(
          children: <Widget>[
            Text(
              '已选 ${_files.length} 张',
              style: const TextStyle(
                fontSize: 12,
                color: AppTheme.textSecondary,
              ),
            ),
            const Spacer(),
            TextButton(
              onPressed: () => setState(() {
                _files.clear();
                _error = null;
              }),
              child: const Text('重选'),
            ),
          ],
        ),
        if (_files.length > 1) ...<Widget>[
          const SizedBox(height: 2),
          Row(
            children: <Widget>[
              Expanded(
                child: _ChoiceTile(
                  label: '合成一份',
                  hint: '按顺序翻页',
                  selected: _merge,
                  onTap: () => setState(() => _merge = true),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _ChoiceTile(
                  label: '各自独立',
                  hint: '一页一份',
                  selected: !_merge,
                  onTap: () => setState(() => _merge = false),
                ),
              ),
            ],
          ),
        ],
        const SizedBox(height: 14),
        TextField(
          controller: _title,
          decoration: const InputDecoration(
            labelText: '名称',
            isDense: true,
            hintText: '例如：期末卷 第 3 页',
          ),
        ),
      ],
    );
  }
}

class _PickTile extends StatelessWidget {
  const _PickTile({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppTheme.background,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: AppTheme.border),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(icon, size: 24, color: AppTheme.accent),
              const SizedBox(height: 6),
              Text(
                title,
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: AppTheme.textPrimary,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                subtitle,
                style: const TextStyle(
                  fontSize: 11,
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

class _ChoiceTile extends StatelessWidget {
  const _ChoiceTile({
    required this.label,
    required this.hint,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final String hint;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected
          ? AppTheme.accent.withValues(alpha: 0.10)
          : AppTheme.background,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: selected ? AppTheme.accent : AppTheme.border,
              width: selected ? 1.6 : 1,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                label,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: selected ? AppTheme.accent : AppTheme.textPrimary,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                hint,
                style: const TextStyle(
                  fontSize: 11,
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
