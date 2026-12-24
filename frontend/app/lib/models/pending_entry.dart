import 'dart:math';

/// An entry added without a connection, kept on the phone until it is saved.
class PendingEntry {
  const PendingEntry({required this.row, this.problem});

  /// Null when it cannot be read.
  static PendingEntry? fromJson(Object? raw) {
    if (raw is! Map || raw['row'] is! Map) return null;
    final row = Map<String, dynamic>.from(raw['row'] as Map);
    if ((row['client_ref']?.toString() ?? '').isEmpty) return null;
    return PendingEntry(row: row, problem: raw['problem']?.toString());
  }

  /// What is written to the transactions table.
  final Map<String, dynamic> row;

  /// Why the database refused it; null while it only waits.
  final String? problem;

  String get ref => row['client_ref'].toString();

  int get amountMinor => (row['amount_minor'] as num?)?.toInt() ?? 0;

  String get currency => row['currency_code']?.toString() ?? 'INR';

  DateTime? get date =>
      DateTime.tryParse(row['transaction_date']?.toString() ?? '');

  String get title {
    final note = (row['description']?.toString() ?? '').trim();
    if (note.isNotEmpty) return note;
    final category = (row['category_name']?.toString() ?? '').trim();
    return category.isEmpty ? 'Entry' : category;
  }

  PendingEntry withProblem(String? problem) =>
      PendingEntry(row: row, problem: problem);

  Map<String, Object?> toJson() => {'row': row, 'problem': problem};
}

/// A new reference for an entry: a random UUID.
String newClientRef([Random? random]) {
  final rng = random ?? Random.secure();
  final bytes = [for (var i = 0; i < 16; i++) rng.nextInt(256)];
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final hex = [for (final b in bytes) b.toRadixString(16).padLeft(2, '0')].join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
      '${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
}
