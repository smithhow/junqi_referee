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
  double? _lastDarkPixelRatio;
  double? _lastChangeAmount;

  Timer? _detectionTimer;
  DateTime? _lastDetectionTime;
  DateTime? _detectionStartTime;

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
      // 语音提示开始检测
      await _ttsService.speak('开始检测，请将棋子靠近镜头');
      // 开始自动检测
      _startAutoDetection();
    } else {
      setState(() => _errorMessage = '无法启动摄像头，请检查权限设置');
    }
  }

  /// 开始自动检测 - 预览时持续检测 (每0.5秒一次)
  void _startAutoDetection() {
    _detectionStartTime = DateTime.now();
    debugPrint('Detection started at: $_detectionStartTime');
    
    // 每0.5秒检测一次，加快响应
    _detectionTimer = Timer.periodic(const Duration(milliseconds: 500), (_) {
      _processDetectionFrame();
    });
    debugPrint('Auto detection started (0.5s interval)');
  }

  /// 停止自动检测
  void _stopAutoDetection() {
    _detectionTimer?.cancel();
    _detectionTimer = null;
    debugPrint('Auto detection stopped');
  }

  /// 处理每一帧进行检测
  Future<void> _processDetectionFrame() async {
    if (_state != AppState.ready) return;

    // 限制检测频率
    final now = DateTime.now();
    if (_lastDetectionTime != null &&
        now.difference(_lastDetectionTime!).inMilliseconds < 1000) {
      return;
    }
    _lastDetectionTime = now;

    try {
      // 拍照用于检测（不打开闪光灯，避免引人注意）
      final imagePath = await _cameraService.captureFrame();
      if (imagePath == null) {
        debugPrint('Failed to capture frame for detection');
        return;
      }

      // 保存检测帧用于调试显示
      _lastDetectionFrame = imagePath;
      
      // 用轮廓检测（不依赖文字，黑暗中也能工作）
      final result = await _contourDetector.detectFromPath(imagePath);
      
      // 保存检测数据用于UI显示
      if (result != null) {
        _lastDarkPixelRatio = result.darkPixelRatio;
        _lastChangeAmount = result.changeAmount;
      }
      
      // 触发UI刷新显示检测信息
      if (mounted) setState(() {});
      
      // 使用 hasTwoSimilarRegions 判断，连续4次检测到才触发（减少误报）
      if (result != null && result.hasTwoSimilarRegions) {
        _detectionCount++;
        debugPrint('Contour detection: $_detectionCount / 4, regions=${result.regionCount}, hasTwoSimilar=${result.hasTwoSimilarRegions}');
        
        if (_detectionCount >= 4) {
          // 连续4次检测到目标才触发
          debugPrint('Target detected, triggering capture!');
          _stopAutoDetection();
          _triggerAutoCapture();
        }
      } else {
        _detectionCount = 0;
      }
    } catch (e, st) {
      debugPrint('Detection frame error: $e\n$st');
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

      // 等待1秒让LED稳定 + 相机准备好
      await Future.delayed(const Duration(milliseconds: 1000));
      
      // 等待2秒让相机对焦稳定（总共3秒）
      await Future.delayed(const Duration(milliseconds: 2000));
      debugPrint('Focus stabilization wait complete (3s total)');

      // 步骤 2: 拍照3次，分别在不同时间点拍摄，利用余辉/渐稳效应
      // 先拍OCR照片，此时相机已对焦稳定
      setState(() => _processingStep = '2. 拍照中 (3张)');
      debugPrint('=== Step 2: Taking 3 OCR pictures at different times ===');
      
      // 收集所有照片的识别结果
      List<_RecognizedPiece> allPieces = [];
      int photosWithResults = 0;
      
      for (int i = 0; i < 3; i++) {
        // OCR拍照时机缩短：从800/1400/2000ms改为400/800/1200ms
        // 闪光灯总时长从2秒缩短到1.2秒
        if (i == 0) {
          await Future.delayed(const Duration(milliseconds: 400));
        } else {
          await Future.delayed(const Duration(milliseconds: 400));
        }
        debugPrint('Photo[$i] taken at ${400 + i * 400}ms after torch on');
        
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
      
      // 步骤 3: 在不同距离拍照（OCR完成后，相机已稳定）
      setState(() => _processingStep = '3. 不同距离拍照');
      debugPrint('=== Step 3: Taking photos at different distances ===');
      
      // 距离6cm (较近，对焦较弱)
      await _ttsService.speak('距离6厘米');
      await Future.delayed(const Duration(milliseconds: 700));
      String? photo6cm = await _cameraService.takePicture();
      if (photo6cm != null) {
        _debugPhotos.add(photo6cm);
        debugPrint('Distance photo 6cm: $photo6cm');
      }
      
      // 距离8cm (最佳距离)
      await _ttsService.speak('距离8厘米');
      await Future.delayed(const Duration(milliseconds: 500));
      String? photo8cm = await _cameraService.takePicture();
      if (photo8cm != null) {
        _debugPhotos.add(photo8cm);
        debugPrint('Distance photo 8cm: $photo8cm');
      }
      
      // 距离10cm (稍远，更清晰)
      await _ttsService.speak('距离10厘米');
      await Future.delayed(const Duration(milliseconds: 500));
      String? photo10cm = await _cameraService.takePicture();
      if (photo10cm != null) {
        _debugPhotos.add(photo10cm);
        debugPrint('Distance photo 10cm: $photo10cm');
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
        
        Future.delayed(const Duration(seconds: 2), () {
          if (mounted && _state == AppState.ready) {
            _detectionCount = 0;
            _contourDetector.resetBaseline();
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
        
        Future.delayed(const Duration(seconds: 2), () {
          if (mounted && _state == AppState.ready) {
            _detectionCount = 0;
            _contourDetector.resetBaseline();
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

      // 步骤 3: 关闭闪光灯
      setState(() => _processingStep = '3. 关闭闪光灯');
      debugPrint('=== Step 3: About to turn off flash ===');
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
    try {
      await _ttsService.speak(result.announcement);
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

    // 非旗帜捕获时，3秒后自动继续检测（用户无法点击按钮）
    if (!result.isFlagCaptured) {
      Future.delayed(const Duration(seconds: 3), () {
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
  
/// 获取照片标签
  String _getPhotoLabel(int index) {
    final isDetectionFrame = index == 0 && _lastDetectionFrame != null;
    if (isDetectionFrame) return '检测帧';
    // 索引1-3是OCR照片, 4-6是距离6/8/10cm
    if (index >= 1 && index <= 3) {
      return 'OCR照片${index - 1}';
    }
    if (index >= 4 && index <= 6) {
      final distances = ['6cm', '8cm', '10cm'];
      return '距离${distances[index - 4]}';
    }
    return '照片$index';
  }
  
  /// 显示所有调试照片（检测帧 + 识别照片）
  Future<void> _showAllDebugPhotos() async {
    final allPhotos = <String>[];
    if (_lastDetectionFrame != null) {
      allPhotos.add(_lastDetectionFrame!);
    }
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
        title: Text('调试相册 (用时: ${_detectionTiming ?? "--"})'),
        content: SizedBox(
          width: double.maxFinite,
          height: 400,
          child: GridView.builder(
            shrinkWrap: true,
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 3,
              crossAxisSpacing: 4,
              mainAxisSpacing: 4,
            ),
            itemCount: allPhotos.length,
            itemBuilder: (BuildContext context, int index) {
              return GestureDetector(
                onTap: () {
                  showDialog(
                    context: context,
                    builder: (ctx2) => Dialog(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Image.file(File(allPhotos[index]), fit: BoxFit.contain),
                          Padding(
                            padding: const EdgeInsets.all(8),
                            child: Text(_getPhotoLabel(index)),
                          ),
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
                      child: Image.file(File(allPhotos[index]), fit: BoxFit.cover),
                    ),
                    Text(_getPhotoLabel(index), style: const TextStyle(fontSize: 10)),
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

  void _continuePlaying() {
    setState(() {
      _state = AppState.ready;
      _lastResult = null;
      _detectionCount = 0;
    });
    
    // 延迟1秒后再重置baseline（实际场景可能需要连续检测）
    Future.delayed(const Duration(seconds: 1), () {
      if (mounted && _state == AppState.ready) {
        _contourDetector.resetBaseline();
        debugPrint('Baseline reset after 1s delay');
      }
    });
    
    // 延迟2秒后再开始检测
    Future.delayed(const Duration(seconds: 2), () {
      if (mounted && _state == AppState.ready) {
        _startAutoDetection();
        debugPrint('Auto detection restarted after 2s delay');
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

  /// 结束游戏 - 手动触发游戏结束
  void _endGame() {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('结束游戏'),
        content: const Text('确定要结束当前游戏吗？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () {
              Navigator.pop(ctx);
              _ttsService.speak('游戏结束');
              setState(() {
                _lastResult = null;
                _state = AppState.gameOver;
              });
            },
            child: const Text('确定'),
          ),
        ],
      ),
    );
  }

  @override
  void dispose() {
    _stopAutoDetection();
    _ocrService.dispose();
    _ttsService.dispose();
    _cameraService.dispose();
    _rectangleDetector.dispose();
    _contourDetector.dispose();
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
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFFFF8F00), Color(0xFFFFC107)],
        ),
      ),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(Icons.gavel, size: 80, color: Colors.white),
              const SizedBox(height: 24),
              const Text(
                '军棋裁判',
                style: TextStyle(
                  fontSize: 42,
                  fontWeight: FontWeight.bold,
                  color: Colors.white,
                ),
              ),
              const SizedBox(height: 16),
              Text(
                AppConstants.welcomeDisplay,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 20,
                  color: Colors.white70,
                  height: 1.5,
                ),
              ),
              const SizedBox(height: 48),
              SizedBox(
                width: 200,
height: 56,
                child: ElevatedButton(
                  onPressed: _startGame,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.white,
                    foregroundColor: Colors.orange.shade800,
                    textStyle: const TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.bold,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(28),
                    ),
                  ),
                  child: const Text('开始游戏'),
                ),
              ),
            ],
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
                      ? '暗像素:${(_lastDarkPixelRatio! * 100).toStringAsFixed(1)}%'
                      : '--',
                    style: const TextStyle(fontSize: 10, color: Colors.white70),
                  ),
                  Text(
                    _lastChangeAmount != null
                      ? '变化:${(_lastChangeAmount! * 100).toStringAsFixed(1)}%'
                      : '--',
                    style: TextStyle(
                      fontSize: 10,
                      color: _lastChangeAmount != null && _lastChangeAmount! > 0.05 
                        ? Colors.green 
                        : Colors.white70,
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
