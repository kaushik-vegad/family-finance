import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:image_picker/image_picker.dart';

import '../models/bill_parser.dart';
import 'bill_text_reader.dart';
import 'app_lock_service.dart';

/// How a new transaction is started.
enum AddTransactionChoice { manual, takePhoto, choosePhoto, uploadPdf }

/// A bill the person picked, before its text is read.
class BillFile {
  const BillFile.photo(this.photoPath) : pdfBytes = null;
  const BillFile.pdf(this.pdfBytes) : photoPath = null;

  final String? photoPath;
  final Uint8List? pdfBytes;
}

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
            allowedExtensions: const ['pdf'],
            withData: true,
          ),
        );
        if (result == null || result.files.isEmpty) return null;
        final bytes = result.files.first.bytes;
        if (bytes == null) {
          throw const BillReadException('Could not read that file.');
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
      if (photoPath != null) {
        text = await _reader.readPhoto(photoPath);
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
