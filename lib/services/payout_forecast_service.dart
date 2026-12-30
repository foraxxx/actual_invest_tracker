import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../models/plan.dart';
import '../models/purchase.dart';
import 'analytics_service.dart';
import 'asset_type_resolver.dart';
import 'tax_service.dart';
import 'currency_service.dart';
import 'dividend_history_service.dart';
import 'memo.dart';
import 'moex_service.dart';
import 'moex_sync_service.dart';
import 'online_settings_service.dart';
import 'storage_service.dart';

/// Прогноз выплат по портфелю на 12 месяцев вперёд — по объявленным биржей
/// купонам и дивидендам, а не по прошлым выплатам.
///
/// Для облигаций это почти точный расчёт: график купонов известен заранее на
/// весь срок. Для акций честно только то, что уже объявлено, — поэтому если по
/// бумаге объявленных дивидендов нет, берётся оценка по выплатам за прошлый
/// год (так же, как считалось раньше).
class PayoutForecastService {
  PayoutForecastService._();

  static final ValueNotifier<int> version = ValueNotifier(0);
  static final ValueNotifier<bool> loading = ValueNotifier(false);

  /// Тикер -> выплаты с биржи. Живёт в памяти: график купонов меняется редко,
  /// но и хранить его между запусками смысла нет.
  static final Map<String, List<MoexPayout>> _payouts = {};
  static final Map<String, bool> _loadedAsBond = {};
  static final Map<String, DateTime> _loadedAt = {};

  static bool get hasData => _payouts.isNotEmpty;
  static final _bondInFlight = <String, Future<List<MoexPayout>>>{};
  static final _bondAttemptAt = <String, DateTime>{};
  // Keep the last raw exchange reply separately from the legacy forecast
  // fallback. Comparison must not present an older complete schedule as new
  // when the latest response is empty or contains unknown coupon amounts.
  static final _lastBondReplies = <String, List<MoexPayout>>{};
  static final _lastBondErrors = <String, Object>{};
  static int _generation = 0;
  static bool _watching = false;
  static bool _forceAgain = false;

  /// Updated even when the dashboard is not mounted (purchase, restore, switch).
  static void watchTrades() {
    if (_watching) return;
    _watching = true;
    StorageService.dataVersion.addListener(() => unawaited(refresh()));
  }

  static List<MoexPayout> payoutsFor(String ticker) {
    final id = AssetTypeResolver.key(ticker);
    final type = AssetTypeResolver.resolve(id);
    final isBond = type == AssetType.bond || _loadedAsBond[id] == true;
    if (isBond) return _loadedAsBond[id] == true ? _payouts[id] ?? const [] : const [];
    // The card can refresh dividend history independently of the portfolio.
    // Always use its current classification, not a stale copied forecast flag.
    if (DividendHistoryService.of(id) != null) return DividendHistoryService.asPayouts(id);
    return _payouts[id] ?? const [];
  }

  /// The bond's card, the forecast, calendar and widgets all consume one
  /// schedule. Coalesce concurrent requests by exact normalized SECID.
  /// Empty/incomplete exchange replies remain retryable and never wipe an
  /// existing schedule. Do not invent amounts for coupons the issuer hasn't set.
  static Future<List<MoexPayout>> bondSchedule(String ticker, {
    bool force = false,
    Future<List<MoexPayout>> Function(String)? fetch,
  }) async {
    final id = AssetTypeResolver.key(ticker);
    if (id.isEmpty) return const [];
    final running = _bondInFlight[id];
    if (running != null) return running;
    final old = _loadedAsBond[id] == true ? _payouts[id] ?? const <MoexPayout>[] : const <MoexPayout>[];
    final now = DateTime.now();
    final last = _loadedAt[id];
    if (!force && old.isNotEmpty && last != null &&
        now.difference(last) < const Duration(hours: 24)) return old;
    final attempt = _bondAttemptAt[id];
    if (!force && attempt != null && now.difference(attempt) < const Duration(minutes: 2)) return old;

    final generation = _generation;
    _bondAttemptAt[id] = now;
    final request = () async {
      final rows = await (fetch?.call(id) ?? MoexService.fetchPayouts(id, isBond: true));
      final result = rows.where((p) => p.kind == 'Купон' || p.kind == 'Погашение номинала').toList()
        ..sort((a,b) => b.date.compareTo(a.date));
      if (_generation != generation) return result;
      _lastBondReplies[id] = List.unmodifiable(result);
      _lastBondErrors.remove(id);
      if (result.isEmpty) {
        _loadedAt.remove(id);
        return old;
      }
      // A successful positive schedule is authoritative, including date
      // changes. Never concatenate old and new dates (double-count risk).
      // A response without any usable coupon amounts must not destroy the
      // previously working schedule; it remains retryable.
      if (old.any((p) => p.kind == 'Купон' && p.amount > 0) &&
          !result.any((p) => p.kind == 'Купон' && p.amount > 0)) {
        _loadedAt.remove(id);
        return old;
      }
      _payouts[id] = List.unmodifiable(result);
      _loadedAsBond[id] = true;
      final complete = result.any((p) =>
          p.kind == 'Купон' && p.amount > 0 && !p.date.isBefore(now)) &&
          !result.any((p) => p.kind == 'Купон' && p.amount <= 0 && !p.date.isBefore(now));
      if (complete) {
        _loadedAt[id] = now;
      } else {
        _loadedAt.remove(id);
      }
      version.value++;
      return _payouts[id]!;
    }();
    _bondInFlight[id] = request;
    try {
      return await request;
    } catch (error) {
      if (_generation == generation) {
        _loadedAt.remove(id);
        _lastBondErrors[id] = error;
      }
      rethrow;
    } finally {
      if (identical(_bondInFlight[id], request)) _bondInFlight.remove(id);
    }
  }

  /// Последний необработанный ответ ISS, без сетевого запроса и подмены
  /// ответа устаревшим прогнозом. Пустой ответ остаётся пустым.
  static List<MoexPayout> cachedBondComparisonSchedule(String ticker) =>
      _lastBondReplies[AssetTypeResolver.key(ticker)] ?? const [];

  /// Та же загрузка и объединение параллельных запросов, но для сравнения
  /// важен последний необработанный ответ ISS, включая пустой/неполный.
  static Future<List<MoexPayout>> bondComparisonSchedule(
    String ticker, {
    bool force = false,
    Future<List<MoexPayout>> Function(String)? fetch,
  }) async {
    final id = AssetTypeResolver.key(ticker);
    final generation = _generation;
    final rows = await bondSchedule(id, force: force, fetch: fetch);
    if (generation != _generation) return rows;
    // The usual forecast throttles repeated failed requests and returns
    // old rows. Comparison must mark that fallback as stale/error instead
    // of silently presenting it as a new successful exchange response.
    final error = _lastBondErrors[id];
    if (error != null) throw error;
    return _lastBondReplies[id] ?? rows;
  }

  /// Загружает графики выплат для бумаг портфеля и для облигаций из активных
  /// планов.
  ///
  /// Облигации из планов нужны прогнозу стоимости: если план предполагает
  /// купить выпуск, которого в портфеле ещё нет, без его графика нельзя
  /// посчитать ни купоны, ни погашение. Эти записи лежат в том же кэше, но
  /// прогноз выплат на главной их не видит — он обходит только позиции.
  static Future<void> refresh({bool force = false}) async {
    if (!OnlineSettingsService.enabled) return;
    if (loading.value) {
      _forceAgain = _forceAgain || force;
      return;
    }
    final startTrades = StorageService.dataVersion.value;
    loading.value = true;
    try {
      final holdings = AnalyticsService.currentHoldings();
      final snapshot = MoexSyncService.marketSnapshot.value;
      final planBonds = <String>{
        for (final plan in StorageService.plans)
          if (plan.status == PlanStatus.active && plan.type == AssetType.bond) AssetTypeResolver.key(plan.ticker),
      };
      final portfolioBonds = <String>{
        for (final trade in StorageService.purchases)
          if (trade.type == AssetType.bond) AssetTypeResolver.key(trade.ticker),
        ...planBonds,
      };
      final portfolioStocks = <String>{
        for (final trade in StorageService.purchases)
          if (trade.type == AssetType.stock) AssetTypeResolver.key(trade.ticker),
      };
      final heldUpper = {for (final t in holdings.keys) AssetTypeResolver.key(t)};
      final tickers = <String>[
        ...holdings.keys,
        for (final t in planBonds)
          if (!heldUpper.contains(t)) t,
      ];
      for (final ticker in tickers.map(AssetTypeResolver.key).toSet()) {
        final upper = ticker;
        // Тип бумаги известен из сделки ещё до первой загрузки котировок.
        // Снимок MOEX остаётся дополнительным источником для старых данных,
        // где тип мог быть указан неверно.
        final isBond = portfolioBonds.contains(upper) || snapshot[upper]?.isBond == true ||
            AssetTypeResolver.resolve(upper) == AssetType.bond;
        if (isBond) {
          try {
            await bondSchedule(ticker, force: force);
          } catch (_) {
            // Keep the last confirmed schedule; retry on the next cycle.
          }
          continue;
        }
        final loadedAsBond = _loadedAsBond[ticker];
        final loadedAt = _loadedAt[ticker];
        final fresh = loadedAt != null &&
            DateTime.now().difference(loadedAt) < const Duration(hours: 24);
        if (!force && _payouts.containsKey(ticker) && loadedAsBond == isBond && fresh) {
          continue;
        }
        if (!isBond && portfolioStocks.contains(upper)) {
          // Дивиденды биржа больше не отдаёт бесплатно — история акций берётся
          // с Доход.ру и хранится на телефоне; ответ биржи, если он есть,
          // подмешивается.
          var moex = const <MoexPayout>[];
          try {
            moex = await MoexService.fetchPayouts(ticker, isBond: false);
          } catch (_) {}
          try {
            await DividendHistoryService.update(ticker, moex: moex, force: force);
          } catch (_) {
            // Сбой одной бумаги не должен останавливать обновление остальных.
          }
          if (_loadedAsBond[ticker] == true || AssetTypeResolver.resolve(ticker) == AssetType.bond) continue;
          _payouts[ticker] = DividendHistoryService.asPayouts(ticker);
          _loadedAsBond[ticker] = false;
          _loadedAt[ticker] = DateTime.now();
          continue;
        }
        try {
          final rows = await MoexService.fetchPayouts(ticker, isBond: false);
          if (_loadedAsBond[ticker] == true || AssetTypeResolver.resolve(ticker) == AssetType.bond) continue;
          _payouts[ticker] = rows;
          _loadedAsBond[ticker] = false;
          _loadedAt[ticker] = DateTime.now();
        } catch (_) {
          // Ошибку сети не кэшируем как «выплат нет»: следующий цикл
          // синхронизации должен снова попробовать получить весь календарь.
          if (_loadedAsBond[ticker] != true) {
            _payouts.remove(ticker);
            _loadedAsBond.remove(ticker);
            _loadedAt.remove(ticker);
          }
        }
      }
      version.value++;
    } finally {
      loading.value = false;
      final forceAgain = _forceAgain;
      _forceAgain = false;
      if (forceAgain || startTrades != StorageService.dataVersion.value) {
        unawaited(refresh(force: forceAgain));
      }
    }
  }

  static void clear() {
    _generation++;
    _lastBondReplies.clear();
    _lastBondErrors.clear();
    _bondInFlight.clear();
    _bondAttemptAt.clear();
    _payouts.clear();
    _loadedAsBond.clear();
    _loadedAt.clear();
    version.value++;
  }

  /// Ожидаемые выплаты по одной бумаге за 12 полных месяцев, начиная со
  /// следующего, — в рублях на всю текущую позицию.
  /// Налог удерживается только с дивидендов: купоны приходят целиком.
  static double netFactorFor(String kind) => kind == 'Дивиденд' ? netFactor : 1;

  /// Биржа публикует дивиденды до налога. В прогнозе показываем, сколько
  /// придёт на счёт: за вычетом НДФЛ по ставке из настроек (13% или 15%).
  static double get netFactor {
    // Налог с выплат удерживается всегда, независимо от того, показывать ли
    // налог с продаж. Ставка — из настроек ИИС этого портфеля, иначе общая.
    try {
      return 1 - TaxService.rate.clamp(0.0, 0.3);
    } catch (_) {
      return 1; // настройки налога ещё не загружены
    }
  }

  static ({double rub, String source}) forecastForTicker(String ticker, {DateTime? from}) {
    final holding = AnalyticsService.currentHoldings()[ticker];
    if (holding == null || holding.qty <= 0) return (rub: 0, source: 'нет позиции');

    final list = payoutsFor(ticker);
    final coupons = list.where((p) => p.kind == 'Купон').toList();

    final isBond = coupons.isNotEmpty || AssetTypeResolver.resolve(ticker) == AssetType.bond ||
        _loadedAsBond[AssetTypeResolver.key(ticker)] == true;
    final perUnit = isBond
        ? bondPerUnitRub(coupons, from: from)
        : _sharePerUnit([
            for (final p in list.where((p) => p.kind == 'Дивиденд'))
              MoexPayout(date: p.date, amount: payoutRub(p), currency: 'RUB',
                kind: p.kind, extra: p.extra, dateKnown: p.dateKnown),
          ], from: from);

    if (perUnit.value > 0) {
      // Convert each payment separately before summing, then apply the actual
      // quantity. The first entry may be amortization in another currency.
      return (rub: perUnit.value * holding.qty * (isBond ? 1 : netFactor), source: perUnit.source);
    }

    // Запасной вариант — только когда биржевой истории по бумаге нет вообще
    // (нет интернета или бумага не торгуется). Считаем по выплатам, которые
    // получил сам пользователь; это менее точно, потому что зависит от того,
    // когда именно он купил бумагу.
    if (list.isEmpty) {
      final history = AnalyticsService.dividendForecastByTicker()[ticker];
      return (rub: history?.last12mRub ?? 0, source: 'по моим выплатам');
    }
    return (rub: 0, source: 'выплат не ожидается');
  }

  /// Купоны: важна периодичность. По расстоянию между соседними выплатами
  /// определяем, сколько их в году, и берём годовую сумму — иначе бумага с
  /// полугодовым купоном выглядела бы вдвое доходнее квартальной при равном
  /// размере выплаты.
  @visibleForTesting
  static ({double value, String source}) bondPerUnitRub(List<MoexPayout> coupons, {
    DateTime? from, double Function(double, String)? convert,
  }) {
    final sorted = coupons.where((c) => c.kind == 'Купон' && c.dateKnown).toList()
      ..sort((a, b) => a.date.compareTo(b.date));
    final now = from ?? DateTime.now();
    final firstMonth = DateTime(now.year, now.month + 1);
    final horizon = DateTime(firstMonth.year, firstMonth.month + 12);
    final upcoming = sorted.where((c) => !c.date.isBefore(firstMonth)).toList();
    if (upcoming.isEmpty) return (value: 0, source: '');

    final withinYear = upcoming.where((c) => c.date.isBefore(horizon)).toList();

    // Периодичность нужна только для подписи; неизвестные суммы не выдумываем.
    final gaps = <int>[];
    for (int i = 1; i < sorted.length; i++) {
      final days = sorted[i].date.difference(sorted[i - 1].date).inDays;
      if (days > 20 && days < 400) gaps.add(days);
    }
    final medianGap = gaps.isEmpty ? 182 : (gaps..sort())[gaps.length ~/ 2];
    final perYear = (365 / medianGap).clamp(1.0, 12.0);

    final value = withinYear.where((c) => c.amount > 0).fold(0.0,
      (sum, c) => sum + (convert?.call(c.amount, payoutCurrency(c.currency)) ?? payoutRub(c)));

    final perYearLabel = perYear >= 11
        ? 'ежемесячно'
        : perYear >= 3.5
            ? 'ежеквартально'
            : perYear >= 1.8
                ? 'дважды в год'
                : 'раз в год';
    return (value: value, source: 'купоны $perYearLabel');
  }

  /// Тот же расчёт, что используется внутри, но доступный тестам: логика
  /// денежная, и проверять её хочется без Hive, сети и позиции в портфеле.
  static ({double value, String source}) dividendPerUnit(List<MoexPayout> dividends) =>
      _sharePerUnit(dividends);

  /// Дивиденды: считаем по годовой динамике самой бумаги.
  ///
  /// Раньше бралась сумма за последние 365 дней, а если её не было — среднее
  /// за три года. На растущем дивиденде это давало заниженный прогноз: у
  /// бумаги с выплатами 25 → 33 → 34 среднее равно 30, хотя следующая выплата
  /// заведомо больше последней. Теперь считается темп роста и переносится
  /// вперёд.
  static ({double value, String source}) _sharePerUnit(List<MoexPayout> dividends, {DateTime? from}) {
    if (dividends.isEmpty) return (value: 0, source: '');
    final now = from ?? DateTime.now();
    final firstMonth = DateTime(now.year, now.month + 1);
    final horizon = DateTime(firstMonth.year, firstMonth.month + 12);

    // Объявленные компанией выплаты и прогнозы аналитиков (Доход.ру) на
    // ближайшие 12 месяцев — то же, что заштриховано на графике в карточке
    // акции. Если они есть, прогноз строится по ним, а не по темпу роста.
    final ahead = [
      for (final d in dividends)
        if (d.amount > 0 &&
            (d.dateKnown || d.extra == DividendHistoryService.forecastMark) &&
            !d.date.isBefore(firstMonth) &&
            d.date.isBefore(horizon))
          d,
    ];
    if (ahead.isNotEmpty) {
      final sum = ahead.fold(0.0, (s, d) => s + d.amount);
      final hasForecast = ahead.any((d) => d.extra == DividendHistoryService.forecastMark);
      final hasAnnounced = ahead.any((d) => d.extra != DividendHistoryService.forecastMark);
      return (
        value: sum,
        source: !hasForecast
            ? 'объявленные дивиденды'
            : hasAnnounced
                ? 'объявленные и прогноз Доход.ру'
                : 'прогноз Доход.ру',
      );
    }

    // Суммы по календарным годам: компания может платить в несколько заходов,
    // и сравнивать надо годовые суммы, а не отдельные выплаты.
    final byYear = <int, double>{};
    for (final d in dividends) {
      if (d.amount <= 0) continue;
      // Без даты отсечки год выплаты неизвестен — в годовую статистику такую
      // строку класть нельзя.
      if (!d.dateKnown) continue;
      // Текущий год ещё не закончился: часть выплат за него могла быть, а
      // часть — нет. Если брать его как полный год, база прогноза окажется
      // заниженной, и та же неполная сумма ещё раз занизит темп роста —
      // ошибка складывается дважды. Считаем только по завершённым годам, а
      // уже объявленное за текущий год учитывается ниже, через announced.
      if (d.date.year >= now.year) continue;
      byYear[d.date.year] = (byYear[d.date.year] ?? 0) + d.amount;
    }
    if (byYear.isEmpty) {
      // Единственная известная выплата — в текущем году (бумага платит первый
      // год). Прогноз строим прямо по ней, без расчёта темпа.
      final thisYear = dividends
          .where((d) => d.dateKnown && d.amount > 0 && d.date.year == now.year)
          .fold(0.0, (sum, d) => sum + d.amount);
      if (thisYear <= 0) return (value: 0, source: '');
      return (value: thisYear, source: 'по прошлой выплате');
    }

    final years = byYear.keys.toList()..sort();
    final lastYear = years.last;
    final lastValue = byYear[lastYear]!;

    // Уже объявленные будущие выплаты — самая точная часть прогноза.
    final announced = dividends
        .where((d) => !d.date.isBefore(firstMonth) && d.date.isBefore(horizon))
        .fold(0.0, (sum, d) => sum + d.amount);

    // Темп роста — среднее геометрическое отношений соседних лет. Оно устойчивее
    // к одному аномальному году, чем простое отношение первого к последнему.
    final ratios = <double>[];
    for (int i = 1; i < years.length; i++) {
      final prev = byYear[years[i - 1]]!;
      final cur = byYear[years[i]]!;
      // Пропущенный год (компания не платила) ломает темп — такие пары не берём.
      if (prev <= 0 || cur <= 0) continue;
      if (years[i] - years[i - 1] != 1) continue;
      ratios.add(cur / prev);
    }

    double growth = 1;
    if (ratios.isNotEmpty) {
      double product = 1;
      for (final r in ratios) {
        product *= r;
      }
      growth = math.pow(product, 1 / ratios.length).toDouble();
      // Ограничиваем: один щедрый год не должен обещать вечный рост, а один
      // пропуск — вечное падение.
      growth = growth.clamp(0.75, 1.45);
    }

    // На сколько шагов роста смотрим вперёд. Если последняя известная выплата
    // была в прошлом году, следующая ожидается в этом — это один шаг, а не два.
    final yearsAhead = (now.year - lastYear).clamp(1, 3);
    final projected = lastValue * math.pow(growth, yearsAhead).toDouble();

    // Если выплату уже объявили, а она больше расчёта — доверяем бирже.
    final value = announced > projected ? announced : projected;
    if (value <= 0) return (value: 0, source: '');

    final growthPct = ((growth - 1) * 100).round();
    final source = announced > projected
        ? 'объявленные дивиденды'
        : ratios.isEmpty
            ? 'по прошлой выплате'
            : growthPct > 1
                ? 'рост ~$growthPct% в год'
                : growthPct < -1
                    ? 'снижение ~${growthPct.abs()}% в год'
                    : 'на уровне прошлых лет';
    return (value: value, source: source);
  }

  static String payoutCurrency(String currency) {
    final raw = currency.trim().toUpperCase();
    return (raw == 'SUR' || raw.isEmpty) ? 'RUB' : raw;
  }

  static double payoutRub(MoexPayout payout, {DateTime? date}) =>
      CurrencyService.toRub(payout.amount, payoutCurrency(payout.currency), date: date);

  /// Купоны в прогнозе на 12 месяцев (они приходят целиком, без налога).
  static double couponForecastTotal() => Memo.get('couponForecast', () {
        double total = 0;
        for (final ticker in AnalyticsService.currentHoldings().keys) {
          if (!payoutsFor(ticker).any((p) => p.kind == 'Купон')) continue;
          total += forecastForTicker(ticker).rub;
        }
        return total;
      });

  /// Прогноз по всему портфелю.
  static ({double total, int fromExchange, int fromHistory}) portfolioForecast() =>
      Memo.get('payoutForecast', _portfolioForecast);

  static ({double total, int fromExchange, int fromHistory}) _portfolioForecast() {
    double total = 0;
    int fromExchange = 0;
    int fromHistory = 0;

    for (final ticker in AnalyticsService.currentHoldings().keys) {
      final r = forecastForTicker(ticker);
      if (r.rub <= 0) continue;
      total += r.rub;
      if (r.source == 'по моим выплатам') {
        fromHistory++;
      } else {
        fromExchange++;
      }
    }
    return (total: total, fromExchange: fromExchange, fromHistory: fromHistory);
  }

  /// Тот же прогноз по портфелю, разложенный по 12 полным календарным
  /// месяцам, начиная со следующего. Итог всегда совпадает с
  /// [portfolioForecast]: меняется только
  /// распределение суммы по месяцам.
  ///
  /// Сначала используем объявленные будущие даты выплат. Если их ещё нет —
  /// сохраняем сезонность прошлых выплат бумаги с биржи, затем выплат самого
  /// пользователя. Равномерное распределение остаётся последним запасным
  /// вариантом, когда никаких дат нет.
  static Map<String, double> portfolioForecastByMonth({DateTime? from}) =>
      (from == null ? _forecastByMonthToday() : _forecastByMonth(from)).totals;

  /// То же, но с разбивкой каждого месяца по бумагам: месяц → бумага → рубли.
  /// Нужна календарю выплат, чтобы показать, от каких бумаг ждать деньги.
  /// Сумма по бумагам месяца совпадает с [portfolioForecastByMonth] с
  /// точностью до копеек округления.
  static Map<String, Map<String, double>> portfolioForecastByMonthDetailed({DateTime? from}) =>
      (from == null ? _forecastByMonthToday() : _forecastByMonth(from)).detail;

  static ({Map<String, double> totals, Map<String, Map<String, double>> detail}) _forecastByMonthToday() =>
      Memo.get('payoutByMonth', () => _forecastByMonth(DateTime.now()));

  static ({Map<String, double> totals, Map<String, Map<String, double>> detail}) _forecastByMonth(
    DateTime now,
  ) {
    final firstMonth = DateTime(now.year, now.month + 1);
    final months = List.generate(
      12,
      (i) => DateTime(firstMonth.year, firstMonth.month + i),
    );
    final result = <String, double>{
      for (final month in months) _monthKey(month): 0,
    };
    final detail = <String, Map<String, double>>{
      for (final month in months) _monthKey(month): <String, double>{},
    };
    final holdings = AnalyticsService.currentHoldings();

    double expected = 0;
    for (final entry in holdings.entries) {
      final ticker = entry.key;
      final annual = forecastForTicker(ticker, from: now).rub;
      if (annual <= 0) continue;
      expected += annual;

      final weights = List<double>.filled(months.length, 0);
      final payouts = payoutsFor(ticker);
      final horizon = DateTime(firstMonth.year, firstMonth.month + 12);

      // Объявленные выплаты точнее любой экстраполяции.
      for (final payout in payouts) {
        if (!_isForecastPayout(payout) ||
            payout.amount <= 0 ||
            payout.date.isBefore(firstMonth) ||
            !payout.date.isBefore(horizon)) {
          continue;
        }
        final index = _monthIndex(months, payout.date);
        if (index >= 0) weights[index] += payoutRub(payout);
      }

      // Если будущих дат пока нет, переносим в прогноз привычные месяцы
      // выплат эмитента. Берём до трёх последних лет, чтобы разовая старая
      // выплата не определяла календарь навсегда.
      if (_sum(weights) <= 0) {
        final historyStart = now.subtract(const Duration(days: 365 * 3));
        for (final payout in payouts) {
          if (!_isForecastPayout(payout) ||
              payout.amount <= 0 ||
              !payout.date.isBefore(now) ||
              payout.date.isBefore(historyStart)) {
            continue;
          }
          final index = months.indexWhere((month) => month.month == payout.date.month);
          if (index >= 0) weights[index] += payoutRub(payout);
        }
      }

      // Для бумаг без биржевой истории используем месяцы реальных выплат,
      // записанных пользователем. Это тот же источник, что и запасной
      // годовой прогноз в forecastForTicker.
      if (_sum(weights) <= 0) {
        final historyStart = now.subtract(const Duration(days: 365));
        for (final income in StorageService.incomes) {
          if (income.ticker.toUpperCase() != ticker.toUpperCase() ||
              income.amountNet <= 0 ||
              income.date.isBefore(historyStart) ||
              income.date.isAfter(now)) {
            continue;
          }
          final index = months.indexWhere((month) => month.month == income.date.month);
          if (index >= 0) weights[index] += CurrencyService.toRub(income.amountNet, income.currency, date: income.date);
        }
      }

      if (_sum(weights) <= 0) {
        for (int i = 0; i < weights.length; i++) {
          weights[i] = 1;
        }
      }

      final weightTotal = _sum(weights);
      for (int i = 0; i < months.length; i++) {
        final key = _monthKey(months[i]);
        final part = annual * weights[i] / weightTotal;
        result[key] = result[key]! + part;
        if (part > 0) detail[key]![ticker] = (detail[key]![ticker] ?? 0) + part;
      }
    }

    // Устраняем погрешность double, чтобы сумма столбцов и значение карточки
    // были буквально одним и тем же числом.
    final actual = result.values.fold(0.0, (sum, value) => sum + value);
    if (expected > 0 && result.isNotEmpty) {
      final lastNonZero = result.keys.toList().lastWhere(
            (key) => result[key]! > 0,
            orElse: () => result.keys.last,
          );
      result[lastNonZero] = result[lastNonZero]! + expected - actual;
    }
    return (totals: result, detail: detail);
  }

  static int _monthIndex(List<DateTime> months, DateTime date) =>
      months.indexWhere((month) => month.year == date.year && month.month == date.month);

  /// Попадает ли выплата в остаток текущего месяца.
  ///
  /// Отдельной функцией, чтобы правило можно было проверить тестами без Hive,
  /// сети и позиции в портфеле — оно решает, какие деньги пользователь увидит
  /// как «ближайшие».
  @visibleForTesting
  static bool isRestOfMonth(MoexPayout payout, DateTime now) {
    if (!_isForecastPayout(payout) || payout.amount <= 0) return false;
    // Без назначенной даты отсечки месяц выплаты неизвестен.
    if (!payout.dateKnown) return false;
    final today = DateTime(now.year, now.month, now.day);
    // Отсечка уже прошла — эти деньги либо получены, либо вот-вот придут и
    // учитываются как факт в доходах, а не как ожидание.
    if (payout.date.isBefore(today)) return false;
    return payout.date.isBefore(DateTime(now.year, now.month + 1));
  }

  static bool _isForecastPayout(MoexPayout payout) =>
      payout.kind == 'Купон' || payout.kind == 'Дивиденд';

  static String _monthKey(DateTime date) =>
      '${date.year}-${date.month.toString().padLeft(2, '0')}';

  static double _sum(List<double> values) =>
      values.fold(0.0, (sum, value) => sum + value);

  /// Сколько ещё ожидается получить до конца текущего месяца.
  ///
  /// Зачем это нужно отдельно. Прогноз намеренно считается за 12 ПОЛНЫХ
  /// месяцев, начиная со следующего: иначе итог сползал бы вниз по ходу
  /// месяца сам по себе, а доходность «в процентах годовых» считалась бы уже
  /// не от года. Но из-за этого выплата с отсечкой, скажем, послезавтра не
  /// попадает никуда: в полученные доходы ещё не попала, в прогноз уже не
  /// входит. Самое близкое событие оказывается невидимым — его и показывает
  /// это число.
  ///
  /// Считается ТОЛЬКО по объявленным биржей выплатам, без экстраполяции:
  /// ближайшие деньги должны быть фактом, а не оценкой. Поэтому сумма здесь
  /// не складывается с годовым прогнозом и не является его частью.
  static ({double rub, int payouts}) restOfCurrentMonth({DateTime? from}) {
    final r = _restOfCurrentMonth(from ?? DateTime.now());
    return (rub: r.rub, payouts: r.payouts);
  }

  /// Остаток текущего месяца по бумагам: бумага → рубли.
  static Map<String, double> restOfCurrentMonthByTicker({DateTime? from}) =>
      _restOfCurrentMonth(from ?? DateTime.now()).byTicker;

  static ({double rub, int payouts, Map<String, double> byTicker}) _restOfCurrentMonth(DateTime now) {
    double total = 0;
    int count = 0;
    final byTicker = <String, double>{};
    for (final entry in AnalyticsService.currentHoldings().entries) {
      final holding = entry.value;
      if (holding.qty <= 0) continue;
      final list = payoutsFor(entry.key);
      for (final payout in list) {
        if (!isRestOfMonth(payout, now)) continue;
        final rub = payoutRub(payout) * holding.qty * netFactorFor(payout.kind);
        total += rub;
        byTicker[entry.key] = (byTicker[entry.key] ?? 0) + rub;
        count++;
      }
    }
    return (rub: total, payouts: count, byTicker: byTicker);
  }

  /// Прогнозная доходность портфеля: ожидаемые выплаты к текущей стоимости.
  static double yieldPct() {
    final value = AnalyticsService.currentPortfolioValueRub();
    if (value <= 0) return 0;
    return portfolioForecast().total / value * 100;
  }

  /// Прогноз считается всегда: без интернета и без биржевых графиков он просто
  /// целиком опирается на прошлые выплаты.
  static bool get isReady => AnalyticsService.currentHoldings().isNotEmpty;
}
