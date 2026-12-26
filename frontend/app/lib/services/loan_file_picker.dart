import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show Uint8List;
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../models/card_emi.dart';
import '../models/csv_parser.dart';
import '../models/loan_file.dart';
import '../models/ocr_rows.dart' show tidyRecognisedAmounts;
import 'app_lock_service.dart';
import 'bill_pdf_text.dart';
import 'bill_text_reader.dart';
import 'perf_log.dart';
import 'spreadsheet_reader.dart';

/// A loan read from a file or a photo.
class LoanReading {
  const LoanReading(
      {required this.source,
      required this.loan,
      required this.cardEmis,
      this.cardProblem,
      this.recognised = false});

  /// The file's name, or "your photo".
  final String source;
  final LoanFile loan;

  /// Card EMIs in the layout of a bank's own page; several can be together.
  final List<BankEmi> cardEmis;

  /// What is wrong with a card EMI table that was only partly there.
  final String? cardProblem;

  /// Read from a picture, so a digit can be wrong.
  final bool recognised;

  bool get found => cardEmis.isNotEmpty || loan.problem == null;
}

LoanReading _read(String source,
    {String? text, List<List<String>>? rows, bool recognised = false}) {
  final today = DateTime.now();
  final all = text ??
      [
        for (final row in rows!)
          row.where((c) => c.trim().isNotEmpty).join('\n'),
      ].join('\n');
  // A text file can also be separated by tabs or commas.
  var loan = rows != null
      ? readLoanRows(rows, today: today)
      : readLoanText(all, today: today);
  if (rows == null && loan.months.isEmpty) {
    final asTable = readLoanRows(parseCsv(all), today: today);
    if (asTable.months.isNotEmpty) loan = asTable;
  }
  final emis = parseBankEmis(all);
  return LoanReading(
    source: source,
    loan: loan,
    recognised: recognised,
    cardEmis: [
      for (final emi in emis)
        if (emi.problem == null) emi,
    ],
    cardProblem: emis
        .where((e) => e.problem != null && e.months.isNotEmpty)
        .firstOrNull
        ?.problem,
  );
}

const _photoTypes = {'jpg', 'jpeg', 'png', 'webp', 'heic', 'heif'};
const _reader = BillTextReader();

/// Whether photos and scanned PDFs can be read: Google ML Kit, on the phone.
bool get canReadLoanPhotos => _reader.canReadPhotos;

LoanReading _readRecognised(String source, String text) {
  if (text.trim().length < 30) {
    throw const FormatException(
        'No text could be found. Try again in good light, with the whole '
        'table in view.');
  }
  return _read(source, text: tidyRecognisedAmounts(text), recognised: true);
}

/// Takes a photo of a schedule or statement and reads it.
Future<LoanReading?> photographLoan() async {
  final photo = await AppLockService.instance
      .whilePicking(() => ImagePicker().pickImage(
            source: ImageSource.camera,
            maxWidth: 3000,
            imageQuality: 95,
          ));
  if (photo == null) return null;
  return _readRecognised('your photo', await _reader.readPhoto(photo.path));
}

/// Lets the person choose an Excel, CSV or PDF file, or photos and
/// screenshots (several when the table does not fit in one), and reads the
/// loan in it. Null when they changed their mind. Throws a [FormatException]
/// with a plain message when it cannot be read. Everything is read on the
/// device.
Future<LoanReading?> pickLoanFile(BuildContext context) async {
  final photos = canReadLoanPhotos;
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
        sorted.length == 1 ? 'your photo' : '${sorted.length} photos',
        text.toString());
  }

  final bytes = file.bytes;
  if (bytes == null) {
    throw const FormatException('Could not open that file.');
  }
  if (!_isPdf(bytes)) {
    return _read(file.name, rows: readStatementFile(bytes, file.name));
  }

  var gaveUp = false;
  var tries = 0;
  String? password;
  final String text;
  try {
    text = await extractPdfText(bytes, maxPages: 60, askPassword: () async {
      if (!context.mounted) return null;
      password = await _askPassword(context, again: tries++ > 0);
      gaveUp = password == null;
      return password;
    });
  } catch (error) {
    if (gaveUp) return null;
    noteProblem('loan file: pdf', error);
    throw const FormatException(
        'Could not open this PDF. Try the Excel or CSV version from your bank.');
  }

  final scanned = text.trim().length < 30;
  LoanReading? plain;
  if (!scanned) {
    plain = _read(file.name, text: text);
    if (plain.found) return plain;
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
    final reading = _readRecognised(file.name, seen);
    return reading.found || plain == null ? reading : plain;
  } on FormatException {
    if (plain != null) return plain;
    rethrow;
  } catch (error) {
    noteProblem('loan file: scanned pdf', error);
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
