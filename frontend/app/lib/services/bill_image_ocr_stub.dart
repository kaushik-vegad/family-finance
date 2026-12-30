// Used on the web, where phone text recognition (Google ML Kit) does not exist.
// The conditional import in bill_text_reader.dart picks this file there, so the
// web build never touches the ML Kit plugin.

import 'dart:typed_data';

bool get photoScanSupported => false;

Future<String> recognizeImageFile(String path, {int quarterTurns = 0}) {
  throw UnsupportedError(
      'Scanning a photo works in the Android app. On the web, upload a PDF or a spreadsheet instead.');
}

Future<String> recognizeImageBytes(Uint8List png) => recognizeImageFile('');
