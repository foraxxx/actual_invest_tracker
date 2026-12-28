import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:http/http.dart' as http;
import 'package:xml/xml.dart';

/// Официальный курс Банка России. effectiveDate — дата вступления в силу,
/// verifiedFor — календарная дата, на которую ЦБ подтвердил действие курса.
/// В выходные они могут различаться; fetchedAt не является датой курса.
class OfficialFxRate {
  final double rate;
  final DateTime effectiveDate;
  final DateTime verifiedFor;
  final DateTime fetchedAt;

  const OfficialFxRate({
    required this.rate,
    required this.effectiveDate,
    required this.verifiedFor,
    required this.fetchedAt,
  });

  bool isCurrent(DateTime day) => verifiedFor == CbrFxService.calendarDay(day);
}

/// Один ответ XML_daily: все три валюты согласованы по одной дате.
class CbrFxDaily {
  final DateTime requestedDate;
  final DateTime effectiveDate;
  final DateTime fetchedAt;
  final Map<String, double> rates;

  const CbrFxDaily({
    required this.requestedDate,
    required this.effectiveDate,
    required this.fetchedAt,
    required this.rates,
  });

  OfficialFxRate? forCurrency(String currency) {
    final rate = rates[currency];
    return rate == null ? null : OfficialFxRate(
      rate: rate, effectiveDate: effectiveDate,
      verifiedFor: requestedDate, fetchedAt: fetchedAt,
    );
  }
}

class _CbrFxHistory {
  final DateTime from;
  final DateTime through;
  final DateTime fetchedAt;
  final List<MapEntry<DateTime, double>> points;

  const _CbrFxHistory(this.from, this.through, this.fetchedAt, this.points);

  MapEntry<DateTime, double>? lastAt(DateTime target) {
    var lo = 0;
    var hi = points.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (points[mid].key.isAfter(target)) {
        hi = mid;
      } else {
        lo = mid + 1;
      }
    }
    return lo == 0 ? null : points[lo - 1];
  }
}

/// Единая расчётная база USD/EUR/CNY, независимая от ISS и его расписания.
/// Отдельный кэш: автоматически полученные курсы ЦБ никогда не записываются
/// поверх ручной истории, фактических сделок или прежних котировок биржи.
class CbrFxService {
  CbrFxService._();

  static const boxName = 'cbr_fx_rates_v1';
  static const currencies = ['USD', 'EUR', 'CNY'];
  static const _ids = {'USD': 'R01235', 'EUR': 'R01239', 'CNY': 'R01375'};
  static const _retry = Duration(minutes: 5);
  static const _lookback = Duration(days: 31);
  static const _timeout = Duration(seconds: 12);
  static const _host = 'www.cbr.ru';

  static Box<String>? _box;
  static CbrFxDaily? _daily;
  static final _history = <String, _CbrFxHistory>{};
  static final ValueNotifier<int> version = ValueNotifier(0);
  static DateTime? _lastAttempt;
  static DateTime? _lastAttemptDay;
  static Future<bool>? _dailyRequest;
  static DateTime? _dailyRequestDay;
  static final _historyRequests = <String, Future<List<MapEntry<DateTime, double>>>>{};
  static final _historyAttempts = <String, DateTime>{};

  /// Дата, указанная в сделке, — календарная дата, а не UTC-момент.
  static DateTime calendarDay(DateTime d) => DateTime.utc(d.year, d.month, d.day);

  /// Для сегодняшнего запроса важна дата в Москве, даже если телефон в другом
  /// часовом поясе или ЦБ уже опубликовал курс на завтра.
  static DateTime moscowDay([DateTime? instant]) =>
      calendarDay((instant ?? DateTime.now()).toUtc().add(const Duration(hours: 3)));

  static String _requestDate(DateTime d) =>
      '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year}';

  static DateTime _parseDate(String? value) {
    final m = RegExp(r'^([0-9]{2})\.([0-9]{2})\.([0-9]{4})$').firstMatch(value?.trim() ?? '');
    if (m == null) throw const FormatException('Нет даты действия курса ЦБ');
    final d = int.parse(m[1]!);
    final month = int.parse(m[2]!);
    final y = int.parse(m[3]!);
    final date = DateTime.utc(y, month, d);
    if (date.year != y || date.month != month || date.day != d) {
      throw const FormatException('Некорректная дата курса ЦБ');
    }
    return date;
  }

  static bool _valid(double? x) => x != null && x.isFinite && x >= 0.5;
  static double? _number(String? raw) =>
      double.tryParse((raw ?? '').trim().replaceAll(',', '.').replaceAll(' ', '').replaceAll('\u00a0', ''));

  static double _rate(XmlElement row) {
    final nominal = _number(row.getElement('Nominal')?.innerText);
    final value = _number(row.getElement('Value')?.innerText);
    if (nominal == null || !nominal.isFinite || nominal <= 0 ||
        value == null || !value.isFinite || value <= 0) {
      throw const FormatException('Некорректное значение курса или номинала ЦБ');
    }
    final result = value / nominal;
    if (!_valid(result)) throw const FormatException('Некорректный курс ЦБ');
    return result;
  }

  /// Не доверяем дате запроса вместо даты XML. Будущий курс и неполный/
  /// повреждённый ответ не замещают последнюю успешно проверенную пачку.
  static CbrFxDaily parseDaily(String xml, {
    required DateTime requestedDate,
    required DateTime fetchedAt,
  }) {
    final requested = calendarDay(requestedDate);
    final root = XmlDocument.parse(xml).rootElement;
    if (root.name.local != 'ValCurs') throw const FormatException('Не ответ курса ЦБ');
    final effective = _parseDate(root.getAttribute('Date'));
    if (effective.isAfter(requested) || requested.difference(effective) > _lookback) {
      throw const FormatException('Дата ответа ЦБ не соответствует запросу');
    }
    final result = <String, double>{};
    for (final row in root.findElements('Valute')) {
      final code = row.getElement('CharCode')?.innerText.trim().toUpperCase();
      if (!currencies.contains(code)) continue;
      if (result.containsKey(code)) throw const FormatException('Дублирующийся курс ЦБ');
      result[code!] = _rate(row);
    }
    if (result.length != currencies.length) throw const FormatException('Неполный ответ курса ЦБ');
    return CbrFxDaily(requestedDate: requested, effectiveDate: effective,
      fetchedAt: fetchedAt.toUtc(), rates: Map.unmodifiable(result));
  }

  /// История XML_dynamic хранит только даты вступления в силу. Пробелы между
  /// такими датами — не нулевые значения, а действие предыдущего курса.
  static List<MapEntry<DateTime, double>> parseHistory(String xml, {
    required String currency,
    required DateTime from,
    required DateTime through,
  }) {
    final root = XmlDocument.parse(xml).rootElement;
    if (root.name.local != 'ValCurs' || root.getAttribute('ID') != _ids[currency]) {
      throw const FormatException('Не ответ истории нужной валюты ЦБ');
    }
    final start = calendarDay(from);
    final end = calendarDay(through);
    if (_parseDate(root.getAttribute('DateRange1')).isAfter(start) ||
        _parseDate(root.getAttribute('DateRange2')).isBefore(end)) {
      throw const FormatException('Неполный интервал истории ЦБ');
    }
    final points = <DateTime, double>{};
    for (final row in root.findElements('Record')) {
      final date = _parseDate(row.getAttribute('Date'));
      if (date.isBefore(start) || date.isAfter(end) || points.containsKey(date)) {
        throw const FormatException('Некорректная дата истории курса ЦБ');
      }
      final id = row.getAttribute('Id');
      if (id != null && id != _ids[currency]) throw const FormatException('Другая валюта в истории ЦБ');
      points[date] = _rate(row);
    }
    if (points.isEmpty) throw const FormatException('Пустая история курса ЦБ');
    final dates = points.keys.toList()..sort();
    return [for (final d in dates) MapEntry(d, points[d]!)];
  }

  static Future<void> init() async {
    _box = await Hive.openBox<String>(boxName);
    _daily = null;
    _history.clear();
    _lastAttempt = null;
    _lastAttemptDay = null;
    _dailyRequest = null;
    _dailyRequestDay = null;
    _historyRequests.clear();
    _historyAttempts.clear();
    try {
      final raw = _box!.get('daily');
      if (raw != null) {
        final m = jsonDecode(raw) as Map;
        final requested = calendarDay(DateTime.parse(m['requested'] as String));
        final effective = calendarDay(DateTime.parse(m['effective'] as String));
        final fetched = DateTime.parse(m['fetched'] as String).toUtc();
        final rates = <String, double>{for (final c in currencies) c: (m['rates'][c] as num).toDouble()};
        if (!effective.isAfter(requested) && requested.difference(effective) <= _lookback &&
            rates.values.every(_valid)) {
          _daily = CbrFxDaily(requestedDate: requested, effectiveDate: effective,
            fetchedAt: fetched, rates: Map.unmodifiable(rates));
        }
      }
    } catch (_) {
      // Неисправный сетевой кэш можно восстановить с ЦБ; ручная история отдельно.
    }
    for (final code in currencies) {
      try {
        final raw = _box!.get('history:$code');
        if (raw == null) continue;
        final m = jsonDecode(raw) as Map;
        final from = calendarDay(DateTime.parse(m['from'] as String));
        final through = calendarDay(DateTime.parse(m['through'] as String));
        final fetched = DateTime.parse(m['fetched'] as String).toUtc();
        final points = <MapEntry<DateTime, double>>[
          for (final row in m['points'] as List)
            MapEntry(calendarDay(DateTime.parse(row[0] as String)), (row[1] as num).toDouble()),
        ]..sort((a,b) => a.key.compareTo(b.key));
        if (points.isNotEmpty && !from.isAfter(through) &&
            points.every((p) => _valid(p.value) && !p.key.isBefore(from) && !p.key.isAfter(through))) {
          _history[code] = _CbrFxHistory(from, through, fetched, points);
        }
      } catch (_) {}
    }
  }

  static Future<String> _get(Uri uri, http.Client? client) async {
    final owned = client == null;
    final c = client ?? http.Client();
    try {
      final response = await c.get(uri).timeout(_timeout);
      if (response.statusCode != 200) throw StateError('ЦБ ответил HTTP ${response.statusCode}');
      // Теги и числовые поля ASCII; XML сервера имеет windows-1251.
      return response.body;
    } finally {
      if (owned) c.close();
    }
  }

  /// Не ждём торговую сессию. После успешного запроса сегодняшняя ставка
  /// проверена до следующих московских суток; после ошибки повтор не чаще 5 мин.
  static Future<bool> refreshCurrent({bool force = false, DateTime? now, http.Client? client}) async {
    final instant = (now ?? DateTime.now()).toUtc();
    final day = moscowDay(instant);
    final active = _dailyRequest;
    if (active != null) {
      final requested = _dailyRequestDay;
      final ok = await active;
      if (requested != day) return refreshCurrent(force: force, now: instant, client: client);
      return ok;
    }
    if (!force && _daily?.requestedDate == day) return true;
    if (!force && _lastAttemptDay == day && _lastAttempt != null &&
        instant.difference(_lastAttempt!) < _retry) return false;
    _lastAttempt = instant;
    _lastAttemptDay = day;
    _dailyRequestDay = day;
    final future = _fetchDaily(day, instant, client);
    _dailyRequest = future;
    try {
      return await future;
    } finally {
      if (identical(_dailyRequest, future)) {
        _dailyRequest = null;
        _dailyRequestDay = null;
      }
    }
  }

  static Future<bool> _fetchDaily(DateTime day, DateTime now, http.Client? client) async {
    try {
      final xml = await _get(Uri.https(_host, '/scripts/XML_daily.asp', {'date_req': _requestDate(day)}), client);
      final fresh = parseDaily(xml, requestedDate: day, fetchedAt: now);
      await _box?.put('daily', jsonEncode({
        'requested': fresh.requestedDate.toIso8601String(),
        'effective': fresh.effectiveDate.toIso8601String(),
        'fetched': fresh.fetchedAt.toIso8601String(),
        'rates': fresh.rates,
      }));
      _daily = fresh;
      version.value++;
      return true;
    } catch (_) {
      // Старый подтверждённый курс остаётся на диске и помечается устаревшим.
      return false;
    }
  }

  static Duration nextRefreshDelay([DateTime? now]) {
    final instant = (now ?? DateTime.now()).toUtc();
    final day = moscowDay(instant);
    if (_daily?.requestedDate == day) {
      // Следующая московская полночь, плюс секунды на границу даты.
      return day.add(const Duration(days: 1, seconds: 5))
          .subtract(const Duration(hours: 3)).difference(instant);
    }
    if (_lastAttemptDay == day && _lastAttempt != null) {
      final left = _retry - instant.difference(_lastAttempt!);
      if (left > Duration.zero) return left;
    }
    return const Duration(seconds: 1);
  }

  static OfficialFxRate? rateAt(String currency, DateTime date) {
    final c = currency.toUpperCase();
    final day = calendarDay(date);
    final daily = _daily?.forCurrency(c);
    // Весь промежуток с effectiveDate по дату запроса ЦБ подтверждён,
    // включая выходные, но не следующий ещё не проверенный день.
    if (daily != null && !day.isBefore(daily.effectiveDate) && !day.isAfter(daily.verifiedFor)) {
      return daily;
    }
    final h = _history[c];
    if (h == null || day.isBefore(h.from) || day.isAfter(h.through)) return null;
    final point = h.lastAt(day);
    if (point == null) return null;
    return OfficialFxRate(rate: point.value, effectiveDate: point.key,
      verifiedFor: day, fetchedAt: h.fetchedAt);
  }

  /// Последний проверенный курс, но никогда не курс с будущей датой.
  /// Вызывающий может отдельно показать, что на сегодня подтверждения нет.
  static OfficialFxRate? current(String currency, {DateTime? now}) {
    final day = moscowDay(now);
    final exact = rateAt(currency, day);
    if (exact != null) return exact;
    final c = currency.toUpperCase();
    final daily = _daily?.forCurrency(c);
    OfficialFxRate? best =
        daily != null && !daily.verifiedFor.isAfter(day) ? daily : null;
    final h = _history[c];
    if (h != null && !h.from.isAfter(day)) {
      final verified = h.through.isAfter(day) ? day : h.through;
      final p = h.lastAt(verified);
      if (p != null && (best == null || verified.isAfter(best.verifiedFor))) {
        best = OfficialFxRate(rate: p.value, effectiveDate: p.key,
          verifiedFor: verified, fetchedAt: h.fetchedAt);
      }
    }
    return best;
  }

  static List<MapEntry<DateTime, double>> cachedHistory(String currency) {
    final c = currency.toUpperCase();
    final all = <DateTime,double>{
      for (final p in _history[c]?.points ?? const <MapEntry<DateTime,double>>[]) p.key:p.value,
    };
    final daily = _daily?.forCurrency(c);
    if (daily != null) all[daily.effectiveDate] = daily.rate;
    final dates = all.keys.toList()..sort();
    // Графики в приложении используют локальные календарные даты.
    return [for (final d in dates) MapEntry(DateTime(d.year,d.month,d.day), all[d]!)];
  }

  /// История запрашивается с запасом до первой сделки, чтобы в первый
  /// выходной был известен действовавший курс. Новый диапазон дополняет
  /// только кэш ЦБ, старые FX:* ISS не читаются и не смешиваются с ним.
  static Future<List<MapEntry<DateTime,double>>> history(String currency, {
    required DateTime from,
    DateTime? through,
    DateTime? now,
    http.Client? client,
  }) async {
    final c = currency.toUpperCase();
    if (!_ids.containsKey(c)) return const [];
    final instant = (now ?? DateTime.now()).toUtc();
    final today = moscowDay(instant);
    final wanted = calendarDay(through ?? today);
    final end = wanted.isAfter(today) ? today : wanted;
    final start = calendarDay(from).subtract(_lookback);
    if (start.isAfter(end)) return const [];
    final old = _history[c];
    if (old != null && !old.from.isAfter(start) && !old.through.isBefore(end)) {
      return cachedHistory(c);
    }
    final active = _historyRequests[c];
    if (active != null) {
      await active;
      final done = _history[c];
      if (done != null && !done.from.isAfter(start) && !done.through.isBefore(end)) {
        return cachedHistory(c);
      }
      // Если параллельный запрос покрывал более короткий период, дополним
      // его. После сетевого отказа сработает общий backoff.
      if (_historyRequests[c] == active) return cachedHistory(c);
      return history(c, from: from, through: through, now: instant, client: client);
    }
    final last = _historyAttempts[c];
    if (last != null && instant.difference(last) < _retry) return cachedHistory(c);
    _historyAttempts[c] = instant;
    final future = _fetchHistory(c, start, end, instant, old, client);
    _historyRequests[c] = future;
    try {
      return await future;
    } finally {
      if (identical(_historyRequests[c], future)) _historyRequests.remove(c);
    }
  }

  static Future<List<MapEntry<DateTime,double>>> _fetchHistory(String code, DateTime start,
      DateTime end, DateTime instant, _CbrFxHistory? old, http.Client? client) async {
    try {
      final extend = old != null && !old.from.isAfter(start);
      final overlap = extend ? old.through.subtract(_lookback) : start;
      final askFrom = extend && overlap.isAfter(old.from) ? overlap : (extend ? old.from : start);
      final askEnd = old != null && old.through.isAfter(end) ? old.through : end;
      final xml = await _get(Uri.https(_host, '/scripts/XML_dynamic.asp', {
        'date_req1': _requestDate(askFrom),
        'date_req2': _requestDate(askEnd),
        'VAL_NM_RQ': _ids[code]!,
      }), client);
      final fresh = parseHistory(xml, currency: code, from: askFrom, through: askEnd);
      final map = <DateTime,double>{
        if (extend) for (final p in old.points) if (p.key.isBefore(askFrom)) p.key:p.value,
        for (final p in fresh) p.key:p.value,
      };
      final dates = map.keys.toList()..sort();
      final points = [for (final d in dates) MapEntry(d,map[d]!)];
      final record = _CbrFxHistory(extend ? old.from : start,askEnd,instant,points);
      await _box?.put('history:$code', jsonEncode({
        'from': record.from.toIso8601String(), 'through': record.through.toIso8601String(),
        'fetched': record.fetchedAt.toIso8601String(),
        'points': [for (final p in points) [p.key.toIso8601String(),p.value]],
      }));
      _history[code] = record;
      _historyAttempts.remove(code);
      version.value++;
    } catch (_) {
      // Не расширяем подтверждённый диапазон при неудачном ответе.
    }
    return cachedHistory(code);
  }
}
