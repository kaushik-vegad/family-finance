import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:image_picker/image_picker.dart';

import '../models/bill_parser.dart';
import '../models/bill_turns.dart';
import '../models/ocr_rows.dart' show tidyRecognisedBill;
import 'bill_text_reader.dart';
import 'spreadsheet_reader.dart';
import 'app_lock_service.dart';
import 'perf_log.dart';

/// How a new transaction is started. [uploadPdf] chooses any file: a
/// photo, a PDF, or a CSV or Excel sheet.
enum AddTransactionChoice { manual, takePhoto, choosePhoto, uploadPdf }

/// A bill the person picked, before its text is read.
class BillFile {
  const BillFile.photo(this.photoPath)
      : pdfBytes = null,
        sheetText = null;
  const BillFile.pdf(this.pdfBytes)
      : photoPath = null,
        sheetText = null;

  /// A CSV or Excel bill, already turned into lines of text.
  const BillFile.sheet(this.sheetText)
      : photoPath = null,
        pdfBytes = null;

  final String? photoPath;
  final Uint8List? pdfBytes;
  final String? sheetText;
}

const _photoTypes = {'jpg', 'jpeg', 'png', 'webp', 'heic', 'heif'};
const _sheetTypes = {'csv', 'xlsx', 'xls', 'tsv', 'txt'};

/// A problem that can be shown to the person as it is.
class BillReadException implements Exception {
  const BillReadException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Picks a bill (camera, gallery or PDF) and reads it.
class BillPicker {
  BillPicker();

  final BillTextReader _reader = const BillTextReader();
  final ImagePicker _picker = ImagePicker();

  /// False on the web, where photos cannot be read.
  bool get canReadPhotos => _reader.canReadPhotos;

  /// Opens the camera, the gallery or the file chooser. Returns null when the
  /// person backs out.
  Future<BillFile?> choose(AddTransactionChoice choice) async {
    switch (choice) {
      case AddTransactionChoice.manual:
        return null;
      case AddTransactionChoice.takePhoto:
      case AddTransactionChoice.choosePhoto:
        final file = await AppLockService.instance.whilePicking(
          () => _picker.pickImage(
            source: choice == AddTransactionChoice.takePhoto
                ? ImageSource.camera
                : ImageSource.gallery,
            maxWidth: 2600,
            imageQuality: 92,
          ),
        );
        return file == null ? null : BillFile.photo(file.path);
      case AddTransactionChoice.uploadPdf:
        final result = await AppLockService.instance.whilePicking(
          () => FilePicker.platform.pickFiles(
            type: FileType.custom,
            allowedExtensions: [
              'pdf',
              if (canReadPhotos) ..._photoTypes,
              ..._sheetTypes,
            ],
            withData: true,
          ),
        );
        if (result == null || result.files.isEmpty) return null;
        final picked = result.files.first;
        final ext = (picked.extension ?? '').toLowerCase();
        if (_photoTypes.contains(ext)) {
          final path = picked.path;
          if (path == null) {
            throw const BillReadException('Could not open that photo.');
          }
          return BillFile.photo(path);
        }
        final bytes = picked.bytes;
        if (bytes == null) {
          throw const BillReadException('Could not read that file.');
        }
        if (_sheetTypes.contains(ext)) {
          try {
            final rows = readStatementFile(bytes, picked.name);
            return BillFile.sheet([
              for (final row in rows)
                row.where((c) => c.trim().isNotEmpty).join('   '),
            ].where((l) => l.trim().isNotEmpty).join('\n'));
          } on FormatException catch (error) {
            throw BillReadException(error.message);
          }
        }
        return BillFile.pdf(bytes);
    }
  }

  /// Reads the text of [file] and picks out the amount, date and shop.
  /// Throws [BillReadException] with a message for the person.
  Future<ParsedBill> read(BillFile file) async {
    final String text;
    final String emptyHint;
    try {
      final photoPath = file.photoPath;
      final sheet = file.sheetText;
      if (sheet != null) {
        text = sheet;
        emptyHint = 'That sheet has no rows to read.';
      } else if (photoPath != null) {
        final seen = tidyRecognisedBill(await _reader.readPhoto(photoPath));
        final bill = await readOtherWaysUp(
          seen.trim().isEmpty ? null : parseBillText(seen),
          (turns) async => tidyRecognisedBill(
              await _reader.readPhoto(photoPath, quarterTurns: turns)),
          onProblem: (error) => noteProblem('bill scan: turned photo', error),
        );
        if (bill != null) {
          if (bill.totalMinor == null) {
            // How much was read, never what.
            noteProblem('bill scan', 'no total in ${bill.text.length} letters');
          }
          return bill;
        }
        text = '';
        emptyHint =
            'No text could be found in that photo. Try again in good light with the whole bill in view.';
      } else {
        text = await _reader.readPdf(file.pdfBytes!);
        emptyHint =
            'That PDF has no readable text. It is probably a scan, which is only a picture. Take a photo of the bill instead.';
      }
    } on UnsupportedError catch (error) {
      throw BillReadException('${error.message}');
    } catch (error) {
      throw BillReadException('Could not read the bill: $error');
    }
    if (text.trim().isEmpty) throw BillReadException(emptyHint);
    return parseBillText(text);
  }
}
