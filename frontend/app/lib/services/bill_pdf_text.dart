// Reads the text of a PDF bill (an Amazon, Flipkart, Swiggy or Zepto invoice,
// a ticket). Works on Android and on the web, and nothing leaves the device.
//
// This only reads text that is stored in the PDF. A scanned PDF is just a
// picture, so it gives no text and the caller asks for a photo instead.
//
// Uses pdfrx (MIT licence, built on Google's PDFium), which is free for any
// use, including commercial. See docs/BILL_SCAN.md.

import 'dart:typed_data';

import 'package:pdfrx/pdfrx.dart';

bool _ready = false;

/// Bills are short, so only the first pages are read.
const _maxPages = 10;

Future<String> extractPdfText(Uint8List bytes) async {
  if (!_ready) {
    // pdfrx must be set up once when no PDF widget has been shown yet.
    await Future.sync(() => pdfrxFlutterInitialize());
    _ready = true;
  }
  final document = await PdfDocument.openData(bytes);
  try {
    final text = StringBuffer();
    final count =
        document.pages.length < _maxPages ? document.pages.length : _maxPages;
    for (var i = 0; i < count; i++) {
      final page = await document.pages[i].loadText();
      if (page != null) text.writeln(page.fullText);
    }
    return text.toString();
  } finally {
    await document.dispose();
  }
}
