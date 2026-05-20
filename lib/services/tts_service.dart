import 'package:flutter/foundation.dart';
import 'package:flutter_tts/flutter_tts.dart';

/// Text-to-Speech service for Chinese voice announcements.
class TtsService {
  FlutterTts? _tts;
  bool _initialized = false;

  Future<void> _ensureInit() async {
    if (_initialized) return;
    _tts = FlutterTts();
    
    // 设置中文语言
    await _tts!.setLanguage('zh-CN');
    
    // 音色配置：低音调 + 较快语速
    // 注：这台设备 TTS 引擎只有女声（isMale=false），通过低音调尽量贴近男声
    await _tts!.setSpeechRate(0.60); // 语速较快（0-1范围，1最快）
    await _tts!.setVolume(1.0);
    await _tts!.setPitch(0.20); // 低音调（flutter_tts 默认1.0，0.2相当低沉）
    
    // 枚举可用TTS引擎和语音，寻找男声
    try {
      if (defaultTargetPlatform == TargetPlatform.android) {
        try {
          final engines = await _tts!.getEngines;
          debugPrint('TTS: available engines: $engines');
        } catch (_) {}
      }
      
      final voices = await _tts!.getVoices;
      if (voices is List && voices.isNotEmpty) {
        debugPrint('TTS: available voices: ${voices.length}');
        Map<String, String>? maleChineseVoice;
        Map<String, String>? fallbackChineseVoice;
        
        for (final v in voices) {
          if (v is Map) {
            final name = (v['name']?.toString() ?? '').toLowerCase();
            final locale = (v['locale']?.toString() ?? '').toLowerCase();
            
            final isChinese = locale.startsWith('zh');
            final isMale = name.contains('male');
            
            debugPrint('TTS: voice: name=$name locale=$locale isChinese=$isChinese isMale=$isMale');
            
            if (isChinese) {
              fallbackChineseVoice ??= v.cast<String, String>();
              if (isMale) {
                maleChineseVoice = v.cast<String, String>();
              }
            }
          }
        }
        
        if (maleChineseVoice != null) {
          await _tts!.setVoice(maleChineseVoice);
          debugPrint('TTS: selected male Chinese voice: success');
        } else if (fallbackChineseVoice != null) {
          debugPrint('TTS: no male Chinese voice on this device, using default');
        } else {
          debugPrint('TTS: no Chinese voice found at all');
        }
      } else {
        debugPrint('TTS: no voices list, using pitch-only approach');
      }
    } catch (e) {
      debugPrint('TTS voice selection error (non-fatal): $e');
    }
    
    // 等待语音完成
    await _tts!.awaitSpeakCompletion(true);
    
    // 设置错误回调
    _tts!.setErrorHandler((msg) {
      debugPrint('TTS error: $msg');
    });
    
    _initialized = true;
    debugPrint('TTS initialized (pitch=0.20, rate=0.60)');
  }

  /// Speak the given Chinese text.
  Future<void> speak(String text) async {
    try {
      await _ensureInit();
      debugPrint('TTS speaking: $text');
      await _tts!.speak(text);
    } catch (e, st) {
      debugPrint('TtsService.speak error: $e\n$st');
    }
  }

  /// Stop current speech.
  Future<void> stop() async {
    try {
      if (_initialized && _tts != null) {
        await _tts!.stop();
      }
    } catch (e) {
      debugPrint('TtsService.stop error: $e');
    }
  }

  /// Clean up resources.
  Future<void> dispose() async {
    await stop();
    _tts = null;
    _initialized = false;
  }
}
