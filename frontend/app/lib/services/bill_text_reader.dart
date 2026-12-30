import 'dart:typed_data';

import 'bill_image_ocr_stub.dart'
    if (dart.library.io) 'bill_image_ocr_mlkit.dart' as photo;
import 'bill_pdf_text.dart';

/// Reads the text of a bill from a photo or a PDF.
///
/// Photos use Google ML Kit on the phone and are not available on the web (the
/// web build gets a stub that never loads ML Kit). PDFs work on both.
class BillTextReader {
  const BillTextReader();

  /// False on the web and on platforms without ML Kit.
  bool get canReadPhotos => photo.photoScanSupported;

  /// Text in the photo at [path], turned clockwise by [quarterTurns] first.
  /// Throws if photos are not supported.
  Future<String> readPhoto(String path, {int quarterTurns = 0}) =>
      photo.recognizeImageFile(path, quarterTurns: quarterTurns);

  /// Text on the pages of a scanned PDF, read with ML Kit like a photo.
  Future<String> readScannedPdf(Uint8List bytes, {String? password}) =>
      recognizePdfPages(bytes, photo.recognizeImageBytes, password: password);

  /// Text stored in a PDF. An empty result means a scanned PDF.
  Future<String> readPdf(Uint8List bytes) => extractPdfText(bytes);
}
