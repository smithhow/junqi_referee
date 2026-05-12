import 'dart:ui';
import 'package:flutter/foundation.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';

/// Result from OCR recognition
class RecognizedText {
  final String text;
  final Rect boundingBox;

  const RecognizedText({required this.text, required this.boundingBox});
}

/// Service for recognizing Chinese characters on chess pieces
/// using Google ML Kit Text Recognition.
class OcrService {
  TextRecognizer? _recognizer;

  /// Get or create TextRecognizer
  TextRecognizer get _textRecognizer {
    _recognizer ??= TextRecognizer(
      script: TextRecognitionScript.chinese,
    );
    return _recognizer!;
  }

  /// Process an image file and return recognized text blocks.
  Future<List<RecognizedText>> processImage(String imagePath) async {
    try {
      debugPrint('OcrService: loading image from $imagePath');
      final inputImage = InputImage.fromFilePath(imagePath);
      
      debugPrint('OcrService: calling ML Kit...');
      final recognizedText = await _textRecognizer.processImage(inputImage);
      debugPrint('OcrService: got ${recognizedText.blocks.length} blocks');

      final results = <RecognizedText>[];
      for (final block in recognizedText.blocks) {
        for (final line in block.lines) {
          final text = line.text.trim();
          if (text.isNotEmpty) {
            results.add(RecognizedText(
              text: text,
              boundingBox: line.boundingBox,
            ));
          }
        }
      }
      debugPrint('OcrService: returning ${results.length} results');
      return results;
    } catch (e, st) {
      debugPrint('OcrService error: $e\n$st');
      return [];
    }
  }

  /// Clean up resources
  void dispose() {
    _recognizer?.close();
  }
}