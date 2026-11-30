/// Official exchange rates for bookings in another currency (a payment in
/// BYN, a card payment abroad), so the budget gets its own currency.
///
/// * BYN: the National Bank of the Republic of Belarus (api.nbrb.by), the
///   official rate of the day; the ECB publishes no BYN rate.
/// * Everything else: the ECB reference rates via Frankfurter
///   (api.frankfurter.dev), the latest rate on or before the day.
///
/// Only the two currency codes and the date are sent.
library;

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

class ExchangeRateException implements Exception {
  ExchangeRateException(this.message);
  final String message;
  @override
  String toString() => message;
}

class ExchangeRate {
  const ExchangeRate({required this.from, required this.to, required this.rate, required this.source});
  final String from;
  final String to;

  /// Units of [to] for one unit of [from].
  final double rate;

  /// "NBRB" or "ECB".
  final String source;
}

class ExchangeRates {
  ExchangeRates({http.Client? client}) : _http = client ?? http.Client();
  final http.Client _http;
  final Map<String, ExchangeRate> _cache = {};

  static String _day(DateTime d) => '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  /// The rate from [from] to [to] (ISO 4217 codes) on [date].
  Future<ExchangeRate> rate(String from, String to, DateTime date) async {
    from = from.toUpperCase();
    to = to.toUpperCase();
    if (from == to) return ExchangeRate(from: from, to: to, rate: 1, source: '');
    final key = '$from>$to@${_day(date)}';
    final cached = _cache[key];
    if (cached != null) return cached;
    final r = (from == 'BYN' || to == 'BYN') ? await _nbrb(from, to, date) : await _ecb(from, to, date);
    return _cache[key] = r;
  }

  Future<Map<String, dynamic>> _get(Uri uri) async {
    final http.Response res;
    try {
      res = await _http.get(uri).timeout(const Duration(seconds: 20));
    } catch (e) {
      throw ExchangeRateException('exchange rate unavailable: $e');
    }
    if (res.statusCode != 200) throw ExchangeRateException('exchange rate unavailable: HTTP ${res.statusCode}');
    try {
      return jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
    } catch (e) {
      throw ExchangeRateException('exchange rate unreadable: $e');
    }
  }

  /// NBRB quotes every currency in BYN: Cur_Scale units = Cur_OfficialRate BYN.
  Future<ExchangeRate> _nbrb(String from, String to, DateTime date) async {
    final other = from == 'BYN' ? to : from;
    final json = await _get(Uri.parse('https://api.nbrb.by/exrates/rates/$other?parammode=2&ondate=${_day(date)}'));
    final official = (json['Cur_OfficialRate'] as num?)?.toDouble();
    final scale = (json['Cur_Scale'] as num?)?.toDouble() ?? 1;
    if (official == null || official <= 0 || scale <= 0) throw ExchangeRateException('no NBRB rate for $other');
    final bynPerUnit = official / scale;
    return ExchangeRate(from: from, to: to, rate: from == 'BYN' ? 1 / bynPerUnit : bynPerUnit, source: 'NBRB');
  }

  Future<ExchangeRate> _ecb(String from, String to, DateTime date) async {
    final json = await _get(Uri.parse('https://api.frankfurter.dev/v1/${_day(date)}?base=$from&symbols=$to'));
    final rate = ((json['rates'] as Map<String, dynamic>?)?[to] as num?)?.toDouble();
    if (rate == null || rate <= 0) throw ExchangeRateException('no ECB rate for $from/$to');
    return ExchangeRate(from: from, to: to, rate: rate, source: 'ECB');
  }
}

/// The ISO code for the app's currency symbol (the file stores plain
/// numbers; the symbol is a setting).
String currencyCodeFor(String symbol) {
  final s = symbol.trim();
  const known = {'€': 'EUR', r'$': 'USD', '£': 'GBP', '₽': 'RUB', 'Br': 'BYN', 'zł': 'PLN', 'Kč': 'CZK', 'Ft': 'HUF', '₴': 'UAH', '¥': 'JPY', 'Fr.': 'CHF'};
  if (known.containsKey(s)) return known[s]!;
  if (RegExp(r'^[A-Za-z]{3}$').hasMatch(s)) return s.toUpperCase();
  return 'EUR';
}
