import 'dart:async';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../models/battle_result.dart';
import '../models/piece.dart';
import '../models/piece_color.dart';
import '../services/camera_service.dart';
import '../services/color_detector.dart';
import '../services/history_service.dart';
import '../services/ocr_service.dart';
import '../services/rectangle_detector.dart';
import '../services/referee_service.dart';
import '../services/tts_service.dart';
import '../utils/constants.dart';
import '../utils/rank_mapping.dart';
import '../widgets/camera_viewfinder.dart';
import '../widgets/result_overlay.dart';

/// App state machine states
enum AppState { welcome, ready, capturing, processing, resultDisplay, gameOver }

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
  final RefereeService _refereeService = RefereeService();
  final TtsService _ttsService = TtsService();
  final HistoryService _historyService = HistoryService.instance;

  BattleResult? _lastResult;
  String? _errorMessage;
  bool _cameraReady = false;
  bool _detecting = false; // 检测中状态
  int _detectionCount = 0; // 连续检测到目标的次数

  Timer? _detectionTimer;
  DateTime? _lastDetectionTime;

  @override
  void initState() {
    super.initState();
    _sayWelcome();
  }

  Future<void> _sayWelcome() async {
    await _ttsService.speak(AppConstants.welcomeSpeech);
  }

  Future<void> _startGame() async {
    final success = await _cameraService.init();
    if (!mounted) return;
    if (success) {
      setState(() => _cameraReady = true);
      await Future.delayed(const Duration(milliseconds: 500));
      if (!mounted) return;
      setState(() => _state = AppState.ready);
      // 开始自动检测
      _startAutoDetection();
    } else {
      setState(() => _errorMessage = '无法启动摄像头，请检查权限设置');
    }
  }

  /// 开始自动检测 - 预览时持续检测两个矩形 (每秒检测一次)
  void _startAutoDetection() {
    // 每1秒检测一次，给相机时间恢复
    _detectionTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      _processDetectionFrame();
    });
    debugPrint('Auto detection started (1s interval)');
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
      // 拍照用于检测
      final imagePath = await _cameraService.captureFrame();
      if (imagePath == null) {
        debugPrint('Failed to capture frame for detection');
        return;
      }

      // 用OCR检测是否有两个文字区域
      final result = await _rectangleDetector.detectFromPath(imagePath);
      
      if (result != null && result.hasTwoSimilarRectangles) {
        _detectionCount++;
        debugPrint('Detection: $_detectionCount / 3');
        
        if (_detectionCount >= 3) {
          // 连续3次检测到目标，触发识别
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

  /// 自动触发捕获流程
  void _triggerAutoCapture() {
    if (_state == AppState.ready) {
      _callReferee();
    }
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

      await Future.delayed(const Duration(milliseconds: 300));

      // 步骤 2: 拍照
      setState(() => _processingStep = '2. 拍照中');
      debugPrint('=== Step 2: About to take picture ===');
      String? imagePath;
      try {
        imagePath = await _cameraService.takePicture();
        debugPrint('takePicture result: $imagePath');
        if (imagePath == null) {
          debugPrint('ERROR: imagePath is null!');
        }
      } catch (e, st) {
        debugPrint('takePicture EXCEPTION: $e\n$st');
        debugPrint('takePicture exception: $e\n$st');
        setState(() => _errorMessage = '拍照失败: $e');
        setState(() => _state = AppState.ready);
        return;
      }

      // 步骤 3: 关闭闪光灯
      setState(() => _processingStep = '3. 关闭闪光灯');
      debugPrint('=== Step 3: About to turn off flash ===');
      try {
        await _cameraService.turnOff();
        debugPrint('Flash turned off successfully');
      } catch (e, st) {
        debugPrint('turnOff EXCEPTION: $e\n$st');
      }

      if (imagePath == null) {
      if (!mounted) return;
      setState(() {
        _errorMessage = '拍照失败，请重试';
        _state = AppState.ready;
      });
      return;
    }

    setState(() {
      _state = AppState.processing;
      _processingStep = '4. 正在识别文字 (OCR)';
    });

    debugPrint('=== Step 4: About to run OCR ===');
    debugPrint('imagePath before OCR: $imagePath');

    // Run OCR
    debugPrint('Starting OCR on: $imagePath');
    List<dynamic> results = [];
    try {
      results = await _ocrService.processImage(imagePath);
      debugPrint('OCR completed, found ${results.length} text blocks');
    } catch (e, st) {
      debugPrint('OCR exception: $e\n$st');
      setState(() => _errorMessage = 'OCR失败: $e');
      setState(() => _state = AppState.ready);
      return;
    }

    setState(() => _processingStep = '5. 分析颜色');
    debugPrint('=== Step 5: Results count: ${results.length} ===');
    if (results.length < 2) {
      if (!mounted) return;
      setState(() {
        _errorMessage = '未能识别到两个棋子，请确保两个棋子在镜头范围内';
        _state = AppState.ready;
      });
      return;
    }

    // Take the two largest text blocks (by area)
    final sorted = List.from(results)
      ..sort((a, b) {
        final areaA = a.boundingBox.width * a.boundingBox.height;
        final areaB = b.boundingBox.width * b.boundingBox.height;
        return areaB.compareTo(areaA);
      });
    final piece1Block = sorted[0];
    final piece2Block = sorted[1];

    // Map text to rank
    final rank1 = RankMapping.fromText(piece1Block.text);
    final rank2 = RankMapping.fromText(piece2Block.text);

    // Detect colors - 使用真实颜色检测
    setState(() => _processingStep = '6. 检测棋子颜色');
    PieceColor color1 = PieceColor.unknown;
    PieceColor color2 = PieceColor.unknown;
    try {
      color1 = await _colorDetector.analyzeColor(imagePath, piece1Block.boundingBox);
      color2 = await _colorDetector.analyzeColor(imagePath, piece2Block.boundingBox);
      debugPrint('Color1: $color1, Color2: $color2');
    } catch (e, st) {
      debugPrint('Color detect error: $e\n$st');
      // 检测失败时使用默认值
      color1 = PieceColor.red;
      color2 = PieceColor.blue;
    }

    final piece1 = Piece(
      chineseChar: piece1Block.text,
      rank: rank1,
      color: color1,
    );
    final piece2 = Piece(
      chineseChar: piece2Block.text,
      rank: rank2,
      color: color2,
    );

    // Judge
    setState(() => _processingStep = '7. 裁决胜负');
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

  void _continuePlaying() {
    setState(() {
      _state = AppState.ready;
      _lastResult = null;
      _detectionCount = 0;
    });
    // 重新开始自动检测
    _startAutoDetection();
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

        // Detection status indicator
        Positioned(
          top: 100,
          left: 0,
          right: 0,
          child: Center(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: _detectionCount > 0 ? Colors.green : Colors.black54,
                borderRadius: BorderRadius.circular(16),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    _detectionCount > 0 ? Icons.check_circle : Icons.radar,
                    size: 16,
                    color: _detectionCount > 0 ? Colors.white : Colors.white70,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    _detectionCount > 0 
                      ? '已检测到棋子...' 
                      : '自动检测中',
                    style: TextStyle(
                      fontSize: 14,
                      color: _detectionCount > 0 ? Colors.white : Colors.white70,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),

        // Call Referee button
        Positioned(
          bottom: 40,
          left: 0,
          right: 0,
          child: Center(
            child: SizedBox(
              width: 140,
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
