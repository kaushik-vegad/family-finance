// Reads the text of a PDF bill (an Amazon, Flipkart, Swiggy or Zepto invoice,
// a ticket). Works on Android and on the web, and nothing leaves the device.
//
// This only reads text that is stored in the PDF. A scanned PDF is just a
// picture, so it gives no text and the caller asks for a photo instead.
//
// Uses pdfrx (MIT licence, built on Google's PDFium), which is free for any
// use, including commercial. See docs/BILL_SCAN.md.

import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:pdfrx/pdfrx.dart';

bool _ready = false;

Future<void> _setUp() async {
  if (_ready) return;
  // pdfrx must be set up once when no PDF widget has been shown yet.
  await Future.sync(() => pdfrxFlutterInitialize());
  _ready = true;
}

/// Bills are short, so only the first pages are read.
const _maxPages = 10;

/// [askPassword] is called for a locked PDF, and again after a wrong
/// password; null gives up.
Future<String> extractPdfText(
  Uint8List bytes, {
  int maxPages = _maxPages,
  Future<String?> Function()? askPassword,
}) async {
  await _setUp();
  final document =
      await PdfDocument.openData(bytes, passwordProvider: askPassword);
  try {
    final text = StringBuffer();
    final count =
        document.pages.length < maxPages ? document.pages.length : maxPages;
    for (var i = 0; i < count; i++) {
      final page = await document.pages[i].loadText();
      if (page != null) text.writeln(page.fullText);
    }
    return text.toString();
  } finally {
    await document.dispose();
  }
}

/// Draws each page of a scanned PDF and has [recognize] read the picture.
Future<String> recognizePdfPages(
  Uint8List bytes,
  Future<String> Function(Uint8List png) recognize, {
  int maxPages = 15,
  String? password,
}) async {
  await _setUp();
  var asked = false;
  final document = await PdfDocument.openData(bytes, passwordProvider: () {
    if (asked) return null;
    asked = true;
    return password;
  });
  try {
    final text = StringBuffer();
    final count =
        document.pages.length < maxPages ? document.pages.length : maxPages;
    for (var i = 0; i < count; i++) {
      final page = document.pages[i];
      // Wide enough for small print, small enough for the phone's memory.
      final scale = 2000 / page.width;
      final drawn = await page.render(
        fullWidth: page.width * scale,
        fullHeight: page.height * scale,
        backgroundColor: 0xFFFFFFFF,
      );
      if (drawn == null) continue;
      final Uint8List png;
      try {
        png = await _toPng(drawn.pixels, drawn.width, drawn.height);
      } finally {
        drawn.dispose();
      }
      text.writeln(await recognize(png));
    }
    return text.toString();
  } finally {
    await document.dispose();
  }
}

Future<Uint8List> _toPng(Uint8List bgra, int width, int height) async {
  final done = Completer<ui.Image>();
  ui.decodeImageFromPixels(
      bgra, width, height, ui.PixelFormat.bgra8888, done.complete);
  final image = await done.future;
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    return data!.buffer.asUint8List();
  } finally {
    image.dispose();
  }
}
