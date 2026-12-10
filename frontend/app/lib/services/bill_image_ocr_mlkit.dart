// Reads the text in a photo with Google ML Kit. It runs on the phone: the
// photo is not sent anywhere. Chosen by the conditional import in
// bill_text_reader.dart on every platform that has dart:io.

import 'dart:io' show Platform;

import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';

/// ML Kit only exists on Android and iOS.
bool get photoScanSupported => Platform.isAndroid || Platform.isIOS;

/// Returns the text in the image, one line of the bill per line of text.
Future<String> recognizeImageFile(String path) async {
  final recognizer = TextRecognizer(script: TextRecognitionScript.latin);
  try {
    final result = await recognizer.processImage(InputImage.fromFilePath(path));
    final text = StringBuffer();
    for (final block in result.blocks) {
      for (final line in block.lines) {
        text.writeln(line.text);
      }
    }
    return text.toString();
  } finally {
    await recognizer.close();
  }
}
