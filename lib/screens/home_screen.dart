import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import '../models/battle_result.dart';
import '../models/piece.dart';
import '../models/piece_color.dart';
import '../models/rank.dart';
import '../services/camera_service.dart';
import '../services/center_detector.dart';
import '../services/color_detector.dart';
import '../services/contour_detector.dart';
import '../services/history_service.dart';
import '../services/ocr_service.dart';
import '../services/rectangle_detector.dart';
import '../services/referee_service.dart';
import '../services/tts_service.dart';
import '../utils/constants.dart';
import '../utils/rank_mapping.dart';
import '../widgets/camera_viewfinder.dart';
import '../widgets/result_overlay.dart';

/// 识别出的棋子（临时结构）
class _RecognizedPiece {
  final String text;
  final Rank rank;
  final PieceColor color;
  final String imagePath;

  _RecognizedPiece({
    required this.text,
    required this.rank,
    required this.color,
    required this.imagePath,
  });
}

/// App state machine states
enum AppState { welcome, ready, capturing, processing, resultDisplay, gameOver, debugReview }

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  AppState _state = AppState.welcome;
  final CameraService _cameraService = CameraService.instance;
  final OcrService _ocrService = OcrService();
  final ColorDetector _colorDetector = ColorDetector();
  final RectangleDetector _rectangleDetector = RectangleDetector();
  final ContourDetector _contourDetector = ContourDetector();
  final CenterDetector _centerDetector = CenterDetector();
  final RefereeService _refereeService = RefereeService();
  final TtsService _ttsService = TtsService();
  final HistoryService _historyService = HistoryService.instance;

  BattleResult? _lastResult;
  String? _errorMessage;
  bool _cameraReady = false;
  bool _detecting = false; // 检测中状态
  int _detectionCount = 0; // 连续检测到目标的次数
  bool _cooldown = false; // 触发后冷却

  // 调试：存储拍摄的照片路径，用于显示实际拍摄效果
  List<String> _debugPhotos = [];
  
  // 调试：存储所有历史照片（检测+识别）
  List<String> _allDebugPhotos = [];
  String? _detectionTiming; // 检测用时
  
  // 调试：存储检测帧图像，用于显示检测到了什么
  String? _lastDetectionFrame;
  String? _referenceFramePath; // 参考帧（净空照）
  double? _lastDarkPixelRatio;
  double? _lastChangeAmount;
  final ValueNotifier<int> _galleryPageNotifier = ValueNotifier<int>(0);

  Timer? _detectionTimer;
  DateTime? _lastDetectionTime;
  DateTime? _detectionStartTime;
  bool _isCapturingFrame = false; // 防止检测帧拍照重叠

  @override
  void initState() {
    super.initState();
    _sayWelcome();
  }

  Future<void> _sayWelcome() async {
    await _ttsService.speak(AppConstants.welcomeSpeech);
  }

  
  
  Future<void> _startGame() async {
    // 启用屏幕常亮，防止手机休眠
    await WakelockPlus.enable();
    
    final success = await _cameraService.init();
    if (!mounted) return;
    if (success) {
      setState(() => _cameraReady = true);
      await Future.delayed(const Duration(milliseconds: 500));
      if (!mounted) return;
      setState(() => _state = AppState.ready);
      // 语音提示用户倒扣手机（摄像头朝上）
      await _ttsService.speak(AppConstants.ttsFlipPhone);
      // 等2秒让用户完成倒扣动作，然后拍净空照（天花板/天空）
      await Future.delayed(const Duration(seconds: 2));
      if (!mounted) return;
      // 开始自动检测（先拍净空照作为参考帧）
      _startAutoDetection();
    } else {
      setState(() => _errorMessage = '无法启动摄像头，请检查权限设置');
    }
  }

  /// 开始自动检测 - 链式调度，上一帧处理完才排下一帧
  /// 先拍一张参考帧，之后通过对比中心区域变化检测棋子
  void _startAutoDetection() {
    _detectionStartTime = DateTime.now();
    _detectionCount = 0;
    _isCapturingFrame = false;
    _centerDetector.clearReference();
    debugPrint('Detection started at: $_detectionStartTime');
    // 先拍参考帧
    _takeReferenceFrame();
  }

  /// 拍参考帧（净空背景），然后开启检测循环
  Future<void> _takeReferenceFrame() async {
    if (_state != AppState.ready) return;
    try {
      _isCapturingFrame = true;
      // 确保闪光灯关闭（避免上次残留）
      try { await _cameraService.turnOff(); } catch (_) {}
      await Future.delayed(const Duration(milliseconds: 100));
      
      debugPrint('Taking reference frame...');
      final imagePath = await _cameraService.captureFrame();
      if (imagePath == null) {
        debugPrint('Failed to capture reference frame');
        _isCapturingFrame = false;
        // 重试一次
        _scheduleNextDetection(phase: 'retry_reference');
        return;
      }
      _referenceFramePath = imagePath; // 保存供调试查看
      final ok = await _centerDetector.setReferenceFromPath(imagePath);
      if (ok) {
        debugPrint('Reference frame set, starting detection chain');
        await _ttsService.speak(AppConstants.ttsCharge);
      } else {
        debugPrint('Failed to set reference, starting anyway (fallback mode)');
      }
    } catch (e, st) {
      debugPrint('Reference frame error: $e\n$st');
    } finally {
      _isCapturingFrame = false;
      // 参考帧拍完开始真正检测
      _scheduleNextDetection();
    }
  }

  /// 调度下一帧检测
  void _scheduleNextDetection({String phase = 'detect'}) {
    if (_state != AppState.ready) {
      if (phase == 'retry_reference') {
        // 重试参考帧
        _detectionTimer = Timer(const Duration(milliseconds: 500), () {
          _takeReferenceFrame();
        });
      }
      return;
    }
    // 上一帧处理完等 200ms 再拍下一帧，避免摄像头忙碌
    _detectionTimer = Timer(const Duration(milliseconds: 200), () {
      _processDetectionFrame();
    });
  }

  /// 停止自动检测
  void _stopAutoDetection() {
    _detectionTimer?.cancel();
    _detectionTimer = null;
    _isCapturingFrame = false;
    debugPrint('Auto detection stopped');
  }

  /// 处理每一帧进行检测
  Future<void> _processDetectionFrame() async {
    if (_state != AppState.ready) return;

    try {
      _isCapturingFrame = true;
      // 拍照用于检测
      final imagePath = await _cameraService.captureFrame();
      if (imagePath == null) {
        debugPrint('Failed to capture frame for detection');
        _isCapturingFrame = false;
        _scheduleNextDetection();
        return;
      }

      // 保存检测帧用于调试显示
      _lastDetectionFrame = imagePath;
      
      // 中心遮挡检测：判断镜头中央是否被棋子遮挡
      final result = await _centerDetector.detectFromPath(imagePath);
      
      // 保存检测数据用于UI显示
      if (result != null) {
        _lastDarkPixelRatio = result.changedRatio; // 改为变化比例
        _lastChangeAmount = result.overallAvgBrightness / 255.0;
      }
      
      // 触发UI刷新显示检测信息
      if (mounted) setState(() {});
      
      // 变化检测判定：中心区域与参考帧有明显差异 → 有棋子
      if (result != null && result.objectDetected) {
        debugPrint(
          'ChangeDetection: changed=${result.changedRatio.toStringAsFixed(3)} '
          'avgChange=${result.avgChange.toStringAsFixed(1)} '
          'dark=${result.centerDarkRatio.toStringAsFixed(2)} '
          '→ DETECTED'
        );
        debugPrint('Object detected in center, triggering capture!');
        _stopAutoDetection();
        _triggerAutoCapture();
        return; // 不继续调度
      } else if (result != null && _centerDetector.hasReference) {
        // 没检测到，打印调试信息（每5帧一次，减少日志量）
        _detectionCount++;
        if (_detectionCount % 5 == 0) {
          debugPrint(
            'ChangeDetection: clear (changed=${result.changedRatio.toStringAsFixed(3)} '
            'avgChange=${result.avgChange.toStringAsFixed(1)})'
          );
        }
      }
    } catch (e, st) {
      debugPrint('Detection frame error: $e\n$st');
    } finally {
      _isCapturingFrame = false;
      // 如果还没触发捕获，继续调度下一帧
      if (_state == AppState.ready) {
        _scheduleNextDetection();
      }
    }
  }

  bool _isCapturing = false; // 防止重复触发

  /// 自动触发捕获流程
  void _triggerAutoCapture() {
    // 只有在ready状态且没有正在捕获且不在冷却期时才触发
    if (_state != AppState.ready || _isCapturing || _cooldown) {
      debugPrint('_triggerAutoCapture blocked: state=$_state, _isCapturing=$_isCapturing, _cooldown=$_cooldown');
      return;
    }
    _isCapturing = true;
    _cooldown = true; // 触发后进入冷却
    
    // 计算检测用时
    if (_detectionStartTime != null) {
      final duration = DateTime.now().difference(_detectionStartTime!);
      _detectionTiming = '${duration.inSeconds}秒${duration.inMilliseconds % 1000}毫秒';
      debugPrint('Detection took: $_detectionTiming');
      // 语音播报检测用时
      _ttsService.speak('检测成功，用时 ${duration.inSeconds} 秒');
    }
    
    debugPrint('_triggerAutoCapture started');
    
    // 冷却2秒后清除
    Future.delayed(const Duration(seconds: 2), () {
      _cooldown = false;
      debugPrint('_triggerAutoCapture cooldown cleared');
    });
    
    _callReferee().then((_) {
      _isCapturing = false;
      debugPrint('_triggerAutoCapture finished');
    }).catchError((_) {
      _isCapturing = false;
    });
  }

  // 当前处理步骤
  String _processingStep = '';

  Future<void> _callReferee() async {
    if (_state != AppState.ready) return;
    // 停止自动检测
    _stopAutoDetection();
    setState(() {
      _state = AppState.capturing;
      _errorMessage = null;
      _processingStep = '';
    });

    try {
      // 步骤 1: 闪光灯
      setState(() => _processingStep = '1. 打开闪光灯');
      try {
        final ok = await _cameraService.turnOn();
        debugPrint('turnOn result: $ok');
      } catch (e, st) {
        debugPrint('turnOn exception: $e\n$st');
        setState(() => _errorMessage = '闪光灯失败: $e');
        setState(() => _state = AppState.ready);
        return;
      }

      // 不需要额外的对焦等待——相机已在预览状态，闪光灯瞬间即可拍照
      // 等待 200ms 让闪光灯稳定即可
      await Future.delayed(const Duration(milliseconds: 200));
      debugPrint('Torch stabilized, starting OCR photos');

      // 步骤 2: 连续拍照3次
      setState(() => _processingStep = '2. 拍照中');
      debugPrint('=== Step 2: Taking 3 OCR pictures ===');
      
      // 收集所有照片的识别结果
      List<_RecognizedPiece> allPieces = [];
      int photosWithResults = 0;
      
      for (int i = 0; i < 3; i++) {
        // 等 200ms 间隔
        if (i > 0) {
          await Future.delayed(const Duration(milliseconds: 200));
        }
        debugPrint('Photo[$i]');
        
        // 每次拍照前尝试自动对焦
        try {
          await _cameraService.triggerFocus();
        } catch (_) {}
        
        String? imagePath;
        try {
          imagePath = await _cameraService.takePicture();
          debugPrint('takePicture[$i]: $imagePath');
        } catch (e) {
          debugPrint('takePicture[$i] error: $e');
          continue;
        }
        
        if (imagePath == null) continue;
        
        // 保存照片路径用于调试显示
        _debugPhotos.add(imagePath);
        
        // 对每张照片做OCR
        List<dynamic> ocrResults = [];
        try {
          ocrResults = await _ocrService.processImage(imagePath);
          debugPrint('OCR[$i]: found ${ocrResults.length} blocks');
        } catch (e) {
          debugPrint('OCR[$i] error: $e');
        }
        
        // 对每个文字块检测颜色
        for (final block in ocrResults) {
          try {
            final color = await _colorDetector.analyzeColor(imagePath, block.boundingBox);
            final rank = RankMapping.fromText(block.text);
            if (rank != Rank.unknown) {
              allPieces.add(_RecognizedPiece(
                text: block.text,
                rank: rank,
                color: color,
                imagePath: imagePath,
              ));
              debugPrint('Piece[$i]: ${rank.label} ${color.label}');
            }
          } catch (e) {
            debugPrint('Color detect error: $e');
          }
        }
        
if (ocrResults.isNotEmpty) photosWithResults++;
      }

      debugPrint('Total pieces found: ${allPieces.length} from $photosWithResults photos');
      
      // 输出所有识别到的棋子
      for (final p in allPieces) {
        debugPrint('  - ${p.color.label} ${p.rank.label} (${p.text})');
      }
      
      // 如果没找到任何棋子，显示调试照片并自动重试
      if (allPieces.isEmpty) {
        debugPrint('No pieces found, showing debug photos...');
        
        // 显示调试照片（9宫格形式）- 加安全检查
        if (_debugPhotos.isNotEmpty && mounted) {
          try {
            await _showDebugPhotos();
          } catch (e) {
            debugPrint('Show debug photos failed: $e');
          }
        }
        
        setState(() => _errorMessage = '未能识别，自动重试...');
        setState(() => _state = AppState.ready);
        
        Future.delayed(const Duration(seconds: 1), () {
          if (mounted && _state == AppState.ready) {
            _detectionCount = 0;
            _startAutoDetection();
            if (mounted) setState(() => _errorMessage = null);
          }
        });
        return;
      }
      
      // 拼凑成2个棋子（不同颜色各一个）
      Piece? piece1;
      Piece? piece2;
      
      // 找红色方最高职位
      final redPieces = allPieces.where((p) => p.color == PieceColor.red).toList();
      if (redPieces.isNotEmpty) {
        redPieces.sort((a, b) => b.rank.power.compareTo(a.rank.power));
        piece1 = Piece(
          chineseChar: redPieces[0].text,
          rank: redPieces[0].rank,
          color: redPieces[0].color,
        );
      }
      
      // 找蓝色方最高职位
      final bluePieces = allPieces.where((p) => p.color == PieceColor.blue).toList();
      if (bluePieces.isNotEmpty) {
        bluePieces.sort((a, b) => b.rank.power.compareTo(a.rank.power));
        piece2 = Piece(
          chineseChar: bluePieces[0].text,
          rank: bluePieces[0].rank,
          color: bluePieces[0].color,
        );
      }
      
      // 如果没找到2个棋子，播报已找到的并自动重试
      if (piece1 == null || piece2 == null) {
        // 播报已找到的棋子
        String found = '';
        if (piece1 != null) found += piece1.color.label + piece1.rank.label;
        if (piece2 != null) found += piece2.color.label + piece2.rank.label;
        
        if (found.isNotEmpty) {
          debugPrint('已识别: $found');
          try {
            await _ttsService.speak('已识别 $found');
          } catch (_) {}
        }
        
        debugPrint('拼凑失败: piece1=$piece1, piece2=$piece2');
        setState(() => _errorMessage = '只找到一颗棋子，自动重试...');
        setState(() => _state = AppState.ready);
        
        Future.delayed(const Duration(seconds: 1), () {
          if (mounted && _state == AppState.ready) {
            _detectionCount = 0;
            _startAutoDetection();
            if (mounted) setState(() => _errorMessage = null);
          }
        });
        return;
      }
      
      debugPrint('Pieces: ${piece1.color.label}${piece1.rank.label} vs ${piece2.color.label}${piece2.rank.label}');
      
      // 语音播报识别结果
      final announcement = '${piece1.color.label}${piece1.rank.label} 对 ${piece2.color.label}${piece2.rank.label}';
      debugPrint('Announcing: $announcement');
      try {
        await _ttsService.speak(announcement);
      } catch (_) {}

      // 关闭闪光灯
      debugPrint('=== About to turn off flash ===');
      try {
        await _cameraService.turnOff();
        debugPrint('Flash turned off successfully');
      } catch (e, st) {
        debugPrint('turnOff EXCEPTION: $e\n$st');
      }

    setState(() {
      _state = AppState.processing;
      _processingStep = '4. 分析结果';
    });

    debugPrint('=== Step 4: Pieces assembled from multiple photos ===');

    // 裁决
    setState(() => _processingStep = '5. 裁决胜负');
    final result = _refereeService.judge(piece1, piece2);

    // Save to history
    setState(() => _processingStep = '8. 保存记录');
    await _historyService.addRecord(result);

    // Announce result - 恢复 TTS
    setState(() => _processingStep = '9. 语音播报');
    
    // 检查是否某方已被消灭（通过历史记录）
    final resultAnnouncement = await _checkGameOver(result);
    
    try {
      await _ttsService.speak(resultAnnouncement);
    } catch (e, st) {
      debugPrint('TTS error: $e\n$st');
    }
    debugPrint('After TTS, showing result...');

    if (!mounted) return;
    setState(() {
      _lastResult = result;
      _processingStep = ''; // 清除进度显示
      if (result.isFlagCaptured) {
        _state = AppState.gameOver;
      } else {
        _state = AppState.resultDisplay;
      }
    });

    // 非旗帜捕获时，1秒后自动继续检测
    if (!result.isFlagCaptured) {
      Future.delayed(const Duration(seconds: 1), () {
        if (mounted && _state == AppState.resultDisplay) {
          _continuePlaying();
        }
      });
    }
    } catch (e, stack) {
      debugPrint('_callReferee error: $e\n$stack');
      if (!mounted) return;
      final failedStep = _processingStep.isNotEmpty ? '失败于: $_processingStep' : '';
      setState(() {
        _errorMessage = '处理出错\n$failedStep\n$e';
        _state = AppState.ready;
        _processingStep = '';
      });
    } finally {
      // Ensure flashlight is off
      try { await _cameraService.turnOff(); } catch (_) {}
    }
  }

  /// 显示调试照片（9宫格形式，每张可点击放大）
  Future<void> _showDebugPhotos() async {
    if (!mounted || _debugPhotos.isEmpty) {
      debugPrint('_showDebugPhotos skipped: mounted=$mounted, photos=${_debugPhotos.length}');
      return;
    }
    
    // 关闭闪光灯
    try { await _cameraService.turnOff(); } catch (_) {}
    
    // 显示对话框
    await showDialog(
      context: context,
      barrierDismissible: true,
      builder: (ctx) => AlertDialog(
        title: const Text('调试：实际拍摄照片\n(点击查看大图)'),
        content: SizedBox(
          width: double.maxFinite,
          child: GridView.builder(
            shrinkWrap: true,
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 3,
              crossAxisSpacing: 4,
              mainAxisSpacing: 4,
            ),
            itemCount: _debugPhotos.length,
            itemBuilder: (context, index) {
              return GestureDetector(
                onTap: () {
                  // 点击放大查看
                  showDialog(
                    context: context,
                    builder: (ctx2) => Dialog(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Image.file(
                            File(_debugPhotos[index]),
                            fit: BoxFit.contain,
                          ),
                          Text('第${index + 1}张 (点击关闭)', 
                            style: const TextStyle(fontSize: 14)),
                          TextButton(
                            onPressed: () => Navigator.pop(ctx2),
                            child: const Text('关闭'),
                          ),
                        ],
                      ),
                    ),
                  );
                },
                child: Column(
                  children: [
                    Expanded(
                      child: Image.file(
                        File(_debugPhotos[index]),
                        fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) => const Center(
                          child: Icon(Icons.broken_image, color: Colors.grey),
                        ),
                      ),
                    ),
                    Text(
                      // 前3张是OCR照片，后3张是距离测试
                      index < 3 ? 'OCR照片$index' : '距离${['6cm','8cm','10cm'][index - 3]}',
                      style: const TextStyle(fontSize: 12, color: Colors.amber),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('关闭'),
          ),
        ],
      ),
);
  }
  
  /// 获取照片标签（带 OCR 识别标记）
  String _getPhotoLabel(int index, {required bool hasReference, required bool hasDetection}) {
    int i = index;
    // 参考帧
    if (hasReference) {
      if (i == 0) return '📷 样板（净空）';
      i--;
    }
    // 检测帧
    if (hasDetection) {
      if (i == 0) return '🔍 检测帧';
      i--;
    }
    // OCR照片
    if (i >= 0 && i < 3) {
      return '📸 OCR照片${i + 1}';
    }
    return '照片${index + 1}';
  }

  /// 获取照片的注释信息
  String _getPhotoAnnotation(int index, {required bool hasReference, required bool hasDetection}) {
    int i = index;
    // 参考帧
    if (hasReference) {
      if (i == 0) return '净空样板';
      i--;
    }
    // 检测帧
    if (hasDetection) {
      if (i == 0) {
        final ratio = _lastDarkPixelRatio;
        if (ratio != null) return '变化率 ${(ratio * 100).toStringAsFixed(0)}%';
        return '检测帧';
      }
      i--;
    }
    return '';
  }
  
  /// 显示所有调试照片（参考帧 + 检测帧 + OCR照片），带标记和滚动查看
  Future<void> _showAllDebugPhotos() async {
    final allPhotos = <String>[];
    // 1. 参考帧（净空照）
    if (_referenceFramePath != null) {
      allPhotos.add(_referenceFramePath!);
    }
    // 2. 检测帧
    if (_lastDetectionFrame != null) {
      allPhotos.add(_lastDetectionFrame!);
    }
    // 3. OCR照片
    allPhotos.addAll(_debugPhotos);
    
    if (allPhotos.isEmpty) {
      await showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('相册'),
          content: const Text('暂无照片'),
          actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('关闭'))],
        ),
      );
      return;
    }
    
    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('🖼 拍摄记录 (${_detectionTiming ?? "--"})'),
        content: SizedBox(
          width: double.maxFinite,
          height: MediaQuery.of(context).size.height * 0.65,
          child: GridView.builder(
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 2,
              crossAxisSpacing: 6,
              mainAxisSpacing: 6,
              childAspectRatio: 0.8,
            ),
            itemCount: allPhotos.length,
            itemBuilder: (BuildContext context, int index) {
              final hasRef = _referenceFramePath != null;
              final hasDet = _lastDetectionFrame != null;
              final label = _getPhotoLabel(index, hasReference: hasRef, hasDetection: hasDet);
              final annotation = _getPhotoAnnotation(index, hasReference: hasRef, hasDetection: hasDet);
              return GestureDetector(
                onTap: () => _showPhotoSwipeGallery(context, allPhotos, index),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    // 照片
                    ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: Image.file(
                        File(allPhotos[index]),
                        fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) => Container(
                          color: Colors.grey[200],
                          child: const Center(child: Icon(Icons.broken_image)),
                        ),
                      ),
                    ),
                    // 标记图层
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: Container(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.bottomCenter,
                            end: Alignment.topCenter,
                            colors: [Colors.black.withValues(alpha: 0.7), Colors.transparent],
                          ),
                          borderRadius: const BorderRadius.only(
                            bottomLeft: Radius.circular(8),
                            bottomRight: Radius.circular(8),
                          ),
                        ),
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(label, style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold)),
                            if (annotation.isNotEmpty)
                              Text(annotation, style: const TextStyle(color: Colors.yellow, fontSize: 11)),
                          ],
                        ),
                      ),
                    ),
                    // 照片序号角标
                    Positioned(
                      top: 4,
                      right: 4,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.5),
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
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  /// 左右滑动查看照片大图（PageView）
  void _showPhotoSwipeGallery(BuildContext context, List<String> allPhotos, int initialIndex) {
    final hasRef = _referenceFramePath != null;
    final hasDet = _lastDetectionFrame != null;
    
    showDialog(
      context: context,
      builder: (ctx2) => Dialog(
        insetPadding: const EdgeInsets.all(8),
        child: SizedBox(
          width: double.infinity,
          height: MediaQuery.of(context).size.height * 0.85,
          child: Column(
            children: [
              // 顶部：照片序号/总数 + 标签
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                child: Row(
                  children: [
                    Expanded(
                      child: ValueListenableBuilder<int>(
                        valueListenable: _galleryPageNotifier,
                        builder: (_, page, __) {
                          final label = page >= 0 && page < allPhotos.length
                              ? _getPhotoLabel(page, hasReference: hasRef, hasDetection: hasDet)
                              : '';
                          final annotation = page >= 0 && page < allPhotos.length
                              ? _getPhotoAnnotation(page, hasReference: hasRef, hasDetection: hasDet)
                              : '';
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(label,
                                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
                              if (annotation.isNotEmpty)
                                Text(annotation,
                                  style: const TextStyle(color: Colors.grey, fontSize: 13)),
                            ],
                          );
                        },
                      ),
                    ),
                    Text('${initialIndex + 1} / ${allPhotos.length}',
                      style: const TextStyle(color: Colors.grey)),
                    const SizedBox(width: 8),
                    IconButton(
                      icon: const Icon(Icons.close),
                      onPressed: () => Navigator.pop(ctx2),
                    ),
                  ],
                ),
              ),
              // 主体：PageView 左右滑动
              Expanded(
                child: PageView.builder(
                  controller: PageController(initialPage: initialIndex),
                  onPageChanged: (p) => _galleryPageNotifier.value = p,
                  itemCount: allPhotos.length,
                  itemBuilder: (_, i) {
                    return InteractiveViewer(
                      minScale: 1.0,
                      maxScale: 4.0,
                      child: Center(
                        child: Image.file(
                          File(allPhotos[i]),
                          fit: BoxFit.contain,
                          errorBuilder: (_, __, ___) => const Center(
                            child: Icon(Icons.broken_image, size: 64, color: Colors.grey),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _continuePlaying() {
    setState(() {
      _state = AppState.ready;
      _lastResult = null;
      _detectionCount = 0;
    });
    
    // 中心检测不需要 baseline 重置（无状态算法），只需延迟等待棋子移开
    
    // 延迟0.5秒后再开始检测，给用户时间移开棋子
    Future.delayed(const Duration(milliseconds: 500), () {
      if (mounted && _state == AppState.ready) {
        _startAutoDetection();
        debugPrint('Auto detection restarted after 0.5s delay');
      }
    });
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

  /// 结束战争 - 手动触发游戏结束
  Future<void> _endWar() async {
    // 语音提示
    await _ttsService.speak('友谊第一，比赛第二，纯属游戏，可不要伤感情哟！');
    
    if (!mounted) return;
    
    // 显示选项对话框
    final choice = await showDialog<String>(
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
        _goToReview();
        break;
      case 'continue':
        // 继续游戏，重新开始检测
        _continuePlaying();
        break;
      case 'exit':
        _showExitScreen();
        break;
    }
  }

  /// 检查游戏是否结束（军棋被拔或失败次数）
  Future<String> _checkGameOver(BattleResult result) async {
    String announcement = result.announcement;
    bool warEnded = false;
    String endMessage = '';
    
    try {
      // 1. 检查当前结果是否军棋（军旗）被拔
      if (result.isFlagCaptured && result.loser != null) {
        warEnded = true;
        endMessage = '${result.loser!.color.label}方军棋被拔，战争结束';
        announcement = '${result.loser!.color.label}方军棋被拔，战争结束';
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
            endMessage = '红方全军覆灭，战争结束';
            announcement += '，战争结束';
          } else if (blueLost >= 25) {
            warEnded = true;
            endMessage = '蓝方全军覆灭，战争结束';
            announcement += '，战争结束';
          }
        }
      }
      
      // 播报战争结束
      if (warEnded) {
        await _ttsService.speak(endMessage);
      }
    } catch (e) {
      debugPrint('_checkGameOver error: $e');
    }
    
    return announcement;
  }

  /// 退出游戏 - 显示最终界面和语音
  Future<void> _showExitScreen() async {
    // 语音和界面提示
    await _ttsService.speak('很高兴为你们服务，希望还有这样的机会！');
    
    if (!mounted) return;
    
    // 显示最终界面
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('很高兴为你们服务\n希望还有这样的机会！', 
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 22)),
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
  
  /// 结束游戏 - 手动触发游戏结束（保留兼容性）
  void _endGame() {
    _endWar();
  }

  @override
  void dispose() {
    _stopAutoDetection();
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
      canPop: _state == AppState.welcome,
      onPopInvokedWithResult: (didPop, result) async {
        if (!didPop && _state != AppState.welcome) {
          await _exitGame();
        }
      },
      child: Scaffold(
        body: _buildBody(),
      ),
    );
  }

  Widget _buildBody() {
    switch (_state) {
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
                color: _detectionCount > 0 ? Colors.green : Colors.black.withValues(alpha: 0.6),
                borderRadius: BorderRadius.circular(24),
                border: Border.all(
                  color: _detectionCount > 0 ? Colors.lightGreen : Colors.white24,
                  width: 2,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // 旋转动画图标
                  if (_detectionCount == 0)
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
                    _detectionCount > 0 
                      ? '🎯 已检测到棋子 (${_detectionCount}/2)' 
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
        if (_lastDetectionFrame != null)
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
                      File(_lastDetectionFrame!),
                      fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) => const Center(
                        child: Icon(Icons.broken_image, color: Colors.grey, size: 30),
                      ),
                    ),
                  ),
                  const SizedBox(height: 4),
                  // 亮度数据
                  Text(
                    _lastDarkPixelRatio != null 
                      ? '中央暗占比:${(_lastDarkPixelRatio! * 100).toStringAsFixed(1)}%'
                      : '--',
                    style: TextStyle(
                      fontSize: 10,
                      color: _lastDarkPixelRatio != null && _lastDarkPixelRatio! > 0.55
                        ? Colors.green 
                        : Colors.white70,
                    ),
                  ),
                  Text(
                    _lastChangeAmount != null
                      ? '全局亮度:${(_lastChangeAmount! * 255).toStringAsFixed(0)}'
                      : '--',
                    style: TextStyle(
                      fontSize: 10,
                      color: _lastChangeAmount != null && _lastChangeAmount! * 255 > 15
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
              onPressed: () => _showAllDebugPhotos(),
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
        if (_detectionTiming != null)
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
                '检测: $_detectionTiming',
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

        // Error message
        if (_errorMessage != null)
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
                  _errorMessage!,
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
              if (_processingStep.isNotEmpty) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  decoration: BoxDecoration(
                    color: Colors.black54,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    _processingStep,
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
            if (_processingStep.isNotEmpty) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                decoration: BoxDecoration(
                  color: Colors.black54,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  _processingStep,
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
    if (_lastResult == null) return const SizedBox.shrink();
    return ResultOverlay(
      result: _lastResult!,
      onContinue: _continuePlaying,
      onEndGame: () {
        setState(() => _state = AppState.gameOver);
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
                _lastResult?.announcement ?? '游戏已结束',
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
