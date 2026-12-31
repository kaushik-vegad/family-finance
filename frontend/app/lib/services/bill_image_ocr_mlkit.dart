// Reads the text in a photo with Google ML Kit. It runs on the phone: the
// photo is not sent anywhere. Chosen by the conditional import in
// bill_text_reader.dart on every platform that has dart:io.

import 'dart:io' show Directory, File, Platform;
import 'dart:typed_data';

import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';

import '../models/ocr_rows.dart';
import 'turn_image.dart';

/// ML Kit only exists on Android and iOS.
bool get photoScanSupported => Platform.isAndroid || Platform.isIOS;

/// Returns the text in the image, one printed row of the bill per line.
///
/// ML Kit groups what it reads into blocks, and on a bill a block is usually
/// a column, so its own order puts every product name first and every price
/// after. Each line is placed back into its row by where it sits on the
/// photo, so a product and its price end up on the same line again.
///
/// [quarterTurns] turns the photo clockwise first.
Future<String> recognizeImageFile(String path, {int quarterTurns = 0}) async {
  if (quarterTurns != 0) {
    return recognizeImageBytes(
        await turnedPng(await File(path).readAsBytes(), quarterTurns));
  }
  final recognizer = TextRecognizer(script: TextRecognitionScript.latin);
  try {
    final result = await recognizer.processImage(InputImage.fromFilePath(path));
    final pieces = <OcrPiece>[
      for (final block in result.blocks)
        for (final line in block.lines)
          OcrPiece(
            line.text,
            line.boundingBox.left,
            line.boundingBox.top,
            line.boundingBox.right,
            line.boundingBox.bottom,
            turn: _turnOf(line),
            slope: _slopeOf(line),
          ),
    ];
    return rowsFromPieces(pieces);
  } finally {
    await recognizer.close();
  }
}

/// The corners start at the beginning of the text and go round it clockwise,
/// so the first two say which way it runs.
int _turnOf(TextLine line) {
  final corners = line.cornerPoints;
  if (corners.length < 2) return 0;
  return quarterTurn(
      corners[1].x - corners[0].x, corners[1].y - corners[0].y);
}

double _slopeOf(TextLine line) {
  final corners = line.cornerPoints;
  if (corners.length < 2) return 0;
  return textSlope(
      corners[1].x - corners[0].x, corners[1].y - corners[0].y);
}

/// Returns the text in a PNG held in memory, such as a page of a scanned PDF.
/// ML Kit reads files, so it is written to the app's own cache and removed.
Future<String> recognizeImageBytes(Uint8List png) async {
  final folder = await Directory.systemTemp.createTemp('page');
  try {
    final file = File('${folder.path}/page.png');
    await file.writeAsBytes(png, flush: true);
    return await recognizeImageFile(file.path);
  } finally {
    await folder.delete(recursive: true);
  }
}
