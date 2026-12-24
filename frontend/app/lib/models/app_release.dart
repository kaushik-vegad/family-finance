/// The newest version of the app, as announced in the database.
class AppRelease {
  const AppRelease({
    required this.versionCode,
    required this.versionName,
    required this.downloadUrl,
    this.notes = '',
  });

  /// Null when the row is not usable.
  static AppRelease? fromRow(Map<String, dynamic>? row) {
    final code = row?['version_code'];
    final url = row?['download_url']?.toString() ?? '';
    if (code is! num || !url.startsWith('https://')) return null;
    return AppRelease(
      versionCode: code.toInt(),
      versionName: row?['version_name']?.toString() ?? '',
      downloadUrl: url,
      notes: (row?['notes']?.toString() ?? '').trim(),
    );
  }

  final int versionCode;
  final String versionName;
  final String downloadUrl;
  final String notes;

  /// Whether a phone with [buildNumber] should be told about it.
  /// [dismissed] is the version put off with "Later".
  bool isNewsFor(String buildNumber, {int? dismissed}) {
    final installed = int.tryParse(buildNumber);
    return installed != null &&
        versionCode > installed &&
        versionCode != dismissed;
  }
}
