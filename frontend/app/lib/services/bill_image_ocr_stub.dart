// Used on the web, where phone text recognition (Google ML Kit) does not exist.
// The conditional import in bill_text_reader.dart picks this file there, so the
// web build never touches the ML Kit plugin.

bool get photoScanSupported => false;

Future<String> recognizeImageFile(String path) {
  throw UnsupportedError(
      'Scanning a photo works in the Android app. On the web, upload a PDF or a spreadsheet instead.');
}
