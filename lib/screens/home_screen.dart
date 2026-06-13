import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:sensors_plus/sensors_plus.dart';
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

  /// 完整颜色分析（含文字色和底色）
  final PieceColorAnalysis colorAnalysis;

  final String imagePath;

  /// OCR识别的边界框位置（用于调试排序和间距）
  final Rect? boundingBox;

  /// 用于区分阵营的侧边颜色（优先用底色）
  PieceColor get sideColor => colorAnalysis.sideColor;

  _RecognizedPiece({
    required this.text,
    required this.rank,
    required this.colorAnalysis,
    required this.imagePath,
    this.boundingBox,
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

  bool _warEnded = false; // 战争结束标记：用于阻止进行中的处理和定时器
  bool _debugMode = true; // 调试模式：颜色无法识别时仍播报文字
  int _consecutiveFailures = 0; // 连续识别失败次数，≥3 时才 TTS 提示调整位置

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

  // 调试日志缓冲区（导出到文件用）
  final List<String> _debugLogLines = [];
  void _log(String msg) {
    debugPrint(msg);
    _debugLogLines.add('[${DateTime.now().toString().substring(11, 23)}] $msg');
  }

  // 翻转感知（sensors_plus 加速度计）
  StreamSubscription<AccelerometerEvent>? _accelerometerSubscription;
  bool _wasFaceDown = false; // 手机是否处于倒扣状态（摄像头朝上）
  DateTime? _lastFlipTime; // 上次翻转检测时间戳（用于防抖）
  int _pickingUpCount = 0; // 持续拾取计数器，避免振动误触发
  int _faceDownCount = 0; // 持续倒扣计数器，避免振动误触发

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
    final clickTime = DateTime.now();
    
    // 启用屏幕常亮，防止手机休眠
    await WakelockPlus.enable();
    
    final success = await _cameraService.init();
    if (!mounted) return;
    if (success) {
      setState(() => _cameraReady = true);
      await Future.delayed(const Duration(milliseconds: 500));
      if (!mounted) return;
      setState(() => _state = AppState.ready);
      _warEnded = false; // 重置战争结束标记
      _allDebugPhotos = []; // 清空上一轮战争的历史照片
      await _historyService.clearAll(); // 清空上一轮战争的历史记录
      _wasFaceDown = false; // 重置翻转感知状态
      _lastFlipTime = null;
      _pickingUpCount = 0;
      _initFlipDetection(); // 启动加速度计监测手机翻转
      // 语音提示用户倒扣手机（摄像头朝上）
      await _ttsService.speak(AppConstants.ttsFlipPhone);
      // 确保从点击"战争开始"到拍净空照大约3秒，给用户倒扣手机的时间
      final elapsed = DateTime.now().difference(clickTime).inMilliseconds;
      final remaining = 3000 - elapsed;
      if (remaining > 100) {
        await Future.delayed(Duration(milliseconds: remaining));
      }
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
    if (_warEnded) return;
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
      _allDebugPhotos.add(imagePath); // 保存到战争历史照片
      final ok = await _centerDetector.setReferenceFromPath(imagePath);
      if (ok) {
        debugPrint('Reference frame set, starting detection chain');
        // 等待摄像头曝光参数稳定（AE/AF收敛），
        // 避免首帧与参考帧因自动曝光/对焦调整产生差异而导致误检测
        await Future.delayed(const Duration(milliseconds: 400));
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
    if (_warEnded || _state != AppState.ready) {
      if (phase == 'retry_reference') {
        // 重试参考帧
        _detectionTimer = Timer(const Duration(milliseconds: 500), () {
          _takeReferenceFrame();
        });
      }
      return;
    }
    // 上一帧处理完等 150ms 再拍下一帧，避免摄像头忙碌
    _detectionTimer = Timer(const Duration(milliseconds: 150), () {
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
        _log(
          'ChangeDetection: changed=${result.changedRatio.toStringAsFixed(3)} '
          'avgChange=${result.avgChange.toStringAsFixed(1)} '
          'dark=${result.centerDarkRatio.toStringAsFixed(2)} '
          '→ DETECTED'
        );
        _log('Object detected in center, triggering capture!');
        // 保存此检测帧到战争历史照片
        if (_lastDetectionFrame != null) {
          _allDebugPhotos.add(_lastDetectionFrame!);
        }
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
    if (_warEnded) return;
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
      _log('Detection took: $_detectionTiming');
      // 语音播报检测用时
      _ttsService.speak('检测成功，用时 ${duration.inSeconds} 秒');
    }
    
    _log('_triggerAutoCapture started');
    
    // 冷却2秒后清除
    Future.delayed(const Duration(seconds: 2), () {
      if (!_warEnded) {
        _cooldown = false;
        debugPrint('_triggerAutoCapture cooldown cleared');
      }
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
    if (_state != AppState.ready || _warEnded) return;
    // 停止自动检测
    _stopAutoDetection();
    setState(() {
      _state = AppState.capturing;
      _errorMessage = null;
      _processingStep = '';
    });
    
    // 清除上一轮的照片，避免累积导致索引越界
    _debugPhotos.clear();

    try {
      // 步骤 0: 验证检测 - 拍一张无闪光照与净空照比对，防止误检测
      setState(() => _processingStep = '0. 验证检测');
      final verifyPath = await _cameraService.captureFrame();
      if (verifyPath != null && _centerDetector.hasReference) {
        final verifyResult = await _centerDetector.detectFromPath(verifyPath);
        _log('VerifyDetection: changedRatio=${verifyResult?.changedRatio ?? "null"} '
            'objectDetected=${verifyResult?.objectDetected}');
        if (verifyResult != null && !verifyResult.objectDetected) {
          // 验证帧与净空照相似度 > 80% → 检测失误（实际无棋子）
          _log('⚠️ 检测失误：验证帧与净空照相似，重回检测状态');
          await _ttsService.speak('请调整到镜头正上方10cm左右哟');
          if (!_warEnded && mounted) {
            setState(() {
              _errorMessage = '检测失误';
              _state = AppState.ready;
              _processingStep = '';
            });
            Future.delayed(const Duration(seconds: 1), () {
              if (mounted && _state == AppState.ready && !_warEnded) {
                _detectionCount = 0;
                _startAutoDetection();
                if (mounted) setState(() => _errorMessage = null);
              }
            });
          }
          return;
        }
      }
      
      // 步骤 1: 闪光灯
      setState(() => _processingStep = '1. 打开闪光灯');
      try {
        final ok = await _cameraService.turnOn();
        if (_warEnded) return; // 战争结束，不再继续
        debugPrint('turnOn result: $ok');
      } catch (e, st) {
        debugPrint('turnOn exception: $e\n$st');
        setState(() => _errorMessage = '闪光灯失败: $e');
        setState(() => _state = AppState.ready);
        return;
      }

      // 不需要额外的对焦等待——相机已在预览状态，闪光灯瞬间即可拍照
      // 等待 50ms 让闪光灯稳定即可
      await Future.delayed(const Duration(milliseconds: 50));
      if (_warEnded) return;
      debugPrint('Torch stabilized, starting OCR photos');

      // 步骤 2: 拍照（使用相机自动曝光）
      setState(() => _processingStep = '2. 拍照中');
      debugPrint('=== Step 2: Taking OCR picture ===');
      
      // 收集所有照片的识别结果
      List<_RecognizedPiece> allPieces = [];
      int photosWithResults = 0;
      
      // 缓存图像尺寸
      int _imageWidth = 0;
      int _imageHeight = 0;
      
      // 拍3张照片（自动曝光，不锁定曝光参数）
      // 多张照片提高 OCR 成功率: 单张可能因闪光时机/像素偏移 OCR 少识别
      if (_warEnded) return;
      
      for (int photoIdx = 0; photoIdx < 3; photoIdx++) {
        if (_warEnded) return;
        
        // 拍照前尝试自动对焦（仅首次）
        if (photoIdx == 0) {
          try {
            await _cameraService.triggerFocus();
          } catch (_) {}
        }
        
        String? imagePath;
        try {
          imagePath = await _cameraService.takePicture();
          debugPrint('takePicture[$photoIdx]: $imagePath');
        } catch (e) {
          debugPrint('takePicture error: $e');
        }
        
        if (imagePath == null) continue;
        
        // 保存照片路径
        _debugPhotos.add(imagePath);
        _allDebugPhotos.add(imagePath);
        
        // 获取图像尺寸（仅首次）
        if (_imageWidth == 0) {
          try {
            final file = File(imagePath);
            final bytes = await file.readAsBytes();
            final codec = await instantiateImageCodec(bytes);
            final frame = await codec.getNextFrame();
            _imageWidth = frame.image.width;
            _imageHeight = frame.image.height;
            debugPrint('Image size: $_imageWidth x $_imageHeight');
          } catch (_) {}
        }
        
        // 做OCR
        List<dynamic> ocrResults = [];
        try {
          ocrResults = await _ocrService.processImage(imagePath);
          _log('OCR[$photoIdx]: found ${ocrResults.length} blocks');
        } catch (e) {
          debugPrint('OCR error: $e');
        }
        
        // 对每个文字块检测颜色
        for (final block in ocrResults) {
          try {
            final rank = RankMapping.fromText(block.text);
            if (rank == Rank.unknown) continue;
            
            final box = block.boundingBox;
            final bool isWideBlock = _imageWidth > 0 && box.width > _imageWidth * 0.35;
            
            if (isWideBlock) {
              _log('WideBlock[$photoIdx]: ${box.width.toInt()}px > ${(_imageWidth * 0.35).toInt()}px, splitting for color');
              final halfW = box.width / 2;
              
              final leftRect = Rect.fromLTRB(
                  box.left, box.top, box.left + halfW, box.bottom);
              final rightRect = Rect.fromLTRB(
                  box.left + halfW, box.top, box.right, box.bottom);
              
              final leftColor = await _colorDetector.analyzeColor(imagePath, leftRect);
              final rightColor = await _colorDetector.analyzeColor(imagePath, rightRect);
              
              allPieces.add(_RecognizedPiece(
                text: block.text,
                rank: rank,
                colorAnalysis: leftColor,
                imagePath: imagePath,
                boundingBox: leftRect,
              ));
              allPieces.add(_RecognizedPiece(
                text: block.text,
                rank: rank,
                colorAnalysis: rightColor,
                imagePath: imagePath,
                boundingBox: rightRect,
              ));
              _log('Piece[$photoIdx](L): ${rank.label} ${leftColor.debugString} '
                  'box=(${leftRect.left.toInt()},${leftRect.top.toInt()}) ${leftRect.width.toInt()}x${leftRect.height.toInt()}');
              _log('Piece[$photoIdx](R): ${rank.label} ${rightColor.debugString} '
                  'box=(${rightRect.left.toInt()},${rightRect.top.toInt()}) ${rightRect.width.toInt()}x${rightRect.height.toInt()}');
            } else {
              final colorAnalysis = await _colorDetector.analyzeColor(imagePath, box);
              allPieces.add(_RecognizedPiece(
                text: block.text,
                rank: rank,
                colorAnalysis: colorAnalysis,
                imagePath: imagePath,
                boundingBox: box,
              ));
              _log('Piece[$photoIdx]: ${rank.label} ${colorAnalysis.debugString} '
                  'box=(${box.left.toInt()},${box.top.toInt()}) '
                  '${box.width.toInt()}x${box.height.toInt()}');
            }
          } catch (e) {
            debugPrint('Color detect error: $e');
          }
        }
        
        if (ocrResults.isNotEmpty) photosWithResults++;
      }

      if (_warEnded) return;
      _log('Total pieces found: ${allPieces.length} from $photosWithResults photos');
      
      // 输出所有识别到的棋子（含更新后的颜色）
      for (final p in allPieces) {
        _log('  - ${p.sideColor.label} ${p.rank.label} (${p.text}) ${p.colorAnalysis.debugString}');
      }
      
      // 如果没找到任何棋子，显示调试照片并自动重试
      if (allPieces.isEmpty) {
        _consecutiveFailures++;
        _log('No pieces found (consecutive=${_consecutiveFailures})');
        
        // 显示调试照片（仅限非倒扣状态，用户能看到屏幕时才有意义）
        // 手机倒扣时弹对话框会永久阻塞程序（用户无法关闭），直接跳过
        if (_debugPhotos.isNotEmpty && mounted && !_wasFaceDown) {
          // fire-and-forget: 不阻塞重试流程
          _showDebugPhotos();
        }
        
        setState(() => _errorMessage = '未能识别，自动重试...');
        setState(() => _state = AppState.ready);
        
        if (!_warEnded) {
          // 延长重试间隔到3秒，避免快速循环内闪光灯频繁开关
          Future.delayed(const Duration(seconds: 3), () {
            if (mounted && _state == AppState.ready && !_warEnded) {
              setState(() => _errorMessage = null);
              _callReferee(); // 直接重试识别，不经过检测循环
            }
          });
        }
        return;
      }
      
      // ===== 动态颜色配对：通过镜头识别实际颜色，不预设红蓝 =====
      // 策略：
      // 1. 按棋子身份（rank）分组（不同rank → 不同棋子，不漏不重）
      // 2. 同身份组内选最优代表（取颜色最可信的，排除灯光伪影）
      // 3. 按位置排序（由左到右）
      // 4. 取前两个棋子，动态检测它们的阵营区分色
      // 5. 如颜色无法区分但调试模式开启，仍播报文字
      
      // 按rank分组：不同rank一定是不同的物理棋子，同rank的不同读数是同一棋子
      final grouped = <Rank, List<_RecognizedPiece>>{};
      for (final p in allPieces) {
        grouped.putIfAbsent(p.rank, () => []).add(p);
      }
      
      // 从每组中选最优代表
      final uniquePieces = <_RecognizedPiece>[];
      for (final entry in grouped.entries) {
        final cluster = entry.value;
        cluster.sort((a, b) {
          // 1. 精确文字匹配优先（"炸弹"优于"炸"/"冰炸"等OCR残片）
          final aExact = a.text == a.rank.label ? 0 : 1;
          final bExact = b.text == b.rank.label ? 0 : 1;
          if (aExact != bExact) return aExact.compareTo(bExact);
          
          // 2. 颜色信息完整度（底色+文字色都检测到优于只检测到一项）
          final scoreA = (a.colorAnalysis.textColor != PieceColor.unknown ? 1 : 0) +
              (a.colorAnalysis.bgColor != PieceColor.unknown ? 1 : 0);
          final scoreB = (b.colorAnalysis.textColor != PieceColor.unknown ? 1 : 0) +
              (b.colorAnalysis.bgColor != PieceColor.unknown ? 1 : 0);
          if (scoreA != scoreB) return scoreB.compareTo(scoreA);
          
          // 3. sideColor 确定性优先（避免因 OCR 误读文字色导致命名错误）
          final certainA = a.colorAnalysis.isSideColorUncertain ? 1 : 0;
          final certainB = b.colorAnalysis.isSideColorUncertain ? 1 : 0;
          if (certainA != certainB) return certainA.compareTo(certainB);

          // 4. 反光率低优先（反光越少的照片颜色分析越可信）
          final glareA = a.colorAnalysis.glareRatio;
          final glareB = b.colorAnalysis.glareRatio;
          if (glareA != glareB) return glareA.compareTo(glareB);

          // 5. 保留原插入顺序作为最后稳定排序依据
          return 0;
        });
        uniquePieces.add(cluster.first);
      }
      
      // 按位置排序（由左到右），确保取到的是物理布局上的左右两个棋子
      uniquePieces.sort((a, b) {
        final ax = a.boundingBox?.center.dx ?? 0;
        final bx = b.boundingBox?.center.dx ?? 0;
        return ax.compareTo(bx);
      });
      
      if (uniquePieces.length > 2) {
        // 仅非精确文本匹配的组：移除该类假阳性组（如 OCR 片段"长"→军长）
        // 保留的组中至少一次精确匹配到完整的军衔文字
        uniquePieces.removeWhere((p) => p.text != p.rank.label);
        // 若移除后仍 >2（实际场景中有 3 个棋子同时上场），留左数 2 个
        if (uniquePieces.length > 2) uniquePieces.length = 2;
      }

      if (uniquePieces.length >= 2) {
        // 识别成功，重置连续失败计数
        _consecutiveFailures = 0;
        
        // 取前两个棋子
        final rp1 = uniquePieces[0];
        final rp2 = uniquePieces[1];
        
        // ===== 调试输出：每个棋子的详细信息 =====
        void _debugPieceInfo(String label, _RecognizedPiece p) {
          final box = p.boundingBox;
          final boxStr = box != null
              ? 'box=(${box.left.toInt()},${box.top.toInt()}) ${box.width.toInt()}x${box.height.toInt()} cx=${box.center.dx.toInt()} cy=${box.center.dy.toInt()}'
              : 'box=null';
          _log('  $label: text="${p.text}" rank=${p.rank.label} '
              'textColor=${p.colorAnalysis.textColor} bgColor=${p.colorAnalysis.bgColor} '
              'sideColor=${p.sideColor} $boxStr');
        }
        _log('====== ColorPair DEBUG ======');
        _debugPieceInfo('rp1', rp1);
        _debugPieceInfo('rp2', rp2);
        
        // 计算两个棋子边界框的间距
        if (rp1.boundingBox != null && rp2.boundingBox != null) {
          final b1 = rp1.boundingBox!;
          final b2 = rp2.boundingBox!;
          final dx = (b2.center.dx - b1.center.dx).abs();
          final dy = (b2.center.dy - b1.center.dy).abs();
          final overlapX = (b1.width / 2 + b2.width / 2) - dx;
          final overlapY = (b1.height / 2 + b2.height / 2) - dy;
          _log('  spacing: dx=$dx dy=$dy overlapX=${overlapX.toStringAsFixed(0)} overlapY=${overlapY.toStringAsFixed(0)}');
        }
        
        // 判断阵营区分色：检测两个棋子的差异来区分阵营
        // 场景A：底色不同 → 用底色区分（如白底 vs 蓝底，同红字）
        // 场景B：文字色不同 → 用文字色区分（如红字 vs 黑字，同白底）
        // 场景C：都不同 → 优先用底色
        // 注意：这是区分用的颜色，和单棋子命名规则（sideColor）不同
        
        PieceColor sideColor1, sideColor2;
        final bgDiff = rp1.colorAnalysis.bgColor != rp2.colorAnalysis.bgColor;
        final textDiff = rp1.colorAnalysis.textColor != rp2.colorAnalysis.textColor;
        bool isTextFallback = false; // 文字色保底区分标识
        
        if (bgDiff) {
          // 底色不同 → 先用 sideColor 命名，但检查每个棋子是否 sideColor 不确定。
          // 不确定时降级用文字色命名（如"红色字体师长"），确保通用性。
          final uncertain1 = rp1.colorAnalysis.isSideColorUncertain;
          final uncertain2 = rp2.colorAnalysis.isSideColorUncertain;

          if (uncertain1 || uncertain2) {
            isTextFallback = true;
            sideColor1 = uncertain1 ? rp1.colorAnalysis.textColor : rp1.sideColor;
            sideColor2 = uncertain2 ? rp2.colorAnalysis.textColor : rp2.sideColor;
            _log('ColorPair: ✅ 底色区分(欠确定→文字色) => '
                '${uncertain1 ? "(黄底${rp1.colorAnalysis.textColor}字)" : sideColor1.label} vs '
                '${uncertain2 ? "(黄底${rp2.colorAnalysis.textColor}字)" : sideColor2.label}');
          } else {
            sideColor1 = rp1.sideColor;
            sideColor2 = rp2.sideColor;
            _log('ColorPair: ✅ 底色区分 => bg=${rp1.colorAnalysis.bgColor}/${rp2.colorAnalysis.bgColor} '
                '=> (sideColor) $sideColor1 vs $sideColor2');
          }
        } else if (textDiff) {
          // 底色无法区分时，依赖文字色差异做最后保底
          isTextFallback = true;
          sideColor1 = rp1.colorAnalysis.textColor;
          sideColor2 = rp2.colorAnalysis.textColor;
          _log('ColorPair: ✅ 文字色区分 => $sideColor1 vs $sideColor2');
        } else {
          sideColor1 = rp1.sideColor;
          sideColor2 = rp2.sideColor;
          _log('ColorPair: ❌ 无法区分颜色 => sideColor fallback: $sideColor1 vs $sideColor2 '
              '(bg均=${rp1.colorAnalysis.bgColor}, text均=${rp1.colorAnalysis.textColor})');
        }
        
        // 构建Piece对象（未知色则默认红/蓝）
        final piece1 = Piece(
          chineseChar: rp1.text,
          rank: rp1.rank,
          color: sideColor1 != PieceColor.unknown ? sideColor1 : PieceColor.red,
        );
        final piece2 = Piece(
          chineseChar: rp2.text,
          rank: rp2.rank,
          color: sideColor2 != PieceColor.unknown ? sideColor2 : PieceColor.blue,
        );
        
        _log('Pieces: ${piece1.color.label}${piece1.rank.label} vs ${piece2.color.label}${piece2.rank.label} '
            'sideColors: $sideColor1 vs $sideColor2');
        
        // 语音播报识别结果
        // 如果是以文字色保底区分，播报"红色字体司令"表明这是字体颜色命名
        String announceText;
        if (rp1.rank != Rank.unknown && rp2.rank != Rank.unknown) {
          if (isTextFallback) {
            announceText = '${piece1.color.label}字体${piece1.rank.label} 对 ${piece2.color.label}字体${piece2.rank.label}';
          } else {
            announceText = '${piece1.color.label}${piece1.rank.label} 对 ${piece2.color.label}${piece2.rank.label}';
          }
        } else if (_debugMode) {
          // 调试模式：军衔无法识别时，播报原始文字用于调试
          announceText = '识别 ${rp1.text} 对 ${rp2.text}';
        } else {
          if (isTextFallback) {
            announceText = '${piece1.color.label}字体${piece1.rank.label} 对 ${piece2.color.label}字体${piece2.rank.label}';
          } else {
            announceText = '${piece1.color.label}${piece1.rank.label} 对 ${piece2.color.label}${piece2.rank.label}';
          }
        }
        
        _log('Announcing: $announceText');
        try {
          await _ttsService.speak(announceText);
        } catch (_) {}
        if (_warEnded) return;
        
        // --- 继续原来流程 ---
        // 关闭闪光灯
        _log('=== About to turn off flash ===');
        try {
          await _cameraService.turnOff();
          debugPrint('Flash turned off successfully');
        } catch (e, st) {
          debugPrint('turnOff EXCEPTION: $e\n$st');
        }
        
        // --- 继续裁决流程 ---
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
        if (_warEnded) return;

        // Announce result
        setState(() => _processingStep = '9. 语音播报');
        
        // 检查是否某方已被消灭（通过历史记录）
        final resultAnnouncement = await _checkGameOver(result);
        if (_warEnded) return;
        
        try {
          await _ttsService.speak(resultAnnouncement);
        } catch (e, st) {
          debugPrint('TTS error: $e\n$st');
        }
        debugPrint('After TTS, showing result...');
        if (_warEnded) return;

        if (!mounted) return;
        setState(() {
          _lastResult = result;
          _processingStep = '';
          if (result.isFlagCaptured) {
            _state = AppState.gameOver;
          } else {
            _state = AppState.resultDisplay;
          }
        });

        // 非旗帜捕获时，1秒后自动继续检测
        if (!result.isFlagCaptured && !_warEnded) {
          Future.delayed(const Duration(seconds: 1), () {
            if (mounted && _state == AppState.resultDisplay && !_warEnded) {
              _continuePlaying();
            }
          });
        }
      } else {
        // 不能识别出双方（只识别出一方或未能识别）
        _consecutiveFailures++;
        _log('拼凑失败: unique=${uniquePieces.length} pieces from ${allPieces.length} total '
            '(consecutive=${_consecutiveFailures})');
        
        if (_consecutiveFailures >= 3) {
          // 连续失败多次后才提示用户调整位置，避免频繁 TTS 骚扰
          try {
            await _ttsService.speak('请调整到镜头正上方10cm左右哟');
          } catch (_) {}
        }
        
        setState(() => _errorMessage = '未能识别双方，自动重试...');
        setState(() => _state = AppState.ready);
        
        if (!_warEnded) {
          Future.delayed(const Duration(seconds: 2), () {
            if (mounted && _state == AppState.ready && !_warEnded) {
              setState(() => _errorMessage = null);
              _callReferee(); // 直接重试识别，不经过检测循环
            }
          });
        }
        return;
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
      // Turn off flashlight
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
    // 重置画廊页面索引，避免旧值越界
    _galleryPageNotifier.value = 0;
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

  /// 显示本次战争所有拍摄的照片（按拍摄时间顺序排列）
  Future<void> _showWarPhotos() async {
    if (_allDebugPhotos.isEmpty) {
      await showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('战争照片'),
          content: const Text('暂无照片'),
          actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('关闭'))],
        ),
      );
      return;
    }
    
    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('战争历史照片 (共${_allDebugPhotos.length}张)'),
        content: SizedBox(
          width: double.maxFinite,
          height: MediaQuery.of(context).size.height * 0.65,
          child: GridView.builder(
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 3,
              crossAxisSpacing: 4,
              mainAxisSpacing: 4,
            ),
            itemCount: _allDebugPhotos.length,
            itemBuilder: (context, index) {
              return GestureDetector(
                onTap: () => _showPhotoSwipeGallery(context, _allDebugPhotos, index),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(6),
                      child: Image.file(
                        File(_allDebugPhotos[index]),
                        fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) => Container(
                          color: Colors.grey[200],
                          child: const Center(child: Icon(Icons.broken_image)),
                        ),
                      ),
                    ),
                    Positioned(
                      right: 4,
                      bottom: 4,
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

  // ==================== 调试日志导出 ====================

  /// 将调试日志导出到外部存储，方便通过 MTP 取出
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
      // 写入到外部存储目录（Android: /storage/emulated/0/Android/data/.../files/）
      // 该目录可通过 MTP 文件传输浏览
      final dir = await getExternalStorageDirectory();
      if (dir == null) {
        // 回退：复制到剪贴板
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
      // 出错时回退到剪贴板
      _copyLogToClipboard();
    }
  }

  /// 将调试日志复制到系统剪贴板（备用方案）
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

  /// 左右滑动查看照片大图（PageView）
  void _showPhotoSwipeGallery(BuildContext context, List<String> allPhotos, int initialIndex) {
    if (allPhotos.isEmpty) return; // 空列表不打开
    
    final safeIndex = initialIndex.clamp(0, allPhotos.length - 1); // 防止越界
    final hasRef = _referenceFramePath != null;
    final hasDet = _lastDetectionFrame != null;
    
    // 重置页面索引
    _galleryPageNotifier.value = safeIndex;
    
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
                          final safePage = page.clamp(0, allPhotos.length - 1);
                          final label = safePage >= 0 && safePage < allPhotos.length
                              ? _getPhotoLabel(safePage, hasReference: hasRef, hasDetection: hasDet)
                              : '';
                          final annotation = safePage >= 0 && safePage < allPhotos.length
                              ? _getPhotoAnnotation(safePage, hasReference: hasRef, hasDetection: hasDet)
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
                    Text('${safeIndex + 1} / ${allPhotos.length}',
                      style: const TextStyle(color: Colors.grey)),
                    const SizedBox(width: 8),
                    IconButton(
                      icon: const Icon(Icons.close),
                      onPressed: () {
                        _galleryPageNotifier.value = 0; // 关闭时重置
                        Navigator.pop(ctx2);
                      },
                    ),
                  ],
                ),
              ),
              // 主体：PageView 左右滑动
              Expanded(
                child: PageView.builder(
                  controller: PageController(initialPage: safeIndex),
                  onPageChanged: (p) => _galleryPageNotifier.value = p,
                  itemCount: allPhotos.length,
                  itemBuilder: (_, i) {
                    final photoPath = i < allPhotos.length ? allPhotos[i] : null;
                    if (photoPath == null) return const SizedBox.shrink();
                    return InteractiveViewer(
                      minScale: 1.0,
                      maxScale: 4.0,
                      child: Center(
                        child: Image.file(
                          File(photoPath),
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
    _warEnded = false; // 重置战争结束标记，允许继续检测
    // 重置翻转感知状态：允许用户重新放回手机后再次检测倒扣
    _wasFaceDown = false;
    _pickingUpCount = 0;
    _faceDownCount = 0;
    setState(() {
      _state = AppState.ready;
      _lastResult = null;
      _detectionCount = 0;
    });
    
    // 中心检测不需要 baseline 重置（无状态算法），只需延迟等待棋子移开
    
    // 延迟1.5秒后再开始检测，给用户足够时间放回手机 + 摆放棋子
    Future.delayed(const Duration(milliseconds: 1500), () {
      if (mounted && _state == AppState.ready) {
        _startAutoDetection();
        debugPrint('Auto detection restarted after 1.5s delay');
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

  // ==================== 翻转感知（加速度计） ====================

  /// 初始化加速度计监听，监测手机是否被拿起。
  /// 游戏进行中手机倒扣桌面（摄像头朝上），
  /// 如果有人拿起手机，触发提示"是否结束战争？"
  void _initFlipDetection() {
    _accelerometerSubscription?.cancel();
    _wasFaceDown = false;
    _lastFlipTime = null;
    _pickingUpCount = 0;
    _faceDownCount = 0;

    try {
      _accelerometerSubscription = accelerometerEventStream(
        samplingPeriod: const Duration(milliseconds: 200),
      ).listen(_handleAccelerometerEvent);
      debugPrint('FlipDetector: accelerometer monitoring started');
    } catch (e) {
      debugPrint('FlipDetector: init error (non-fatal): $e');
    }
  }

  /// 处理加速度计事件
  void _handleAccelerometerEvent(AccelerometerEvent event) {
    // 仅当游戏活跃且战争未结束时监测
    if (_warEnded || _state == AppState.welcome || !mounted) return;

    final z = event.z;

    // ---- 检测倒扣状态（z < -6 持续 3 次 = 600ms） ----
    if (!_wasFaceDown) {
      if (z < -6) {
        _faceDownCount++;
        if (_faceDownCount >= 3) {
          _wasFaceDown = true;
          _faceDownCount = 0;
          debugPrint('FlipDetector: phone face-down confirmed (z=$z)');
        }
      } else {
        _faceDownCount = 0; // 不满足条件就重置
      }
      return;
    }

    // ---- 已倒扣 → 检测拿起（z > -2 持续 3 次 = 600ms） ----
    if (z > -2) {
      _pickingUpCount++;
      if (_pickingUpCount >= 3) {
        _pickingUpCount = 0;
        _wasFaceDown = false;

        // 防抖：15 秒内最多触发一次
        final now = DateTime.now();
        if (_lastFlipTime != null &&
            now.difference(_lastFlipTime!).inSeconds < 15) {
          debugPrint('FlipDetector: debounced (last=${_lastFlipTime})');
          return;
        }
        _lastFlipTime = now;

        _onFlipDetected();
      }
    } else {
      _pickingUpCount = 0; // 又放回去了
    }
  }

  /// 翻转（手机拿起）触发：弹出提示对话框
  void _onFlipDetected() {
    if (_warEnded || !mounted) return;

    debugPrint('FlipDetector: phone picked up!');
    try {
      _ttsService.speak('是否结束战争？');
    } catch (_) {}

    showDialog(
      context: context,
      barrierDismissible: true,
      builder: (ctx) => AlertDialog(
        title: const Text('检测到手机被拿起'),
        content: const Text('是否已经结束战争？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('继续游戏'),
          ),
          TextButton(
            onPressed: () {
              Navigator.pop(ctx);
              _endWar();
            },
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: const Text('结束战争'),
          ),
        ],
      ),
    );
  }

  /// 停止加速度计监听
  void _stopFlipDetection() {
    _accelerometerSubscription?.cancel();
    _accelerometerSubscription = null;
    debugPrint('FlipDetector: monitoring stopped');
  }

  /// 结束战争 - 手动触发游戏结束
  Future<void> _endWar() async {
    _warEnded = true; // 立即标记，阻止任何进行中/排队的自动处理
    debugPrint('War ended, flag set to true');
    // 停止自动检测和识别（按下按钮后不再需要检测）
    _stopAutoDetection();
    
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
            onPressed: () {
              // 查看照片后返回此对话框
              Navigator.pop(ctx, 'photos');
            },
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
        _goToReview();
        break;
      case 'photos':
        // 查看本次战争所有拍摄的照片，供调试用
        await _showWarPhotos();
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

  /// 检查游戏是否结束（军棋被拔或失败次数）
  Future<String> _checkGameOver(BattleResult result) async {
    String announcement = result.announcement;
    bool warEnded = false;
    String endMessage = '';
    
    try {
      // 1. 检查当前结果是否军旗被拔
      if (result.isFlagCaptured && result.loser != null) {
        warEnded = true;
        endMessage = '${result.loser!.color.label}方军旗被拔，战争结束';
        announcement = '${result.loser!.color.label}方军旗被拔，战争结束';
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
    _stopFlipDetection();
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
