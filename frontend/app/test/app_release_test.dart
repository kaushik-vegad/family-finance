import 'package:family_finance/models/app_release.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final release = AppRelease.fromRow(const {
    'version_code': 15,
    'version_name': '0.2.13',
    'download_url': 'https://example.com/app',
    'notes': null,
  })!;

  test('told only when the phone has an older version', () {
    expect(release.isNewsFor('14'), isTrue);
    expect(release.isNewsFor('15'), isFalse);
    expect(release.isNewsFor('16'), isFalse);
    expect(release.isNewsFor(''), isFalse);
  });

  test('"Later" puts off that version only', () {
    expect(release.isNewsFor('14', dismissed: 15), isFalse);
    expect(release.isNewsFor('14', dismissed: 13), isTrue);
  });

  test('no row, or a link that is not secure, is no release', () {
    expect(AppRelease.fromRow(null), isNull);
    expect(
        AppRelease.fromRow(
            const {'version_code': 15, 'download_url': 'http://example.com'}),
        isNull);
  });
}
