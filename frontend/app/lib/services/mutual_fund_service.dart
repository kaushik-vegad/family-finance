import 'dart:convert';

import 'package:http/http.dart' as http;

import 'perf_log.dart';
import '../models/investment_auto.dart';

/// A mutual fund scheme, as listed by AMFI.
class FundScheme {
  const FundScheme(this.code, this.name);

  final String code;
  final String name;
}

/// The latest NAV of a scheme and the date it is for.
class FundNav {
  const FundNav(this.nav, this.date);

  final double nav;
  final DateTime date;
}

/// Looks up mutual fund NAVs from the free public mfapi.in service, which
/// republishes AMFI's daily NAVs. Nothing secret is sent: only a scheme code
/// or a search word. Every method fails quietly (null or empty) so a missing
/// internet connection never breaks the screen.
class MutualFundService {
  MutualFundService([http.Client? client]) : _client = client ?? http.Client();

  final http.Client _client;

  static const _base = 'https://api.mfapi.in/mf';
  static const _timeout = Duration(seconds: 12);

  Future<List<FundScheme>> search(String query) async {
    final text = query.trim();
    if (text.length < 3) return const [];
    try {
      final response = await _client
          .get(Uri.parse('$_base/search').replace(queryParameters: {'q': text}))
          .timeout(_timeout);
      if (response.statusCode != 200) return const [];
      final decoded = jsonDecode(response.body);
      if (decoded is! List) return const [];
      final result = <FundScheme>[];
      for (final item in decoded) {
        if (item is! Map) continue;
        final code = item['schemeCode']?.toString();
        final name = item['schemeName']?.toString();
        if (code == null || name == null || code.isEmpty) continue;
        result.add(FundScheme(code, name));
        if (result.length >= 30) break;
      }
      return result;
    } catch (failure) {
      noteProblem('mutual fund: search', failure);
      return const [];
    }
  }

  Future<FundNav?> latestNav(String schemeCode) async {
    if (!RegExp(r'^[0-9]{3,10}$').hasMatch(schemeCode)) return null;
    try {
      final response = await _client
          .get(Uri.parse('$_base/$schemeCode/latest'))
          .timeout(_timeout);
      if (response.statusCode != 200) return null;
      final decoded = jsonDecode(response.body);
      if (decoded is! Map) return null;
      final data = decoded['data'];
      if (data is! List || data.isEmpty || data.first is! Map) return null;
      final row = data.first as Map;
      final nav = parseNumber(row['nav']);
      final date = parseNavDate(row['date']?.toString());
      if (nav == null || nav <= 0 || date == null) return null;
      return FundNav(nav, date);
    } catch (failure) {
      noteProblem('mutual fund: latestNav', failure);
      return null;
    }
  }
}
