import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:material_ui/material_ui.dart';

import '../../services/doc_edge_detector.dart';
import '../pad/app_shell.dart';

/// 拍好的一页：临时文件 + 成片风格（true = 黑白扫描件，false = 彩色超清）。
class ScannedPhoto {
  const ScannedPhoto({
    required this.file,
    required this.blackWhite,
    this.quad,
    this.frameAspect,
  });

  final XFile file;
  final bool blackWhite;

  /// 取景时用户手动拖过的四角（归一化坐标），没用过就是 null。
  final List<Offset>? quad;

  /// 取景框宽高比（宽/高），用来判断手动四角能不能直接套到成片上。
  final double? frameAspect;
}

/// 打开全屏「超清文档」相机页。返回拍好的多页；直接退出返回 null。
Future<List<ScannedPhoto>?> openDocScanner(BuildContext context) {
  return Navigator.of(context).push<List<ScannedPhoto>>(
    MaterialPageRoute<List<ScannedPhoto>>(
      fullscreenDialog: true,
      builder: (BuildContext context) => const DocScannerScreen(),
    ),
  );
}

class DocScannerScreen extends StatefulWidget {
  const DocScannerScreen({super.key});

  @override
  State<DocScannerScreen> createState() => _DocScannerScreenState();
}

class _Shot {
  _Shot({
    required this.file,
    required this.blackWhite,
    this.quad,
    this.frameAspect,
  });

  final XFile file;
  final bool blackWhite;
  final List<Offset>? quad;
  final double? frameAspect;
  Uint8List? thumb;
}

class _DocScannerScreenState extends State<DocScannerScreen> {
  static const Color _yellow = Color(0xFFFFD426);

  CameraController? _controller;
  CameraDescription? _cameraTarget;
  String? _cameraError;
  bool _torchOn = false;
  bool _blackWhite = false;
  bool _liveDetect = true;
  bool _autoCapture = false;
  bool _capturing = false;
  bool _flash = false;
  String? _error;

  List<Offset>? _quad;
  int? _dragCorner;
  bool _quadEdited = false;
  bool _analyzePending = false;
  double _frameAspect = 0.75;
  DateTime? _manualLockUntil;
  List<Offset>? _stableQuad;
  DateTime? _stableSince;
  DateTime? _lastSeen;
  DateTime? _lastAnalyze;
  DateTime? _lastCapture;

  final List<_Shot> _shots = <_Shot>[];
  AppShellController? _shell;

  @override
  void initState() {
    super.initState();
    _initCamera();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_shell == null) {
      _shell = AppShellScope.maybeOf(context);
      _shell?.scratchButtonVisible.value = false;
    }
  }

  @override
  void dispose() {
    _shell?.scratchButtonVisible.value = true;
    _shell = null;
    final CameraController? ctrl = _controller;
    _controller = null;
    if (ctrl != null) {
      if (ctrl.value.isStreamingImages) {
        ctrl.stopImageStream().catchError((Object _) {});
      }
      ctrl.dispose();
    }
    super.dispose();
  }

  /// 打开常驻的预览/实时找边相机（high 档，iOS 约 720p）。
  ///
  /// iOS 最高分辨率 max 档每帧是 8~12MP 大图，逐帧送回 Dart 做实时找边会爆内存，
  /// 所以预览只用 high 档跑实时找边；真正按快门时再临时切到 max 档拍成片。
  Future<void> _openLiveController(CameraDescription target) async {
    final bool isIOS = defaultTargetPlatform == TargetPlatform.iOS;
    final CameraController ctrl = CameraController(
      target,
      ResolutionPreset.high,
      enableAudio: false,
      // iOS 取景纹理走 BGRA；Android 用 YUV 亮度平面，省流量不闪退。
      imageFormatGroup: isIOS
          ? ImageFormatGroup.bgra8888
          : ImageFormatGroup.yuv420,
    );
    await ctrl.initialize();
    if (!mounted) {
      await ctrl.dispose();
      return;
    }
    _controller = ctrl;
    _liveDetect = true;
    try {
      await ctrl.startImageStream(_onCameraFrame);
    } catch (_) {
      // 个别设备不支持实时预览帧：仍可手动按快门拍照。
      _liveDetect = false;
    }
    if (_torchOn) {
      try {
        await ctrl.setFlashMode(FlashMode.torch);
      } catch (_) {
        // 没有闪光灯的设备忽略即可。
      }
    }
    if (mounted) {
      setState(() {});
    }
  }

  Future<void> _initCamera() async {
    try {
      final List<CameraDescription> cameras = await availableCameras();
      if (cameras.isEmpty) {
        if (mounted) {
          setState(() => _cameraError = '这台设备没有可用的相机');
        }
        return;
      }
      CameraDescription target = cameras.first;
      for (final CameraDescription c in cameras) {
        if (c.lensDirection == CameraLensDirection.back) {
          target = c;
          break;
        }
      }
      _cameraTarget = target;
      await _openLiveController(target);
    } on CameraException catch (e) {
      if (mounted) {
        setState(() => _cameraError = _cameraErrorMessage(e));
      }
    } catch (e) {
      if (mounted) {
        setState(() => _cameraError = '打不开相机：$e');
      }
    }
  }

  String _cameraErrorMessage(CameraException e) {
    if (e.code == 'CameraAccessDenied' ||
        e.code == 'CameraAccessDeniedWithoutPrompt' ||
        e.code == 'CameraAccessRestricted') {
      return '没有相机权限，请到系统设置里打开 K12 Reader 的相机权限。';
    }
    return '打不开相机：${e.description ?? e.code}';
  }

  // ---------------------------------------------------------------------------
  // 实时找纸边
  // ---------------------------------------------------------------------------

  void _onCameraFrame(CameraImage image) {
    if (!mounted || _capturing || _analyzePending) {
      return;
    }
    final DateTime now = DateTime.now();
    if (_lastAnalyze != null &&
        now.difference(_lastAnalyze!).inMilliseconds < 90) {
      return;
    }
    final DateTime? lock = _manualLockUntil;
    if (lock != null && now.isBefore(lock)) {
      return;
    }
    _lastAnalyze = now;
    _analyzePending = true;
    unawaited(_analyzeFrame(image));
  }

  Future<void> _analyzeFrame(CameraImage image) async {
    List<Offset>? raw;
    try {
      raw = await DocEdgeDetector.detect(image);
    } catch (_) {
      raw = null;
    }
    _analyzePending = false;
    if (!mounted || _capturing) {
      return;
    }
    final DateTime done = DateTime.now();
    final DateTime? lock = _manualLockUntil;
    if (lock != null && done.isBefore(lock)) {
      return;
    }
    _applyDetection(raw, done);
  }

  void _applyDetection(List<Offset>? raw, DateTime now) {
    if (raw == null) {
      if (_quad != null &&
          _lastSeen != null &&
          now.difference(_lastSeen!).inMilliseconds > 700) {
        setState(() {
          _quad = null;
          _stableQuad = null;
          _stableSince = null;
          _quadEdited = false;
        });
      }
      return;
    }
    _lastSeen = now;

    // 稳定度：和上一帧原始框比，四个角都没怎么动才算稳住。
    bool stable = false;
    if (_stableQuad != null) {
      double maxDelta = 0;
      for (int i = 0; i < 4; i++) {
        maxDelta = math.max(maxDelta, (_stableQuad![i] - raw[i]).distance);
      }
      stable = maxDelta < 0.025;
    }
    if (!stable) {
      _stableQuad = raw;
      _stableSince = now;
    }

    List<Offset> next = raw;
    final List<Offset>? prev = _quad;
    if (prev != null) {
      double maxJump = 0;
      for (int i = 0; i < 4; i++) {
        maxJump = math.max(maxJump, (prev[i] - raw[i]).distance);
      }
      if (maxJump < 0.20) {
        next = <Offset>[
          for (int i = 0; i < 4; i++) Offset.lerp(prev[i], raw[i], 0.35)!,
        ];
      }
    }
    setState(() {
      _quad = next;
      _quadEdited = false;
    });

    if (_autoCapture &&
        !_capturing &&
        _stableSince != null &&
        now.difference(_stableSince!).inMilliseconds >= 900 &&
        _polyArea(raw) >= 0.14 &&
        (_lastCapture == null ||
            now.difference(_lastCapture!).inMilliseconds > 1700)) {
      _capture();
    }
  }

  // ---------------------------------------------------------------------------
  // 手动拖四角
  // ---------------------------------------------------------------------------

  void _onPanStart(Offset local, Size size) {
    final List<Offset>? q = _quad;
    if (q == null || size.isEmpty) {
      return;
    }
    int best = -1;
    double bestDist = 44;
    for (int i = 0; i < 4; i++) {
      final Offset p = Offset(q[i].dx * size.width, q[i].dy * size.height);
      final double d = (p - local).distance;
      if (d < bestDist) {
        bestDist = d;
        best = i;
      }
    }
    if (best >= 0) {
      _dragCorner = best;
      _manualLockUntil = DateTime.now().add(const Duration(seconds: 4));
    }
  }

  void _onPanUpdate(Offset local, Size size) {
    final int? idx = _dragCorner;
    final List<Offset>? q = _quad;
    if (idx == null || q == null || size.isEmpty) {
      return;
    }
    final Offset n = Offset(
      (local.dx / size.width).clamp(0.0, 1.0),
      (local.dy / size.height).clamp(0.0, 1.0),
    );
    final List<Offset> next = List<Offset>.of(q);
    next[idx] = n;
    _manualLockUntil = DateTime.now().add(const Duration(seconds: 4));
    _stableSince = null;
    _stableQuad = null;
    setState(() {
      _quad = next;
      _quadEdited = true;
    });
  }

  void _onPanEnd() {
    if (_dragCorner != null) {
      _dragCorner = null;
      _manualLockUntil = DateTime.now().add(const Duration(seconds: 3));
    }
  }

  // ---------------------------------------------------------------------------
  // 拍照与完成
  // ---------------------------------------------------------------------------

  Future<void> _capture() async {
    final CameraController? ctrl = _controller;
    if (ctrl == null || !ctrl.value.isInitialized || _capturing) {
      return;
    }
    setState(() {
      _capturing = true;
      _error = null;
    });
    final List<Offset>? manualQuad = _quadEdited ? _quad : null;
    final double frameAspect = _frameAspect;
    try {
      final XFile file = await _takePhoto();
      if (!mounted) {
        return;
      }
      final _Shot shot = _Shot(
        file: file,
        blackWhite: _blackWhite,
        quad: manualQuad,
        frameAspect: frameAspect,
      );
      setState(() {
        _shots.add(shot);
        _capturing = false;
        _flash = true;
        _lastCapture = DateTime.now();
        _quad = null;
        _lastSeen = null;
        _stableQuad = null;
        _stableSince = null;
        _quadEdited = false;
      });
      unawaited(
        file
            .readAsBytes()
            .then((Uint8List bytes) {
              if (mounted) {
                setState(() => shot.thumb = bytes);
              }
            })
            .catchError((Object _) {}),
      );
      Timer(const Duration(milliseconds: 140), () {
        if (mounted) {
          setState(() => _flash = false);
        }
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _capturing = false;
          _error = '拍照失败：$e';
        });
      }
    }
  }

  /// 拍一张成片。
  ///
  /// iOS 上预览相机跑在 high 档做实时找边；按快门时临时换成 max 档相机拍
  /// 最高分辨率成片（试卷小字才清楚），拍完再切回 high 档恢复实时找边。
  Future<XFile> _takePhoto() async {
    final CameraDescription? target = _cameraTarget;
    final bool useMaxSwap =
        defaultTargetPlatform == TargetPlatform.iOS && target != null;
    if (!useMaxSwap) {
      final CameraController? ctrl = _controller;
      if (ctrl == null || !ctrl.value.isInitialized) {
        throw CameraException('CameraNotReady', '相机还没准备好');
      }
      return ctrl.takePicture();
    }

    final CameraController? live = _controller;
    _controller = null;
    if (mounted) {
      setState(() {});
    }
    if (live != null) {
      if (live.value.isStreamingImages) {
        try {
          await live.stopImageStream();
        } catch (_) {
          // 停流失败不挡拍照。
        }
      }
      await live.dispose();
    }
    // 等系统把摄像头会话释放干净，再开 max 档，避免两个会话抢摄像头。
    await Future<void>.delayed(const Duration(milliseconds: 120));

    CameraController? hi;
    try {
      hi = CameraController(
        target,
        ResolutionPreset.max,
        enableAudio: false,
        imageFormatGroup: ImageFormatGroup.bgra8888,
      );
      await hi.initialize();
      if (mounted) {
        setState(() => _controller = hi);
      }
      if (_torchOn) {
        try {
          await hi.setFlashMode(FlashMode.torch);
        } catch (_) {
          // 没有闪光灯的设备忽略即可。
        }
      }
      // 给自动曝光一点稳定时间，避免切档后第一帧偏暗。
      await Future<void>.delayed(const Duration(milliseconds: 350));
      return await hi.takePicture();
    } finally {
      _controller = null;
      if (hi != null) {
        try {
          await hi.dispose();
        } catch (_) {
          // 已释放则忽略。
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
      if (mounted) {
        try {
          await _openLiveController(target);
        } catch (e) {
          if (mounted) {
            setState(() => _error = '恢复实时取景失败：$e');
          }
        }
      }
    }
  }

  Future<void> _toggleTorch() async {
    final CameraController? ctrl = _controller;
    if (ctrl == null) {
      return;
    }
    final bool next = !_torchOn;
    try {
      await ctrl.setFlashMode(next ? FlashMode.torch : FlashMode.off);
      if (mounted) {
        setState(() => _torchOn = next);
      }
    } catch (_) {
      // 没有闪光灯的设备忽略即可。
    }
  }

  void _finish() {
    if (_shots.isEmpty) {
      return;
    }
    final List<ScannedPhoto> result = <ScannedPhoto>[
      for (final _Shot s in _shots)
        ScannedPhoto(
          file: s.file,
          blackWhite: s.blackWhite,
          quad: s.quad,
          frameAspect: s.frameAspect,
        ),
    ];
    Navigator.of(context).pop(result);
  }

  Future<void> _confirmDiscard() async {
    if (_shots.isEmpty) {
      Navigator.of(context).pop();
      return;
    }
    final bool? drop = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('放弃已拍的照片？'),
        content: Text('已经拍了 ${_shots.length} 张，现在退出会全部丢掉。'),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('继续拍'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('放弃'),
          ),
        ],
      ),
    );
    if (drop == true && mounted) {
      Navigator.of(context).pop();
    }
  }

  // ---------------------------------------------------------------------------
  // UI
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: _shots.isEmpty,
      onPopInvokedWithResult: (bool didPop, Object? result) {
        if (!didPop) {
          _confirmDiscard();
        }
      },
      child: Scaffold(
        backgroundColor: const Color(0xFF07080A),
        body: SafeArea(
          child: Column(
            children: <Widget>[
              Expanded(child: _buildPreviewArea()),
              _buildBottomBar(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPreviewArea() {
    final CameraController? ctrl = _controller;
    final String status = _capturing
        ? '正在拍摄…'
        : _liveDetect
        ? (_quad != null
              ? (_autoCapture ? '保持稳定，自动拍摄' : '已框选页面，可拖角微调')
              : '把试卷放进画面，自动框选四边')
        : '高清拍摄：把试卷放进取景框，拍完自动框选拉正';
    return Stack(
      children: <Widget>[
        Positioned.fill(child: _buildCameraOrHint(ctrl)),
        Positioned(
          top: 8,
          left: 16,
          right: 16,
          child: Row(
            children: <Widget>[
              _RoundIconButton(icon: Icons.close, onTap: _confirmDiscard),
              const SizedBox(width: 12),
              Expanded(
                child: Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 7,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.48),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      status,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              _RoundIconButton(
                icon: _torchOn
                    ? Icons.flashlight_on_rounded
                    : Icons.flashlight_off_rounded,
                active: _torchOn,
                onTap: _toggleTorch,
              ),
            ],
          ),
        ),
        if (_error != null)
          Positioned(
            left: 24,
            right: 24,
            bottom: 16,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.72),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                _error!,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.redAccent, fontSize: 12),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildCameraOrHint(CameraController? ctrl) {
    if (_cameraError != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const Icon(
                Icons.no_photography_outlined,
                color: Colors.white54,
                size: 44,
              ),
              const SizedBox(height: 12),
              Text(
                _cameraError!,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white70, fontSize: 13),
              ),
              const SizedBox(height: 16),
              OutlinedButton(
                onPressed: () => Navigator.of(context).pop(),
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.white,
                  side: const BorderSide(color: Colors.white38),
                ),
                child: const Text('返回'),
              ),
            ],
          ),
        ),
      );
    }
    if (ctrl == null || !ctrl.value.isInitialized) {
      return const Center(
        child: CircularProgressIndicator(color: _yellow, strokeWidth: 2.4),
      );
    }
    final bool landscape =
        MediaQuery.orientationOf(context) == Orientation.landscape;
    final double aspect = landscape
        ? ctrl.value.aspectRatio
        : 1 / ctrl.value.aspectRatio;
    _frameAspect = aspect;
    return Center(
      child: AspectRatio(
        aspectRatio: aspect,
        child: LayoutBuilder(
          builder: (BuildContext context, BoxConstraints box) {
            final Size size = box.biggest;
            return Stack(
              fit: StackFit.expand,
              children: <Widget>[
                CameraPreview(ctrl),
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onPanStart: (DragStartDetails d) =>
                      _onPanStart(d.localPosition, size),
                  onPanUpdate: (DragUpdateDetails d) =>
                      _onPanUpdate(d.localPosition, size),
                  onPanEnd: (DragEndDetails _) => _onPanEnd(),
                  onPanCancel: _onPanEnd,
                  child: CustomPaint(
                    painter: _QuadPainter(
                      quad: _quad,
                      dragIndex: _dragCorner,
                      showReticle: true,
                    ),
                  ),
                ),
                if (_flash) const ColoredBox(color: Color(0xCCFFFFFF)),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildBottomBar() {
    final bool hasShots = _shots.isNotEmpty;
    return Container(
      color: const Color(0xFF0B0C0F),
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 14),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              _ModeChip(
                label: '超清',
                selected: !_blackWhite,
                onTap: () => setState(() => _blackWhite = false),
              ),
              const SizedBox(width: 10),
              _ModeChip(
                label: '黑白',
                selected: _blackWhite,
                onTap: () => setState(() => _blackWhite = true),
              ),
              if (_liveDetect) ...<Widget>[
                const SizedBox(width: 18),
                _ModeChip(
                  label: '自动拍',
                  icon: Icons.auto_awesome,
                  selected: _autoCapture,
                  onTap: () => setState(() => _autoCapture = !_autoCapture),
                ),
              ],
            ],
          ),
          const SizedBox(height: 14),
          Row(
            children: <Widget>[
              Expanded(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: _buildThumb(),
                ),
              ),
              _ShutterButton(busy: _capturing, onTap: _capture),
              Expanded(
                child: Align(
                  alignment: Alignment.centerRight,
                  child: _FinishButton(
                    count: _shots.length,
                    onTap: hasShots ? _finish : null,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildThumb() {
    if (_shots.isEmpty) {
      return Container(
        width: 52,
        height: 52,
        decoration: BoxDecoration(
          color: Colors.white10,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: Colors.white24),
        ),
      );
    }
    final _Shot last = _shots.last;
    return GestureDetector(
      onTap: _finish,
      child: Stack(
        clipBehavior: Clip.none,
        children: <Widget>[
          ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: Container(
              width: 52,
              height: 52,
              color: Colors.white10,
              child: last.thumb == null
                  ? const Icon(
                      Icons.description_outlined,
                      color: Colors.white54,
                      size: 22,
                    )
                  : Image.memory(
                      last.thumb!,
                      fit: BoxFit.cover,
                      filterQuality: FilterQuality.low,
                    ),
            ),
          ),
          Positioned(
            right: -6,
            top: -6,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: _yellow,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                '${_shots.length}',
                style: const TextStyle(
                  color: Colors.black,
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _RoundIconButton extends StatelessWidget {
  const _RoundIconButton({
    required this.icon,
    required this.onTap,
    this.active = false,
  });

  final IconData icon;
  final VoidCallback onTap;
  final bool active;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: active
          ? _DocScannerScreenState._yellow
          : Colors.black.withValues(alpha: 0.42),
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Icon(
            icon,
            size: 22,
            color: active ? Colors.black : Colors.white,
          ),
        ),
      ),
    );
  }
}

class _ModeChip extends StatelessWidget {
  const _ModeChip({
    required this.label,
    required this.selected,
    required this.onTap,
    this.icon,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final Color fg = selected
        ? Colors.black
        : Colors.white.withValues(alpha: 0.86);
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
        decoration: BoxDecoration(
          color: selected
              ? _DocScannerScreenState._yellow
              : Colors.white.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(18),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (icon != null) ...<Widget>[
              Icon(icon, size: 14, color: fg),
              const SizedBox(width: 4),
            ],
            Text(
              label,
              style: TextStyle(
                color: fg,
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ShutterButton extends StatelessWidget {
  const _ShutterButton({required this.busy, required this.onTap});

  final bool busy;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: busy ? null : onTap,
      child: Opacity(
        opacity: busy ? 0.55 : 1,
        child: CustomPaint(
          size: const Size(84, 84),
          painter: _ShutterPainter(),
        ),
      ),
    );
  }
}

class _ShutterPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final Offset c = size.center(Offset.zero);
    final Paint ring = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4
      ..color = Colors.white;
    canvas.drawCircle(c, size.width / 2 - 2, ring);
    final Paint inner = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4
      ..color = _DocScannerScreenState._yellow;
    canvas.drawCircle(c, size.width / 2 - 10, inner);
    canvas.drawCircle(
      c,
      size.width / 2 - 17,
      Paint()..color = const Color(0xFF101114),
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _FinishButton extends StatelessWidget {
  const _FinishButton({required this.count, required this.onTap});

  final int count;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final bool enabled = onTap != null;
    return GestureDetector(
      onTap: onTap,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: enabled
                  ? _DocScannerScreenState._yellow
                  : Colors.white.withValues(alpha: 0.10),
            ),
            child: Icon(
              Icons.check_rounded,
              size: 26,
              color: enabled ? Colors.black : Colors.white30,
            ),
          ),
          const SizedBox(height: 5),
          Text(
            enabled ? '完成 $count' : '完成',
            style: TextStyle(
              color: enabled
                  ? Colors.white
                  : Colors.white.withValues(alpha: 0.35),
              fontSize: 11,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _QuadPainter extends CustomPainter {
  _QuadPainter({
    required this.quad,
    required this.dragIndex,
    required this.showReticle,
  });

  final List<Offset>? quad;
  final int? dragIndex;
  final bool showReticle;

  static const Color _yellow = _DocScannerScreenState._yellow;

  /// 常驻取景框：没有实时纸边检测（如 iOS 最高分辨率拍照）时，
  /// 也始终在预览上画一个 A4 比例的黄角取景框，方便把页面对准。
  void _paintGuide(Canvas canvas, Size size) {
    const double pageRatio = 210 / 297;
    const double maxW = 0.86;
    const double maxH = 0.78;
    double w = size.width * maxW;
    double h = w / pageRatio;
    if (h > size.height * maxH) {
      h = size.height * maxH;
      w = h * pageRatio;
    }
    final Rect frame = Rect.fromCenter(
      center: size.center(Offset.zero),
      width: w,
      height: h,
    );
    final RRect rr = RRect.fromRectAndRadius(frame, const Radius.circular(20));
    final Path outside = Path.combine(
      PathOperation.difference,
      Path()..addRect(Offset.zero & size),
      Path()..addRRect(rr),
    );
    canvas.drawPath(
      outside,
      Paint()..color = Colors.black.withValues(alpha: 0.22),
    );
    canvas.drawRRect(
      rr,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4
        ..color = Colors.white.withValues(alpha: 0.72),
    );

    const double len = 30;
    const double r = 20;
    final Path brackets = Path()
      ..moveTo(frame.left, frame.top + len)
      ..lineTo(frame.left, frame.top + r)
      ..quadraticBezierTo(frame.left, frame.top, frame.left + r, frame.top)
      ..lineTo(frame.left + len, frame.top)
      ..moveTo(frame.right - len, frame.top)
      ..lineTo(frame.right - r, frame.top)
      ..quadraticBezierTo(frame.right, frame.top, frame.right, frame.top + r)
      ..lineTo(frame.right, frame.top + len)
      ..moveTo(frame.right, frame.bottom - len)
      ..lineTo(frame.right, frame.bottom - r)
      ..quadraticBezierTo(
        frame.right,
        frame.bottom,
        frame.right - r,
        frame.bottom,
      )
      ..lineTo(frame.right - len, frame.bottom)
      ..moveTo(frame.left + len, frame.bottom)
      ..lineTo(frame.left + r, frame.bottom)
      ..quadraticBezierTo(
        frame.left,
        frame.bottom,
        frame.left,
        frame.bottom - r,
      )
      ..lineTo(frame.left, frame.bottom - len);
    canvas.drawPath(
      brackets,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 4.2
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..color = _yellow,
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    // 中心准星。
    if (showReticle) {
      final Offset c = size.center(Offset.zero);
      final Paint reticle = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..color = _yellow.withValues(alpha: 0.9);
      canvas.drawCircle(c, 18, reticle);
      final Paint line = Paint()
        ..strokeWidth = 1.6
        ..color = _yellow.withValues(alpha: 0.9);
      canvas.drawLine(c + const Offset(-28, 0), c + const Offset(-10, 0), line);
      canvas.drawLine(c + const Offset(10, 0), c + const Offset(28, 0), line);
      canvas.drawLine(c + const Offset(0, -28), c + const Offset(0, -10), line);
      canvas.drawLine(c + const Offset(0, 10), c + const Offset(0, 28), line);
      canvas.drawCircle(c, 2.4, Paint()..color = _yellow);
    }

    final List<Offset>? q = quad;
    if (q == null) {
      if (showReticle) {
        _paintGuide(canvas, size);
      }
      return;
    }
    final List<Offset> pts = <Offset>[
      for (final Offset p in q) Offset(p.dx * size.width, p.dy * size.height),
    ];
    final Path path = Path()
      ..moveTo(pts[0].dx, pts[0].dy)
      ..lineTo(pts[1].dx, pts[1].dy)
      ..lineTo(pts[2].dx, pts[2].dy)
      ..lineTo(pts[3].dx, pts[3].dy)
      ..close();

    // 框外稍微压暗一点，更聚焦。
    final Path outside = Path.combine(
      PathOperation.difference,
      Path()..addRect(Offset.zero & size),
      path,
    );
    canvas.drawPath(
      outside,
      Paint()..color = Colors.black.withValues(alpha: 0.14),
    );

    final Paint border = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.6
      ..strokeJoin = StrokeJoin.round
      ..color = _yellow;
    canvas.drawPath(path, border);

    for (int i = 0; i < pts.length; i++) {
      final bool active = dragIndex == i;
      canvas.drawCircle(
        pts[i],
        active ? 11 : 8,
        Paint()..color = Colors.white.withValues(alpha: active ? 0.96 : 0.85),
      );
      canvas.drawCircle(
        pts[i],
        active ? 11 : 8,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.4
          ..color = _yellow,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _QuadPainter oldDelegate) {
    return oldDelegate.quad != quad ||
        oldDelegate.dragIndex != dragIndex ||
        oldDelegate.showReticle != showReticle;
  }
}

double _polyArea(List<Offset> p) {
  double s = 0;
  for (int i = 0; i < p.length; i++) {
    final Offset a = p[i];
    final Offset b = p[(i + 1) % p.length];
    s += a.dx * b.dy - b.dx * a.dy;
  }
  return s.abs() / 2;
}
