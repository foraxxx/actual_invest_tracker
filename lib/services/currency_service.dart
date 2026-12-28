import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:http/http.dart' as http;

import 'cbr_fx_service.dart';

/// Одна точка истории курса: дата и значение курса к рублю
class RatePoint {
  final DateTime date;
  final double rate;
  /// Старые бэкапы не содержали источник. Не считаем их автоматически
  /// ручными или биржевыми — сохраняем без изменений как legacy.
  final String? source;
  const RatePoint({required this.date, required this.rate, this.source});

  Map<String, dynamic> toJson() => {
    'date': date.toIso8601String(), 'rate': rate,
    if (source != null) 'source': source,
  };
  factory RatePoint.fromJson(Map<String, dynamic> j) =>
      RatePoint(date: DateTime.parse(j['date']), rate: (j['rate'] as num).toDouble(),
        source: j['source'] is String ? j['source'] as String : null);
}

/// Метаданные расчётного курса для честной подписи на экранах.
class CurrencyRateInfo {
  final double rate;
  final String source;
  final DateTime? effectiveDate;
  final bool stale;
  const CurrencyRateInfo(this.rate, this.source, this.effectiveDate, this.stale);
}

/// Курсы валют к рублю. ЦБ — расчётная база; ручные/прежние точки истории
/// остаются в своём хранилище, чтобы не переписывать фактические сделки.
class CurrencyService {
  static const boxName = 'currency_rate_history';
  static late Box<String> _box; // key: currency, value: JSON-массив точек истории

  static final ValueNotifier<int> version = ValueNotifier(0);

  static const Map<String, double> _defaults = {
    'USD': 90.0,
    'EUR': 100.0,
    'CNY': 12.5,
  };

  static const List<String> trackedCurrencies = ['USD', 'EUR', 'CNY'];

  /// Ниже этого значения курс к рублю быть не может ни у одной из
  /// отслеживаемых валют. Служит защитой от мусора из сети: один неверно
  /// определённый инструмент на бирже — и вся история сделок пересчитается
  /// по курсу 0,08 ₽.
  static const double minPlausibleRate = 0.5;

  /// Разовая уборка: выкидывает из истории точки с невозможным курсом.
  /// Нужна тем, кому такие значения успели записаться до появления проверки.
  static Future<int> dropImplausiblePoints() async {
    int removed = 0;
    for (final currency in trackedCurrencies) {
      final points = _history(currency);
      final clean = points.where((p) => p.rate >= minPlausibleRate).toList();
      if (clean.length != points.length) {
        removed += points.length - clean.length;
        await _saveHistory(currency, clean);
      }
    }
    if (removed > 0) version.value++;
    return removed;
  }

  static bool _officialListening = false;

  static void _officialChanged() => version.value++;

  static Future<void> init() async {
    _box = await Hive.openBox<String>(boxName);
    _parsed.clear();
    _market.clear();
    await CbrFxService.init();
    if (!_officialListening) {
      CbrFxService.version.addListener(_officialChanged);
      _officialListening = true;
    }
    for (final currency in trackedCurrencies) {
      if (_history(currency).isEmpty) {
        await _saveHistory(currency, [RatePoint(date: DateTime.now(), rate: _defaults[currency]!, source: 'default')]);
      }
    }
  }

  static Future<bool> refreshOfficialRates({bool force = false, DateTime? now, http.Client? client}) =>
      CbrFxService.refreshCurrent(force: force, now: now, client: client);

  static Duration nextOfficialRefreshDelay([DateTime? now]) => CbrFxService.nextRefreshDelay(now);

  static Future<List<MapEntry<DateTime,double>>> officialHistory(String currency, {
    required DateTime from, DateTime? through, DateTime? now, http.Client? client,
  }) => CbrFxService.history(currency, from: from, through: through, now: now, client: client);

  static List<MapEntry<DateTime,double>> cachedOfficialHistory(String currency) =>
      CbrFxService.cachedHistory(currency);

  /// Разобранная история по валютам. Раньше JSON разбирался заново при
  /// каждом пересчёте суммы в рубли — а их тысячи на одну перерисовку.
  static final Map<String, List<RatePoint>> _parsed = {};

  static List<RatePoint> _points(String currency) => _parsed[currency] ??= () {
        final raw = _box.get(currency);
        if (raw == null) return <RatePoint>[];
        final list = (jsonDecode(raw) as List).cast<Map<String, dynamic>>();
        return list.map(RatePoint.fromJson).toList()..sort((a, b) => a.date.compareTo(b.date));
      }();

  static List<RatePoint> _history(String currency) => List.of(_points(currency));

  /// Курс с биржи по дням — чтобы прошлые суммы считались по курсу той даты,
  /// а не по ближайшему сохранённому вручную.
  static final Map<String, List<MapEntry<DateTime, double>>> _market = {};

  static void setMarketHistory(String currency, List<MapEntry<DateTime, double>> points) {
    final clean = [
      for (final p in points)
        if (p.value >= minPlausibleRate) p,
    ]..sort((a, b) => a.key.compareTo(b.key));
    if (clean.isEmpty) return;
    final old = _market[currency];
    if (old != null && old.length == clean.length && old.last.key == clean.last.key && old.last.value == clean.last.value) {
      return;
    }
    _market[currency] = clean;
    version.value++;
  }

  /// Курс с биржи на дату: последнее закрытие не позже этой даты, если оно
  /// не старше десяти дней.
  static double? _marketRate(String currency, DateTime date) {
    final points = _market[currency];
    if (points == null || points.isEmpty) return null;
    var lo = 0;
    var hi = points.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (points[mid].key.isAfter(date)) {
        hi = mid;
      } else {
        lo = mid + 1;
      }
    }
    if (lo == 0) return null;
    final p = points[lo - 1];
    return date.difference(p.key).inDays <= 10 ? p.value : null;
  }

  static Future<void> _saveHistory(String currency, List<RatePoint> points) async {
    _parsed.remove(currency);
    points.sort((a, b) => a.date.compareTo(b.date));
    await _box.put(currency, jsonEncode(points.map((p) => p.toJson()).toList()));
  }

  /// История курса валюты, отсортированная по дате (старые сверху)
  static List<RatePoint> historyFor(String currency) => _history(currency);

  /// Добавляет/обновляет точку курса на конкретную дату (день). Если точка
  /// на эту же дату уже есть — перезаписывает её.
  static Future<void> setRateAt(String currency, DateTime date, double rate, {String? source = 'manual'}) async {
    final day = DateTime(date.year, date.month, date.day);
    final points = _history(currency);
    points.removeWhere((p) => p.date.year == day.year && p.date.month == day.month && p.date.day == day.day);
    points.add(RatePoint(date: day, rate: rate, source: source));
    await _saveHistory(currency, points);
    version.value++;
  }

  static Future<void> deleteRateAt(String currency, DateTime date) async {
    final points = _history(currency);
    points.removeWhere((p) => p.date.year == date.year && p.date.month == date.month && p.date.day == date.day);
    await _saveHistory(currency, points);
    version.value++;
  }

  static String _code(String currency) => currency.trim().toUpperCase();

  static RatePoint? _exact(String currency, DateTime day) {
    for (final p in _points(currency)) {
      if (CbrFxService.calendarDay(p.date) == day) return p;
    }
    return null;
  }

  static RatePoint? _legacyAt(String currency, DateTime day) {
    final points = _points(currency);
    if (points.isEmpty) return null;
    RatePoint? best;
    for (final p in points) {
      if (!CbrFxService.calendarDay(p.date).isAfter(day)) {
        best = p;
      } else {
        break;
      }
    }
    return best ?? points.first;
  }

  /// Расчёт фактических сделок. Явно введённые курсы сохраняют приоритет,
  /// старые точные исторические отметки неизвестного происхождения не
  /// переписываются. На сегодня подтверждённый ЦБ вытесняет прежнее
  /// значение неизвестного источника (старый автоматический курс).
  static double rateFor(String currency, {DateTime? date}) {
    final c = _code(currency);
    if (c == 'RUB' || c == 'SUR' || c == 'RUR') return 1.0;
    final today = CbrFxService.moscowDay();
    final target = date == null ? today : CbrFxService.calendarDay(date);
    if (date != null) {
      final exact = _exact(c, target);
      if (exact != null && exact.source != 'default' &&
          (exact.source == 'manual' || target != today)) {
        return exact.rate;
      }
    }
    if (!target.isAfter(today)) {
      final official = CbrFxService.rateAt(c, target);
      if (official != null) return official.rate;
    }
    if (!target.isBefore(today)) {
      final latest = CbrFxService.current(c);
      if (latest != null) return latest.rate;
    }
    if (date != null) {
      // Совместимость с явной историей старого формата. Производственный
      // путь больше не загружает FX:* из ISS в расчётную базу.
      final market = _marketRate(c, date);
      if (market != null) return market;
    }
    return _legacyAt(c, target)?.rate ?? _defaults[c] ?? 1.0;
  }

  /// Оценка рыночной стоимости, а не цена покупки. Курс ЦБ на дату важнее
  /// ручной отметки, внесённой для отдельной фактической сделки.
  static double? officialMarketRate(String currency, {DateTime? date}) {
    final c = _code(currency);
    if (c == 'RUB' || c == 'SUR' || c == 'RUR') return 1.0;
    final today = CbrFxService.moscowDay();
    final target = date == null ? today : CbrFxService.calendarDay(date);
    if (!target.isAfter(today)) {
      final rate = CbrFxService.rateAt(c, target);
      if (rate != null) return rate.rate;
    }
    if (!target.isBefore(today)) return CbrFxService.current(c)?.rate;
    return null;
  }

  static double marketRateFor(String currency, {DateTime? date}) =>
      officialMarketRate(currency, date: date) ?? rateFor(currency, date: date);

  /// Источник и дата именно того курса, который применяется в оценке.
  static CurrencyRateInfo currentRateInfo(String currency) {
    final c = _code(currency);
    final today = CbrFxService.moscowDay();
    final official = CbrFxService.current(c);
    if (official != null) {
      return CurrencyRateInfo(official.rate, 'ЦБ РФ', official.effectiveDate,
        !official.isCurrent(today));
    }
    final legacy = _legacyAt(c, today);
    if (legacy == null || legacy.source == 'default') {
      return CurrencyRateInfo(legacy?.rate ?? _defaults[c] ?? 1.0, 'Резервный', null, true);
    }
    return CurrencyRateInfo(legacy.rate, 'Сохранённый', legacy.date, true);
  }

  static double currentRate(String currency) => marketRateFor(currency);

  static double toRub(double amount, String currency, {DateTime? date}) =>
      amount * rateFor(currency, date: date);

  static double toRubMarket(double amount, String currency, {DateTime? date}) =>
      amount * marketRateFor(currency, date: date);

}
