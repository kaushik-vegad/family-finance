import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show Uint8List;
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../models/ocr_rows.dart' show tidyRecognisedAmounts;
import 'app_lock_service.dart';
import 'bill_pdf_text.dart';
import 'bill_text_reader.dart';
import 'perf_log.dart';
import 'spreadsheet_reader.dart';

/// Makes sense of what a document says: the [rows] of a spreadsheet, or its
/// [text]. [recognised] when it was read from a picture, so a digit can be
/// wrong.
typedef ReadDocument<T> = T Function(String source,
    {String? text, List<List<String>>? rows, bool recognised});

const _photoTypes = {'jpg', 'jpeg', 'png', 'webp', 'heic', 'heif'};
const _reader = BillTextReader();

/// Whether photos and scanned PDFs can be read: Google ML Kit, on the phone.
bool get canReadDocumentPhotos => _reader.canReadPhotos;

T _readRecognised<T>(ReadDocument<T> read, String source, String text) {
  if (text.trim().length < 30) {
    throw const FormatException(
        'No text could be found. Try again in good light, with the whole '
        'table in view.');
  }
  return read(source, text: tidyRecognisedAmounts(text), recognised: true);
}

/// Takes a photo of a document and reads it.
Future<T?> photographDocument<T>(ReadDocument<T> read) async {
  final photo = await AppLockService.instance
      .whilePicking(() => ImagePicker().pickImage(
            source: ImageSource.camera,
            maxWidth: 3000,
            imageQuality: 95,
          ));
  if (photo == null) return null;
  return _readRecognised(
      read, 'your photo', await _reader.readPhoto(photo.path));
}

/// Lets the person choose an Excel, CSV or PDF file, or photos and
/// screenshots (several when the table does not fit in one), and reads it.
/// Null when they changed their mind. Throws a [FormatException] with a plain
/// message when it cannot be read. Everything is read on the device.
///
/// [found] says whether a reading is any use: a PDF whose text makes no sense
/// is looked at as a picture instead.
Future<T?> pickDocument<T>(
  BuildContext context, {
  required ReadDocument<T> read,
  required bool Function(T reading) found,
  int maxPages = 60,
}) async {
  final photos = canReadDocumentPhotos;
  final result = await AppLockService.instance
      .whilePicking(() => FilePicker.platform.pickFiles(
            type: FileType.custom,
            allowedExtensions: [
              'pdf', 'xlsx', 'xls', 'csv', 'txt', //
              if (photos) ..._photoTypes,
            ],
            allowMultiple: photos,
            withData: true,
          ));
  final files = result?.files ?? const <PlatformFile>[];
  if (files.isEmpty) return null;

  bool isPhoto(PlatformFile f) =>
      _photoTypes.contains((f.extension ?? '').toLowerCase());
  final file = files.where((f) => !isPhoto(f)).firstOrNull;
  if (file == null) {
    // In the order they were taken.
    final sorted = [...files]..sort((a, b) => a.name.compareTo(b.name));
    final text = StringBuffer();
    for (final photo in sorted) {
      final path = photo.path;
      if (path == null) {
        throw const FormatException('Could not open that photo.');
      }
      text.writeln(await _reader.readPhoto(path));
    }
    return _readRecognised(
        read,
        sorted.length == 1 ? 'your photo' : '${sorted.length} photos',
        text.toString());
  }

  final bytes = file.bytes;
  if (bytes == null) {
    throw const FormatException('Could not open that file.');
  }
  if (!_isPdf(bytes)) {
    return read(file.name, rows: readStatementFile(bytes, file.name));
  }

  var gaveUp = false;
  var tries = 0;
  String? password;
  final String text;
  try {
    text = await extractPdfText(bytes, maxPages: maxPages, askPassword: () async {
      if (!context.mounted) return null;
      password = await _askPassword(context, again: tries++ > 0);
      gaveUp = password == null;
      return password;
    });
  } catch (error) {
    if (gaveUp) return null;
    noteProblem('document: pdf', error);
    throw const FormatException(
        'Could not open this PDF. Try the Excel or CSV version from your bank.');
  }

  final scanned = text.trim().length < 30;
  T? plain;
  if (!scanned) {
    final reading = read(file.name, text: text);
    if (found(reading)) return reading;
    plain = reading;
  }
  if (!photos) {
    if (plain != null) return plain;
    throw const FormatException(
        'This PDF is a scanned picture. It can be read in the Android app; '
        'here, try the Excel or CSV version from your bank.');
  }
  // Scanned, or with text that makes no sense: look at the pages instead.
  try {
    final seen = await _reader.readScannedPdf(bytes, password: password);
    final reading = _readRecognised(read, file.name, seen);
    return found(reading) || plain == null ? reading : plain;
  } on FormatException {
    if (plain != null) return plain;
    rethrow;
  } catch (error) {
    noteProblem('document: scanned pdf', error);
    if (plain != null) return plain;
    throw const FormatException(
        'Could not read this scanned PDF. Try a photo of it, or the Excel or '
        'CSV version from your bank.');
  }
}

bool _isPdf(Uint8List bytes) {
  // The mark can come a little after the start.
  final end = bytes.length < 1024 ? bytes.length : 1024;
  return String.fromCharCodes(bytes.sublist(0, end)).contains('%PDF');
}

Future<String?> _askPassword(BuildContext context, {required bool again}) =>
    showDialog<String>(
      context: context,
      builder: (_) => _PasswordDialog(again: again),
    );

class _PasswordDialog extends StatefulWidget {
  const _PasswordDialog({required this.again});

  final bool again;

  @override
  State<_PasswordDialog> createState() => _PasswordDialogState();
}

class _PasswordDialogState extends State<_PasswordDialog> {
  final _field = TextEditingController();

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('This PDF has a password'),
        content: TextField(
          controller: _field,
          obscureText: true,
          autofocus: true,
          autocorrect: false,
          enableSuggestions: false,
          decoration: InputDecoration(
            labelText: 'Password',
            errorText: widget.again ? 'That was not right. Try again.' : null,
            helperText: 'Your bank\'s email says what it is. It is not saved.',
            helperMaxLines: 2,
          ),
          onSubmitted: (value) => Navigator.of(context).pop(value),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.of(context).pop(_field.text),
              child: const Text('Open')),
        ],
      );
}
