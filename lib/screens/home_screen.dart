import 'dart:async';
import 'dart:io';
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import '../models/app_state.dart';
import '../models/battle_result.dart';
import '../models/piece_color.dart';
import '../models/rank.dart';
import '../services/camera_service.dart';
import '../services/center_detector.dart';
import '../services/color_detector.dart';
import '../services/contour_detector.dart';
import '../services/flip_detector.dart';
import '../services/history_service.dart';
import '../services/ocr_service.dart';
import '../services/rectangle_detector.dart';
import '../services/referee_service.dart';
export '../services/referee_service.dart' show LandmineRule;
import '../services/tts_service.dart';
import '../services/detection_controller.dart';
import '../utils/constants.dart';
import '../utils/text_region_utils.dart';
import '../models/recognized_piece.dart';
import '../services/ocr_processor.dart';
import '../services/referee_runner.dart';
import '../utils/rank_mapping.dart';
import '../widgets/camera_viewfinder.dart';
import '../widgets/photo_gallery.dart';
import '../widgets/result_overlay.dart';
import 'package:image_picker/image_picker.dart';
import 'review_screen.dart';



/// App state machine states
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final CameraService _cameraService = CameraService.instance;
  final OcrService _ocrService = OcrService();
  final ColorDetector _colorDetector = ColorDetector();
  final RectangleDetector _rectangleDetector = RectangleDetector();
  final ContourDetector _contourDetector = ContourDetector();
  final CenterDetector _centerDetector = CenterDetector();
  final RefereeService _refereeService = RefereeService();
  final TtsService _ttsService = TtsService();
  final HistoryService _historyService = HistoryService.instance;

  bool _cameraReady = false;
  bool _warEnded = false;
  bool _debugMode = true;
  LandmineRule _landmineRule = LandmineRule.landmineWins;

  late final RefereeRunner _refereeRunner = RefereeRunner(
    camera: _cameraService,
    centerDetector: _centerDetector,
    ocrService: _ocrService,
    ocrProcessor: _ocrProcessor,
    colorDetector: _colorDetector,
    refereeService: _refereeService,
    tts: _ttsService,
    history: _historyService,
    flipDetector: _flipDetector,
    detectionController: _detectionController,
    debugMode: _debugMode,
    setState: (fn) { if (mounted) setState(fn); },
    log: _log,
    isMounted: () => mounted,
    checkGameOver: _checkGameOver,
    continuePlaying: () => _continuePlaying(afterRound: true),
    showDebugDialog: (photos, overlays) {
      if (mounted) {
        setState(() => _cameraReady = true);
        PhotoGallery.showDebugPhotos(context, photos, overlays, _cameraService);
      }
    },
  );

  final ValueNotifier<int> _galleryPageNotifier = ValueNotifier<int>(0);

  // 调试日志缓冲区（导出到文件用）
  final List<String> _debugLogLines = [];
  void _log(String msg) {
    debugPrint(msg);
    _debugLogLines.add('[${DateTime.now().toString().substring(11, 23)}] $msg');
  }

  // 翻转感知器（sensors_plus 加速度计）
  final FlipDetector _flipDetector = FlipDetector();

  // 自动检测控制器
  late final DetectionController _detectionController = DetectionController(
    camera: _cameraService,
    detector: _centerDetector,
    tts: _ttsService,
    onCapture: _callReferee,
    onRefresh: () { if (mounted) setState(() {}); },
    onReferenceFrame: (path) { _refereeRunner.allDebugPhotos.add(path); },
    // 倒扣后镜头朝上，净空帧拍的是天花板（上空），本就无棋子，无需校验：
    // 拍一张即定为参考帧。（几何校验会把天花板灯带/边缘误判为"有子"，白白重试拖时。）
    isReferenceEmpty: (path) async => true,
  );

  // OCR 处理器
  late final OcrProcessor _ocrProcessor = OcrProcessor(
    colorDetector: _colorDetector,
    ocrService: _ocrService,
    log: _log,
  );

  @override
  void initState() {
    super.initState();
    _sayWelcome();
  }

  Future<void> _sayWelcome() async {
    await _ttsService.speak(AppConstants.welcomeSpeech);
  }

  
  
  Future<void> _startGame() async {
    // 立即停止任何正在播放的语音（欢迎词等）
    await _ttsService.stop();
    
    // 询问地雷规则
    if (!mounted) return;
    final ruleChoice = await showDialog<LandmineRule>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('规则确认'),
        content: const Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('当前规则：非工兵碰到地雷，地雷胜'),
            SizedBox(height: 12),
            Text('是否改为：非工兵碰到地雷，同归于尽？'),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, LandmineRule.landmineWins),
            child: const Text('保持当前规则', style: TextStyle(fontSize: 16)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, LandmineRule.landmineAsBomb),
            style: TextButton.styleFrom(foregroundColor: Colors.blue),
            child: const Text('改为同归于尽', style: TextStyle(fontSize: 16)),
          ),
        ],
      ),
    );
    
    if (!mounted) return;
    if (ruleChoice != null) {
      setState(() {
        _landmineRule = ruleChoice;
        _refereeService.landmineRule = ruleChoice;
      });
    }
    
    // 启用屏幕常亮，防止手机休眠
    await WakelockPlus.enable();
    
    final success = await _cameraService.init();
    if (!mounted) return;
    if (success) {
      setState(() => _cameraReady = true);
      await Future.delayed(const Duration(milliseconds: 500));
      if (!mounted) return;
      setState(() => _refereeRunner.state = AppState.ready);
      _warEnded = false;
      _refereeRunner.warEnded = false;
      _detectionController.warEnded = false;
      _refereeRunner.allDebugPhotos = [];
      await _historyService.clearAll(); // 清空上一轮战争的历史记录
      _flipDetector.reset();
      _flipDetector.init();
      _flipDetector.onPickUp = _onPickUpDetected;
      // 语音提示用户倒扣手机（摄像头朝上）
      await _ttsService.speak(AppConstants.ttsFlipPhone);
      // 等待加速度计确认手机已倒扣（z < -6 持续3次 共600ms = 稳定倒扣）
      // 不再使用固定定时器，防止在翻转过程中拍摄净空照
      // 导致参考帧与检测时视野不一致，产生误检测
      debugPrint('_startGame: waiting for face-down flip...');
      final swGame = Stopwatch()..start();
      if (!_flipDetector.isFaceDown) {
        for (int i = 0; i < 150; i++) {
          await Future.delayed(const Duration(milliseconds: 200));
          if (_flipDetector.isFaceDown) break;
        }
      }
      debugPrint('LIVE game: faceDown=${_flipDetector.isFaceDown} '
          'after ${swGame.elapsedMilliseconds}ms');
      if (!_flipDetector.isFaceDown) {
        debugPrint('_startGame: face-down timeout after 30s, starting anyway');
      } else {
        debugPrint('_startGame: face-down confirmed, stabilizing...');
        // 倒扣确认后再等 1000ms，确保手机完全稳定不动
        // 之前的300ms不够，导致净空照拍摄时手机仍在晃动
        await Future.delayed(const Duration(milliseconds: 1000));
      }
      if (!mounted) return;
      // 等待手机完全稳定（新增）
      debugPrint('_startGame: waiting for stable face-down state...');
      for (int i = 0; i < 50; i++) { // 最多等待10秒
        if (_flipDetector.isStableFaceDown) {
          debugPrint('_startGame: stable face-down confirmed, starting detection');
          break;
        }
        await Future.delayed(const Duration(milliseconds: 200));
      }
      // 开始自动检测（先拍净空照作为参考帧）
      debugPrint('LIVE game: stableFaceDown=${_flipDetector.isStableFaceDown} '
          'start detection @+${swGame.elapsedMilliseconds}ms');
      _detectionController.start();
    } else {
      setState(() => _refereeRunner.errorMessage = '无法启动摄像头，请检查权限设置');
    }
  }

  /// 从相册选照片并走识别流程（调试用）
  Future<void> _pickPhotoFromGallery() async {
    final picker = ImagePicker();
    final XFile? image = await picker.pickImage(source: ImageSource.gallery);
    if (image == null) return;

    await WakelockPlus.enable();
    setState(() {
      _refereeRunner.state = AppState.processing;
      _refereeRunner.debugPhotos = [];
      _refereeRunner.debugOverlays = [];
    });

    try {
      // 复制到应用目录（避免路径权限问题）
      final appDir = await getApplicationDocumentsDirectory();
      final fileName = 'gallery_${DateTime.now().millisecondsSinceEpoch}.jpg';
      final savedFile = await File(image.path).copy('${appDir.path}/$fileName');

      final imagePath = savedFile.path;
      _refereeRunner.allDebugPhotos.add(imagePath);
      _refereeRunner.debugPhotos.add(imagePath);

      // 获取图片尺寸
      final decoded = await decodeImageFromList(await File(imagePath).readAsBytes());
      final imgWidth = decoded.width;
      final imgHeight = decoded.height;

      // OCR 识别
      final ocrResults = await _ocrService.processImage(imagePath);
      if (!mounted) return;

      if (ocrResults.isEmpty) {
        setState(() {
          _refereeRunner.errorMessage = '未识别到文字，请换一张照片';
          _refereeRunner.state = AppState.welcome;
        });
        return;
      }

      // 识别颜色并构建棋子列表
      final allPieces = <RecognizedPiece>[];
      final photoIdx = _refereeRunner.allDebugPhotos.length - 1;

      for (final block in ocrResults) {
        final text = block.text.trim();
        final rank = RankMapping.fromText(text);
        if (rank == Rank.unknown) continue;

        final box = block.boundingBox;
        final cornerPoints = block.cornerPoints;

        // 收集同棋子兄弟 TextLine
        final siblingRects = <Rect>[];
        for (final other in ocrResults) {
          if (identical(other, block)) continue;
          if (likelySamePiece(box, other.boundingBox)) {
            siblingRects.add(other.boundingBox);
          }
        }

        final (scanArea: tightBox, :charCenter1, :charCenter2) = computeTextRegionFromGeometry(box, cornerPoints,
            siblingTextRegions: siblingRects.isNotEmpty ? siblingRects : null,
            imageSize: Size(imgWidth.toDouble(), imgHeight.toDouble()));
        final bool isWideBlock =
            imgWidth > 0 && tightBox.width > imgWidth * 0.35;

        if (isWideBlock) {
          final halfW = tightBox.width / 2;
          final leftRect = Rect.fromLTRB(
              tightBox.left, tightBox.top, tightBox.left + halfW, tightBox.bottom);
          final rightRect = Rect.fromLTRB(
              tightBox.left + halfW, tightBox.top, tightBox.right, tightBox.bottom);

          final leftColor = await _colorDetector.analyzeColor(
            imagePath, leftRect,
            siblingTextRegions: siblingRects.isNotEmpty ? siblingRects : null,
            charCenter1: charCenter1,
            charCenter2: charCenter2,
          );
          final rightColor = await _colorDetector.analyzeColor(
            imagePath, rightRect,
            siblingTextRegions: siblingRects.isNotEmpty ? siblingRects : null,
            charCenter1: charCenter1,
            charCenter2: charCenter2,
          );

          if (leftColor.debugImagePath != null) _refereeRunner.debugPhotos.add(leftColor.debugImagePath!);
          if (rightColor.debugImagePath != null) _refereeRunner.debugPhotos.add(rightColor.debugImagePath!);

          allPieces.add(RecognizedPiece(
              text: text, rank: rank, colorAnalysis: leftColor,
              imagePath: imagePath, boundingBox: leftRect));
          allPieces.add(RecognizedPiece(
              text: text, rank: rank, colorAnalysis: rightColor,
              imagePath: imagePath, boundingBox: rightRect));
        } else {
          final colorResult = await _colorDetector.analyzeColor(
            imagePath, tightBox,
            siblingTextRegions: siblingRects.isNotEmpty ? siblingRects : null,
            charCenter1: charCenter1,
            charCenter2: charCenter2,
          );

          if (colorResult.debugImagePath != null) _refereeRunner.debugPhotos.add(colorResult.debugImagePath!);

          allPieces.add(RecognizedPiece(
              text: text, rank: rank, colorAnalysis: colorResult,
              imagePath: imagePath, boundingBox: tightBox));
        }

        _log('Gallery[' + photoIdx.toString() + ']: ' + text + ' -> ' + rank.label);
      }

      if (!mounted) return;

      if (allPieces.isEmpty) {
        setState(() {
          _refereeRunner.errorMessage = '未识别到已知棋子';
          _refereeRunner.state = AppState.welcome;
        });
        return;
      }

      // 跳到 debugReview 显示调试图
      setState(() {
        _refereeRunner.state = AppState.debugReview;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _refereeRunner.errorMessage = '处理失败: $e';
        _refereeRunner.state = AppState.welcome;
      });
    }
  }

  Future<void> _callReferee() async {
    final result = await _refereeRunner.call();
    final mounted_ = mounted;
    if (!mounted_) return;
    switch (result.action) {
      case RunnerAction.retry:
        Future.delayed(result.delay ?? const Duration(seconds: 2), () {
          if (mounted && _refereeRunner.state == AppState.ready && !_warEnded) {
            _refereeRunner.errorMessage = null;
            setState(() {});
            _callReferee();
          }
        });
      case RunnerAction.restartDetection:
        // detection already restarted inside runner
      case RunnerAction.showResult:
        // state and lastResult already set inside runner
      case RunnerAction.abort:
        // errorMessage and state already set inside runner
    }
  }


  // ==================== 调试日志导出 ====================

  Future<void> _exportDebugLog() async {
    if (_debugLogLines.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('暂无调试日志')),
        );
      }
      return;
    }

    try {
      final dir = await getExternalStorageDirectory();
      if (dir == null) {
        _copyLogToClipboard();
        return;
      }

      final now = DateTime.now();
      final timestamp =
          '${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}'
          '_${now.hour.toString().padLeft(2, '0')}${now.minute.toString().padLeft(2, '0')}';
      final file = File('${dir.path}/junqi_debug_$timestamp.txt');

      final sb = StringBuffer();
      sb.writeln('=== 军棋裁判 调试日志 ===');
      sb.writeln('导出时间: $now');
      sb.writeln('共 ${_debugLogLines.length} 行');
      sb.writeln('========================');
      sb.writeln('');
      for (final line in _debugLogLines) {
        sb.writeln(line);
      }

      await file.writeAsString(sb.toString());
      _log('Debug log exported to: ${file.path}');

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('日志已导出: ${file.path}'),
            duration: const Duration(seconds: 4),
            action: SnackBarAction(
              label: '复制',
              onPressed: _copyLogToClipboard,
            ),
          ),
        );
      }
    } catch (e) {
      debugPrint('Export debug log error: $e');
      _copyLogToClipboard();
    }
  }

  void _copyLogToClipboard() {
    if (_debugLogLines.isEmpty) return;

    final text = _debugLogLines.join('\n');
    Clipboard.setData(ClipboardData(text: text));

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('日志已复制到剪贴板')),
      );
    }
    debugPrint('Debug log copied to clipboard (${text.length} chars)');
  }

  void _continuePlaying({bool afterRound = false}) {
    _warEnded = false;
    _refereeRunner.warEnded = false;
    _detectionController.warEnded = false;
    _flipDetector.reset();
    setState(() {
      _refereeRunner.state = AppState.ready;
      _refereeRunner.lastResult = null;
      _detectionController.detectionCount = 0;
    });
    if (afterRound) {
      // 同一倒扣姿势自动续局：复用净空参考帧，不重拍。
      debugPrint('Continue after round: reuse reference frame');
      _detectionController.start(takeReference: false);
    } else {
      // 玩家拿起手机后选择继续，或战争结束后重新开始：等待新的倒扣并重拍净空照。
      _restartDetectionAfterFaceDown();
    }
  }

  /// 继续战争后：先等用户把手机**重新倒扣并稳定**，再拍净空照启动检测。
  /// 不能在面朝上（拿着手机点按钮）时直接 start()——否则净空照是天花板/手，
  /// 参考帧与倒扣后的视野不一致，导致后续检测异常（无灯/无识别）。
  Future<void> _restartDetectionAfterFaceDown() async {
    // 按"开始游戏"的模式：语音提示倒扣手机，再等翻转稳定。
    try {
      await _ttsService.speak(AppConstants.ttsFlipPhone);
    } catch (_) {}
    for (int i = 0; i < 150; i++) {
      if (!mounted) return;
      if (_flipDetector.isFaceDown) break;
      await Future.delayed(const Duration(milliseconds: 200));
    }
    if (!mounted) return;
    // 倒扣确认后再等稳定（同 _startGame）
    for (int i = 0; i < 50; i++) {
      if (!mounted) return;
      if (_flipDetector.isStableFaceDown) break;
      await Future.delayed(const Duration(milliseconds: 200));
    }
    if (!mounted) return;
    if (_refereeRunner.state == AppState.ready && !_warEnded) {
      _detectionController.start();
      debugPrint('Detection restarted after face-down confirmed');
    }
  }

  void _goToReview() {
    Navigator.pushNamed(context, '/review');
  }

  Future<void> _exitGame() async {
    // 退出游戏
    if (!mounted) return;
    // 显示确认对话框
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('退出游戏'),
        content: const Text('确定要退出吗？'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: const Text('退出'),
          ),
        ],
      ),
    );
    if (confirm == true && mounted) {
      // 真正退出应用
      SystemNavigator.pop();
    }
  }

  /// 第二次翻转感应：手机屏幕朝上（被拿起）→ 停止检测并询问"是否结束战争"。
  /// 用户选"战争继续"后由 _continuePlaying 等待手机再次倒扣才重启检测。
  ///
  /// ============================================================
  /// IMPORTANT: This is the "pick-up detection" callback.
  /// It is triggered by FlipDetector.onPickUp when the phone is
  /// lifted (face-up). This is the ONLY place that asks "end war?".
  /// Each referee round auto-continues via _continuePlaying();
  /// ONLY picking up the phone triggers this dialog.
  /// ANY modification to this method REQUIRES EXPLICIT USER APPROVAL.
  /// ============================================================
  void _onPickUpDetected() {
    if (!mounted) return;
    debugPrint('FlipDetector: phone picked up!');
    // 感应到面朝上，立即停止自动检测，避免继续空转拍照干扰看图
    _detectionController.stop();
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('手机已拿起'),
        content: const Text('当前对局是否结束？'),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.pop(ctx);
              _continuePlaying();
            },
            style: TextButton.styleFrom(foregroundColor: Colors.green),
            child: const Text('战争继续', style: TextStyle(fontSize: 18)),
          ),
          TextButton(
            onPressed: () {
              Navigator.pop(ctx);
              _endWar();
            },
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: const Text('战争结束', style: TextStyle(fontSize: 18)),
          ),
        ],
      ),
    );
  }

  /// 结束战争 - 手动触发游戏结束
  Future<void> _endWar() async {
    _warEnded = true;
    _refereeRunner.warEnded = true;
    _detectionController.warEnded = true;
    debugPrint('War ended, flag set to true');
    // 停止自动检测和识别（按下按钮后不再需要检测）
    _detectionController.stop();
    
    // 关闭闪光灯
    try { await _cameraService.turnOff(); } catch (_) {}
    
    // 关闭屏幕常亮
    await WakelockPlus.disable();
    
    // 停止任何正在播放的语音（如正在播报的识别结果）
    await _ttsService.stop();
    
    // 语音提示（先停止再播新语音，避免干扰）
    await _ttsService.speak('友谊第一，比赛第二，纯属游戏，可不要伤感情哟！');
    
    if (!mounted) return;
    
    // 显示选项对话框
    String? choice;
    while (choice != 'continue' && choice != 'exit' && mounted) {
      choice = await showDialog<String>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => AlertDialog(
          title: const Text('战争结束', style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
          content: const Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('请选择：', style: TextStyle(fontSize: 16)),
              SizedBox(height: 20),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'review'),
              style: TextButton.styleFrom(backgroundColor: Colors.blue.shade100),
              child: const Text('复盘查询', style: TextStyle(fontSize: 18)),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'photos'),
              style: TextButton.styleFrom(backgroundColor: Colors.amber.shade100),
              child: const Text('查看照片', style: TextStyle(fontSize: 18)),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'continue'),
              style: TextButton.styleFrom(backgroundColor: Colors.green.shade100),
              child: const Text('继续游戏', style: TextStyle(fontSize: 18)),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'exit'),
              style: TextButton.styleFrom(backgroundColor: Colors.red.shade100),
              child: const Text('退出游戏', style: TextStyle(fontSize: 18)),
            ),
          ],
        ),
      );
      
      if (!mounted) return;
      
      switch (choice) {
        case 'review':
          // 导航到复盘页面（全屏覆盖）
          await Navigator.push(
            context,
            MaterialPageRoute(
              fullscreenDialog: true,
              builder: (context) => const ReviewScreen(),
            ),
          );
          // 返回后继续显示对话框
          break;
        case 'photos':
          // 查看本次战争所有拍摄的照片（全屏覆盖）
          await Navigator.push(
            context,
            MaterialPageRoute(
              fullscreenDialog: true,
              builder: (context) => _WarPhotosScreen(photos: _refereeRunner.allDebugPhotos),
            ),
          );
          // 返回后继续显示对话框
          break;
        case 'continue':
          // 继续游戏，重新开启屏幕常亮和检测
          await WakelockPlus.enable();
          _continuePlaying();
          break;
        case 'exit':
          _showExitScreen();
          break;
      }
    }
  }

  /// 检查游戏是否结束（军棋被拔或失败次数）
  /// [announcementBase] 若提供，使用此文本作为基础播报（识别的颜色）
  Future<String> _checkGameOver(BattleResult result, {String? announcementBase}) async {
    String announcement = announcementBase ?? result.announcement;
    bool warEnded = false;
    String endMessage = '';
    
    try {
      // 1. 军旗被拔：只播报"XX方全军覆没"，不结束战争。
      //    是否结束由用户决定（拿起手机等操作触发）。
      if (result.isFlagCaptured && result.loser != null) {
        endMessage = '${result.loser!.color.label}方全军覆没';
        // 保留 announcementBase（阵营来自文字色时会带"字"）；announcement 已由
        // base / result.announcement 给出，这里不再覆盖。
        // 注意：不设置 warEnded，游戏继续，由用户决定结束
      }
      
      // 2. 检查历史记录中的失败次数
      if (!warEnded) {
        final records = await _historyService.getAllRecords();
        if (records.isNotEmpty) {
          int redLost = 0;
          int blueLost = 0;
          
          for (final record in records) {
            final loserColor = record['loser_color'] as String?;
            if (loserColor == 'red') redLost++;
            if (loserColor == 'blue') blueLost++;
          }
          
          // 失败>=25次视为被消灭
          if (redLost >= 25) {
            warEnded = true;
            _refereeRunner.warEnded = true;
            endMessage = '红方全军覆灭，战争结束';
            announcement += '，战争结束';
          } else if (blueLost >= 25) {
            warEnded = true;
            _refereeRunner.warEnded = true;
            endMessage = '蓝方全军覆灭，战争结束';
            announcement += '，战争结束';
          }
        }
      }
      
      // 播报
      // 军旗被拔、失败次数达标等由 referee_runner 统一播报返回的 announcement。
      // 这里只在 warEnded（被消灭）时补播结束语，避免与 referee_runner 重复。
      if (warEnded) {
        await _ttsService.speak(endMessage);
      }
      // 军旗被拔：不在此播报（referee_runner 会播报返回的 announcement"XX方全军覆没"）
    } catch (e) {
      debugPrint('_checkGameOver error: $e');
    }
    
    return announcement;
  }

  /// 退出游戏 - 显示最终界面和语音
  Future<void> _showExitScreen() async {
    // 语音和界面提示
    await _ttsService.speak('很高兴为你们服务，祝您们百战百胜事事顺心！');
    
    if (!mounted) return;
    
    // 显示最终界面
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('很高兴为你们服务\n希望还有这样的机会！', 
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 20)),
        content: const Text(
          '祝您们在真实世界运筹帷幄所向披靡，\n百战百胜事事顺心！',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 16, color: Colors.black87),
        ),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.pop(ctx);
              // 真正退出应用
              SystemNavigator.pop();
            },
            child: const Text('再见', style: TextStyle(fontSize: 18)),
          ),
        ],
      ),
    );
  }
  
  @override
  void dispose() {
    _detectionController.stop();
    _flipDetector.dispose();
    _ocrService.dispose();
    _ttsService.dispose();
    _cameraService.dispose();
    _rectangleDetector.dispose();
    _contourDetector.dispose();
    _centerDetector.dispose();
    // 关闭屏幕常亮
    WakelockPlus.disable();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: _refereeRunner.state == AppState.welcome,
      onPopInvokedWithResult: (didPop, result) async {
        if (!didPop && _refereeRunner.state != AppState.welcome) {
          await _exitGame();
        }
      },
      child: Scaffold(
        body: _buildBody(),
      ),
    );
  }

  Widget _buildBody() {
    switch (_refereeRunner.state) {
      case AppState.welcome:
        return _buildWelcome();
      case AppState.ready:
      case AppState.debugReview:
        return _buildReady();
      case AppState.capturing:
        return _buildCapturing();
      case AppState.processing:
        return _buildProcessing();
      case AppState.resultDisplay:
        return _buildResult();
      case AppState.gameOver:
        return _buildGameOver();
    }
  }

Widget _buildWelcome() {
    final bottomInset = MediaQuery.of(context).padding.bottom;
    return Container(
      color: const Color(0xFF1A237E),
      child: SafeArea(
        child: SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(height: 16),
                const Icon(Icons.gavel, size: 64, color: Colors.white70),
                const SizedBox(height: 12),
                const Text(
                  '军棋裁判',
                  style: TextStyle(
                    fontSize: 36,
                    fontWeight: FontWeight.bold,
                    color: Colors.white,
                    letterSpacing: 6,
                  ),
                ),
                const SizedBox(height: 28),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Colors.white.withValues(alpha: 0.15)),
                  ),
                  child: Text(
                    AppConstants.welcomeDisplay,
                    style: const TextStyle(
                      fontSize: 15,
                      color: Colors.white,
                      height: 1.7,
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                // 示范图片
                Container(
                  width: double.infinity,
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.05),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Colors.white.withValues(alpha: 0.2)),
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: Image.asset(
                      'images/demo_capture.jpg',
                      fit: BoxFit.contain,
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                const Text(
                  '👆 叫杀示范：手指捏住两颗棋子倒扣于镜头上方',
                  style: TextStyle(fontSize: 12, color: Colors.white60),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 24),
                SizedBox(
                  width: 220,
                  height: 52,
                  child: ElevatedButton(
                    onPressed: _startGame,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.white,
                      foregroundColor: const Color(0xFF1A237E),
                      elevation: 4,
                      shadowColor: Colors.black38,
                      textStyle: const TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.bold,
                        letterSpacing: 2,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(26),
                      ),
                    ),
                    child: const Text('战争开始'),
                  ),
                ),
                const SizedBox(height: 16),
                SizedBox(
                  width: 220,
                  height: 44,
                  child: OutlinedButton.icon(
                    onPressed: _pickPhotoFromGallery,
                    icon: const Icon(Icons.photo_library_outlined, size: 20),
                    label: const Text(
                      '从相册选照片',
                      style: TextStyle(fontSize: 16, letterSpacing: 1),
                    ),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white70,
                      side: const BorderSide(color: Colors.white30),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(22),
                      ),
                    ),
                  ),
                ),
                SizedBox(height: 8 + bottomInset),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildReady() {
    return Stack(
      children: [
        // Camera preview
        if (_cameraReady && _cameraService.controller != null)
          CameraViewfinder(controller: _cameraService.controller!)
        else
          const Center(child: Text('摄像头未就绪')),

        // Status overlay at top
        Positioned(
          top: 48,
          left: 0,
          right: 0,
          child: Center(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
              decoration: BoxDecoration(
                color: Colors.black54,
                borderRadius: BorderRadius.circular(20),
              ),
              child: const Text(
                AppConstants.promptReady,
                style: TextStyle(
                  fontSize: 20,
                  color: Colors.white,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ),
        ),

        

        // Instruction overlay - now auto-detection
        Positioned(
          bottom: 120,
          left: 0,
          right: 0,
          child: Center(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              decoration: BoxDecoration(
                color: Colors.black45,
                borderRadius: BorderRadius.circular(12),
              ),
              child: const Text(
                '将两颗棋子置于镜头上方\n系统将自动识别',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 16, color: Colors.white70),
              ),
            ),
          ),
        ),

        // Detection status indicator - 更明显的大尺寸显示
        Positioned(
          top: 100,
          left: 0,
          right: 0,
          child: Center(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
              decoration: BoxDecoration(
                color: _detectionController.detectionCount > 0 ? Colors.green : Colors.black.withValues(alpha: 0.6),
                borderRadius: BorderRadius.circular(24),
                border: Border.all(
                  color: _detectionController.detectionCount > 0 ? Colors.lightGreen : Colors.white24,
                  width: 2,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // 旋转动画图标
                  if (_detectionController.detectionCount == 0)
                    const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        valueColor: AlwaysStoppedAnimation<Color>(Colors.white70),
                      ),
                    )
                  else
                    const Icon(Icons.check_circle, size: 22, color: Colors.white),
                  const SizedBox(width: 10),
                  Text(
                    _detectionController.detectionCount > 0 
                      ? '🎯 已检测到棋子 (${_detectionController.detectionCount}/2)' 
                      : '🔍 等待棋子放入...',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w500,
                      color: Colors.white,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),

        // 调试信息：显示检测帧和亮度数据
        if (_detectionController.lastDetectionFrame != null)
          Positioned(
            top: 160,
            left: 16,
            child: Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.7),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  // 检测帧缩略图
                  SizedBox(
                    width: 80,
                    height: 60,
                    child: Image.file(
                      File(_detectionController.lastDetectionFrame!),
                      fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) => const Center(
                        child: Icon(Icons.broken_image, color: Colors.grey, size: 30),
                      ),
                    ),
                  ),
                  const SizedBox(height: 4),
                  // 亮度数据
                  Text(
                    _detectionController.lastDarkPixelRatio != null 
                      ? '中央暗占比:${(_detectionController.lastDarkPixelRatio! * 100).toStringAsFixed(1)}%'
                      : '--',
                    style: TextStyle(
                      fontSize: 10,
                      color: _detectionController.lastDarkPixelRatio != null && _detectionController.lastDarkPixelRatio! > 0.55
                        ? Colors.green 
                        : Colors.white70,
                    ),
                  ),
                  Text(
                    _detectionController.lastChangeAmount != null
                      ? '全局亮度:${(_detectionController.lastChangeAmount! * 255).toStringAsFixed(0)}'
                      : '--',
                    style: TextStyle(
                      fontSize: 10,
                      color: _detectionController.lastChangeAmount != null && _detectionController.lastChangeAmount! * 255 > 15
                        ? Colors.white70 
                        : Colors.red,
                    ),
                  ),
                ],
              ),
            ),
          ),

        // Call Referee button
        Positioned(
          bottom: 40,
          left: 20,
          child: SizedBox(
            width: 100,
            height: 48,
            child: ElevatedButton.icon(
              onPressed: () => PhotoGallery.showAllDebugPhotos(
                  context, _detectionController, _refereeRunner.debugPhotos, _galleryPageNotifier),
              icon: const Icon(Icons.photo_library, size: 20),
              label: const Text('相册', style: TextStyle(fontSize: 16)),
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.blue.shade600,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(24),
                ),
              ),
            ),
          ),
        ),
        
        // 战争结束 button
        Positioned(
          bottom: 100,
          left: 20,
          child: SizedBox(
            width: 100,
            height: 40,
            child: ElevatedButton(
              onPressed: _endWar,
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.grey.shade700,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(20),
                ),
              ),
              child: const Text('战争结束', style: TextStyle(fontSize: 14)),
            ),
          ),
        ),
        
        // Debug timing display
        if (_detectionController.detectionTiming != null)
          Positioned(
            bottom: 50,
            right: 20,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: Colors.green.withValues(alpha: 0.8),
                borderRadius: BorderRadius.circular(16),
              ),
              child: Text(
                '检测: ${_detectionController.detectionTiming}',
                style: const TextStyle(fontSize: 12, color: Colors.white),
              ),
            ),
          ),
        
        // Call Referee button
        Positioned(
          bottom: 40,
          right: 20,
          child: SizedBox(
            width: 120,
            height: 56,
            child: ElevatedButton.icon(
              onPressed: _callReferee,
              icon: const Icon(Icons.gavel, size: 28),
              label: const Text('叫杀', style: TextStyle(fontSize: 22)),
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.red.shade600,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(28),
                ),
                elevation: 6,
              ),
            ),
          ),
        ),

        // 导出调试日志
        Positioned(
          bottom: 108,
          right: 20,
          child: SizedBox(
            width: 100,
            height: 40,
            child: ElevatedButton.icon(
              onPressed: _exportDebugLog,
              icon: const Icon(Icons.bug_report, size: 16),
              label: const Text('日志', style: TextStyle(fontSize: 14)),
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.orange.shade700,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(20),
                ),
              ),
            ),
          ),
        ),

        // Error message
        if (_refereeRunner.errorMessage != null)
          Positioned(
            top: 100,
            left: 16,
            right: 16,
            child: Material(
              color: Colors.transparent,
              child: Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.red.shade700,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  _refereeRunner.errorMessage!,
                  style: const TextStyle(color: Colors.white, fontSize: 16),
                  textAlign: TextAlign.center,
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildCapturing() {
    return Stack(
      children: [
        if (_cameraReady && _cameraService.controller != null)
          CameraViewfinder(controller: _cameraService.controller!)
        else
          const Center(child: Text('摄像头未就绪')),
        Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(Icons.flash_on, size: 64, color: Colors.yellow),
              const SizedBox(height: 16),
              const Text(
                '正在拍照…',
                style: TextStyle(fontSize: 24, color: Colors.white),
              ),
              if (_refereeRunner.processingStep.isNotEmpty) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  decoration: BoxDecoration(
                    color: Colors.black54,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    _refereeRunner.processingStep,
                    style: const TextStyle(fontSize: 14, color: Colors.amber),
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildProcessing() {
    return Container(
      color: Colors.black87,
      child: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const CircularProgressIndicator(color: Colors.amber),
            const SizedBox(height: 24),
            const Text(
              '正在识别…',
              style: TextStyle(fontSize: 24, color: Colors.white),
            ),
            if (_refereeRunner.processingStep.isNotEmpty) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                decoration: BoxDecoration(
                  color: Colors.black54,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  _refereeRunner.processingStep,
                  style: const TextStyle(fontSize: 16, color: Colors.amber),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildResult() {
    if (_refereeRunner.lastResult == null) return const SizedBox.shrink();
    return ResultOverlay(
      result: _refereeRunner.lastResult!,
      onContinue: () => _continuePlaying(afterRound: true),
      onEndGame: () {
        setState(() => _refereeRunner.state = AppState.gameOver);
      },
    );
  }

  Widget _buildGameOver() {
    // 游戏结束画面
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Colors.red.shade900,
            Colors.red.shade700,
          ],
        ),
      ),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(Icons.flag, size: 72, color: Colors.white),
              const SizedBox(height: 24),
              Text(
                '游戏结束！',
                style: TextStyle(
                  fontSize: 40,
                  fontWeight: FontWeight.bold,
                  color: Colors.yellow.shade300,
                ),
              ),
              const SizedBox(height: 16),
              Text(
                _refereeRunner.lastResult?.announcement ?? '游戏已结束',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 24,
                  color: Colors.white,
                  height: 1.5,
                ),
              ),
              const SizedBox(height: 48),
              SizedBox(
                width: 220,
                height: 52,
                child: ElevatedButton.icon(
                  onPressed: _goToReview,
                  icon: const Icon(Icons.history, size: 24),
                  label: const Text('复盘查看', style: TextStyle(fontSize: 20)),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.white,
                    foregroundColor: Colors.red.shade800,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(26),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              TextButton(
                onPressed: _exitGame,
                child: const Text(
                  '退出游戏',
                  style: TextStyle(fontSize: 18, color: Colors.white70),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 战争照片全屏查看页面
class _WarPhotosScreen extends StatelessWidget {
  final List<String> photos;
  
  const _WarPhotosScreen({required this.photos});
  
  @override
  Widget build(BuildContext context) {
    if (photos.isEmpty) {
      return Scaffold(
        appBar: AppBar(title: const Text('战争照片')),
        body: const Center(child: Text('暂无照片')),
      );
    }
    
    return Scaffold(
      appBar: AppBar(title: Text('战争照片 (${photos.length}张)')),
      body: GridView.builder(
        padding: const EdgeInsets.all(8),
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 3,
          crossAxisSpacing: 4,
          mainAxisSpacing: 4,
        ),
        itemCount: photos.length,
        itemBuilder: (context, index) {
          return GestureDetector(
            onTap: () => _showFullScreen(context, index),
            child: Stack(
              fit: StackFit.expand,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: Image.file(
                    File(photos[index]),
                    fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) => Container(
                      color: Colors.grey[200],
                      child: const Center(child: Icon(Icons.broken_image)),
                    ),
                  ),
                ),
                Positioned(
                  right: 4, bottom: 4,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.6),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      '${index + 1}',
                      style: const TextStyle(color: Colors.white, fontSize: 11),
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
  
  void _showFullScreen(BuildContext context, int initialIndex) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => _PhotoSwipeView(photos: photos, initialIndex: initialIndex),
      ),
    );
  }
}

/// 照片滑动查看页面
class _PhotoSwipeView extends StatefulWidget {
  final List<String> photos;
  final int initialIndex;
  
  const _PhotoSwipeView({required this.photos, required this.initialIndex});
  
  @override
  State<_PhotoSwipeView> createState() => _PhotoSwipeViewState();
}

class _PhotoSwipeViewState extends State<_PhotoSwipeView> {
  late PageController _controller;
  late int _currentIndex;
  
  @override
  void initState() {
    super.initState();
    _currentIndex = widget.initialIndex;
    _controller = PageController(initialPage: widget.initialIndex);
  }
  
  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }
  
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Text('${_currentIndex + 1}/${widget.photos.length}'),
      ),
      body: PageView.builder(
        controller: _controller,
        itemCount: widget.photos.length,
        onPageChanged: (index) => setState(() => _currentIndex = index),
        itemBuilder: (context, index) {
          return InteractiveViewer(
            child: Center(
              child: Image.file(
                File(widget.photos[index]),
                fit: BoxFit.contain,
                errorBuilder: (_, __, ___) => const Center(
                  child: Icon(Icons.broken_image, color: Colors.white, size: 48),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
