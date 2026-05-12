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
    await _tts!.setSpeechRate(0.4); // 较慢，清晰
    await _tts!.setVolume(1.0);
    await _tts!.setPitch(1.0);
    
    // 等待语音完成
    await _tts!.awaitSpeakCompletion(true);
    
    // 设置错误回调
    _tts!.setErrorHandler((msg) {
      debugPrint('TTS error: $msg');
    });
    
    _initialized = true;
    debugPrint('TTS initialized');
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
