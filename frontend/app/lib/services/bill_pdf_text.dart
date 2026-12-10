// Reads the text of a PDF bill (an Amazon, Flipkart, Swiggy or Zepto invoice,
// a ticket). Works on Android and on the web, and nothing leaves the device.
//
// This only reads text that is stored in the PDF. A scanned PDF is just a
// picture, so it gives no text and the caller asks for a photo instead.
//
// Uses syncfusion_flutter_pdf, which is free under the Syncfusion Community
// License for individuals and small businesses. See docs/BILL_SCAN.md.

import 'dart:typed_data';

import 'package:syncfusion_flutter_pdf/pdf.dart';

Future<String> extractPdfText(Uint8List bytes) async {
  final document = PdfDocument(inputBytes: bytes);
  try {
    return PdfTextExtractor(document).extractText();
  } finally {
    document.dispose();
  }
}
