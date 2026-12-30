import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart' show rootBundle;
import 'package:http/io_client.dart';

import 'package:http/http.dart' as http;

import 'currency_service.dart';
import 'bond_price.dart';
import 'moex_sync_service.dart';

/// Котировка одной бумаги, приведённая к рублям за штуку.
class MoexQuote {
  final String ticker;
  final String shortName;

  /// Цена в рублях за одну бумагу, включая известный или расчётный НКД.
  final double price;
  final BondPrice? bondPrice;

  /// Из какого поля ответа взята цена — нужно, чтобы в диагностике было видно,
  /// почему приехало именно это число.
  final String sourceField;

  final String board;
  final String market;
  final int lotSize;

  /// Международный код бумаги. Мосбиржа картинок не отдаёт, но по ISIN
  /// логотип можно найти в других источниках.
  final String isin;

  /// Номинал облигации. Для акций и фондов — null.
  final double? faceValue;

  /// Валюта номинала облигации: у части выпусков он в долларах или юанях,
  /// хотя торгуется бумага в рублях.
  final String faceUnit;

  /// Валюта котировки из CURRENCYID; не является валютой номинала облигации.
  final String? tradingCurrency;

  /// Дата погашения облигации.
  final DateTime? matDate;

  /// Оборот за день в рублях — по нему удобно сортировать: сверху окажется то,
  /// что реально торгуется.
  final double turnover;

  /// Доходность к погашению, % — только у облигаций.
  final double? yieldPct;

  /// Ставка купона, % годовых. У флоатеров биржа её не знает заранее.
  final double? couponPercent;

  /// Период между купонами в днях.
  final int? couponPeriodDays;

  final DateTime fetchedAt;

  /// Тип бумаги по бирже (SECTYPE): 1 — обыкновенная акция, 2 —
  /// привилегированная, 9 — пай закрытого ПИФ, A — интервального, B —
  /// открытого, J — биржевого ПИФ, N — ETF. Пусто, если биржа не прислала.
  final String secType;

  /// Цена закрытия прошлого торгового дня, в тех же единицах, что [price]
  /// (у облигаций — уже в рублях). По ней считается изменение «за сегодня».
  final double? prevClose;

  const MoexQuote({
    required this.ticker,
    required this.shortName,
    required this.price,
    this.bondPrice,
    required this.sourceField,
    required this.board,
    required this.market,
    required this.fetchedAt,
    this.lotSize = 1,
    this.isin = '',
    this.faceValue,
    this.faceUnit = 'SUR',
    this.tradingCurrency,
    this.matDate,
    this.turnover = 0,
    this.yieldPct,
    this.couponPercent,
    this.couponPeriodDays,
    this.prevClose,
    this.secType = '',
  });

  /// Вид бумаги для подписи: «Акция», «БПИФ», «ЗПИФ», «ПИФ», «ETF»,
  /// «Облигация», «ОФЗ». Паи фондов торгуются и в основном режиме акций
  /// (TQBR), поэтому одного режима торгов мало — смотрим тип с биржи и
  /// название.
  String get kindLabel {
    if (board == 'TQOB') return 'ОФЗ';
    if (isBond || board == 'TQCB') return 'Облигация';
    final name = shortName.toUpperCase();
    switch (secType.toUpperCase()) {
      case 'J':
        return 'БПИФ';
      case '9':
        return 'ЗПИФ';
      case 'A':
      case 'B':
        return 'ПИФ';
      case 'N':
        return 'ETF';
    }
    if (name.contains('ЗПИФ')) return 'ЗПИФ';
    if (name.contains('БПИФ')) return 'БПИФ';
    if (name.contains('ПИФ')) return 'ПИФ';
    if (board == 'TQTF') return 'БПИФ';
    if (board == 'TQIF') return 'ЗПИФ';
    if (board == 'TQBR') return 'Акция';
    return 'Бумага';
  }

  /// Пай фонда (БПИФ, ЗПИФ, ПИФ, ETF), а не акция.
  bool get isFund => const {'БПИФ', 'ЗПИФ', 'ПИФ', 'ETF'}.contains(kindLabel);

  /// Акция компании.
  bool get isShare => kindLabel == 'Акция';

  /// Выпуск в валюте: номинал не в рублях.
  bool get isForeignCurrency {
    final unit = faceUnit.toUpperCase();
    return unit.isNotEmpty && unit != 'SUR' && unit != 'RUB';
  }

  /// Флоатер — купон привязан к ставке и заранее неизвестен.
  bool get isFloater => isBond && (couponPercent == null || couponPercent == 0);

  /// Сколько купонов в году по данным биржи.
  int? get couponsPerYear {
    final period = couponPeriodDays;
    if (period == null || period <= 0) return null;
    return (365 / period).round().clamp(1, 12);
  }

  /// Cached MOEX quotes retain the board even without a nominal or market.
  static bool isBondBoard(String board) =>
      const {'TQOB', 'TQCB', 'TQOD', 'TQOY'}.contains(board);

  bool get isBond => market == 'bonds' ||
      (market.isEmpty && (isBondBoard(board) || faceValue != null));
}

/// Stable issuer identity returned by MOEX for a security.  Unlike a ticker,
/// [id] is shared by an issuer's shares and bond issues, so it is suitable as
/// a cache key for company logos.
class MoexIssuerInfo {
  final String id;
  final String title;
  final String shortName;
  final String securityName;
  final String securityType;
  final String managementCompany;
  final String englishName;

  const MoexIssuerInfo({
    required this.id,
    required this.title,
    required this.shortName,
    required this.securityName,
    required this.securityType,
    this.managementCompany = '',
    this.englishName = '',
  });

  bool get isFund {
    final value = '$securityType $securityName'.toLowerCase();
    return value.contains('fund') ||
        value.contains('etf') ||
        value.contains('пай') ||
        value.contains('бпиф');
  }
}

/// Выплата по бумаге с биржи: дивиденд, купон или погашение номинала.
class MoexPayout {
  /// У дивидендов это дата закрытия реестра, у купонов — дата выплаты.
  final DateTime date;
  final double amount;
  final String currency;
  final String kind;
  final String? extra;

  /// Дату биржа знает не всегда: дивиденд уже рекомендован советом директоров,
  /// а дата отсечки ещё не назначена. Такие выплаты показываются как
  /// ожидаемые, но в расчёты по годам не идут — года у них фактически нет.
  final bool dateKnown;

  /// Для сравнения облигаций отличаем неизвестное значение от настоящего
  /// нулевого купона и неизвестную валюту от рублей. Старые потребители
  /// по-прежнему получают прежние amount/currency.
  final bool amountKnown;
  final bool currencyKnown;

  /// Ограничение пагинации либо пропущенная строка купона без даты:
  /// такой ответ нельзя считать полным графиком.
  final bool scheduleSourceComplete;

  const MoexPayout({
    required this.date,
    required this.amount,
    required this.currency,
    required this.kind,
    this.extra,
    this.dateKnown = true,
    this.amountKnown = true,
    this.currencyKnown = true,
    this.scheduleSourceComplete = true,
  });

  MoexPayout withScheduleSourceComplete(bool complete) => MoexPayout(
    date: date,
    amount: amount,
    currency: currency,
    kind: kind,
    extra: extra,
    dateKnown: dateKnown,
    amountKnown: amountKnown,
    currencyKnown: currencyKnown,
    scheduleSourceComplete: complete,
  );

  bool get isFuture => date.isAfter(DateTime.now());
}

/// Понятная человеку ошибка загрузки: показывается в настройках как есть.
class MoexException implements Exception {
  final String message;
  const MoexException(this.message);

  @override
  String toString() => message;
}

/// Биржевой индикативный курс, не расчётный официальный курс ЦБ.
class CurrencyMarketQuote {
  final String secId;
  final double rate;
  final String sourceField;
  final DateTime? observedAt;
  const CurrencyMarketQuote(this.secId, this.rate, this.sourceField, this.observedAt);
}

/// Клиент ISS API Московской биржи (https://iss.moex.com) — публичного и
/// бесплатного, без ключа и регистрации.
///
/// Важное про данные: бесплатный доступ отдаёт котировки с задержкой (обычно
/// 15 минут), а вне торговой сессии — цену последнего торгового дня. Поэтому
/// время котировки нужно показывать пользователю, а не выдавать её за текущую.
class MoexService {
  MoexService._();

  // The November APK includes this CA for ISS. Keep trust local to this host.
  static Future<http.Response> _issGet(Uri uri) async {
    if (uri.scheme != 'https' || uri.host != _host) {
      throw ArgumentError('Expected an HTTPS ISS endpoint');
    }
    final context = SecurityContext(withTrustedRoots: true);
    final pem = await rootBundle.load('android/app/src/main/res/raw/russian_trusted_root_ca.pem');
    context.setTrustedCertificatesBytes(pem.buffer.asUint8List(pem.offsetInBytes, pem.lengthInBytes));
    final client = IOClient(HttpClient(context: context));
    try {
      final request = http.Request('GET', uri)..followRedirects = false;
      final response = await client.send(request).timeout(_timeout);
      return await http.Response.fromStream(response).timeout(_timeout);
    } finally {
      client.close();
    }
  }

  static const _host = 'iss.moex.com';
  static const _timeout = Duration(seconds: 15);

  /// Режимы торгов, которые покрывают всё, что бывает в портфеле частного
  /// инвестора. Порядок важен: первое совпадение по тикеру выигрывает.
  static const List<({String market, String board})> boards = [
    (market: 'shares', board: 'TQBR'), // акции
    (market: 'shares', board: 'TQTF'), // биржевые фонды
    (market: 'shares', board: 'TQIF'), // паи закрытых и интервальных ПИФ
    (market: 'bonds', board: 'TQCB'), // корпоративные облигации
    (market: 'bonds', board: 'TQOD'),
    (market: 'bonds', board: 'TQOY'),
    (market: 'bonds', board: 'TQOB'), // ОФЗ
  ];

  /// Колонки запрашиваем явно — ответ по всему режиму иначе весит сотни
  /// килобайт, а на мобильном интернете это заметно.
  static const _securitiesColumns =
      'SECID,SHORTNAME,ISIN,PREVPRICE,PREVLEGALCLOSEPRICE,FACEVALUE,FACEUNIT,PREVDATE,MATDATE,LOTSIZE,'
      'COUPONPERCENT,COUPONVALUE,COUPONPERIOD,SECTYPE,ACCRUEDINT,CURRENCYID,NEXTCOUPON,SETTLEDATE';
  static const _marketdataColumns =
      'SECID,LAST,LCURRENTPRICE,MARKETPRICE,UPDATETIME,VALTODAY,YIELD';

  /// Загружает котировки по всем режимам и возвращает их по тикерам.
  ///
  /// Если [tickers] задан, лишнее отбрасывается — но запрос всё равно идёт
  /// целиком по режиму: четыре запроса на любой размер портфеля дешевле, чем
  /// по запросу на бумагу.
  static Future<Map<String, MoexQuote>> fetchQuotes({Set<String>? tickers}) async {
    final result = <String, MoexQuote>{};
    final errors = <String>[];

    if (tickers != null) {
      // A portfolio refresh asks MOEX only for the securities it actually
      // needs. The full board payloads are reserved for the Market screen.
      for (final ticker in tickers) {
        final upper = ticker.toUpperCase();
        final orderedBoards = upper.startsWith('SU') || upper.startsWith('RU')
            ? [...boards.where((b) => b.market == 'bonds'), ...boards.where((b) => b.market != 'bonds')]
            : boards;
        for (final board in orderedBoards) {
          try {
            final quotes = await fetchBoard(
              market: board.market,
              board: board.board,
              ticker: upper,
            );
            if (quotes.isEmpty) continue;
            result[upper] = quotes.first;
            break;
          } catch (e) {
            errors.add('${board.board}/$upper: $e');
          }
        }
      }
      if (result.isEmpty && errors.isNotEmpty) {
        throw MoexException(errors.join('\n'));
      }
      return result;
    }

    for (final b in boards) {
      try {
        final quotes = await fetchBoard(market: b.market, board: b.board);
        for (final q in quotes) {
          // Первый режим, где бумага нашлась, и остаётся источником.
          result.putIfAbsent(q.ticker, () => q);
        }
      } catch (e) {
        errors.add('${b.board}: $e');
      }
    }

    // Полный провал — это ошибка. Если хотя бы один режим ответил, работаем с
    // тем, что есть: у пользователя может не быть облигаций вовсе.
    if (result.isEmpty && errors.isNotEmpty) {
      throw MoexException(errors.join('\n'));
    }
    return result;
  }

  static double? _rate(String code, DateTime? day) {
    final unit = code.trim().toUpperCase();
    if (unit == 'RUB' || unit == 'SUR') return 1;
    if (!CurrencyService.trackedCurrencies.contains(unit)) return null;
    return CurrencyService.marketRateFor(unit, date: day);
  }

  static BondPrice? priceBond(Map<String, dynamic> sec, double percent, {
    required DateTime now, DateTime? previousDay,
  }) {
    final unit = (sec['FACEUNIT'] ?? '').toString();
    final settlementUnit = (sec['CURRENCYID'] ?? 'SUR').toString();
    final settlement = DateTime.tryParse((sec['SETTLEDATE'] ?? '').toString()) ?? now;
    return BondPrice.calculate(
      percent: percent,
      face: _toDouble(sec['FACEVALUE']) ?? 0,
      faceRate: _rate(unit, previousDay),
      settlementRate: _rate(settlementUnit, previousDay),
      settlement: previousDay ?? settlement,
      accrued: previousDay == null ? _toDouble(sec['ACCRUEDINT']) : null,
      coupon: _toDouble(sec['COUPONVALUE']),
      annualPercent: _toDouble(sec['COUPONPERCENT']),
      period: _toDouble(sec['COUPONPERIOD'])?.round(),
      nextCoupon: DateTime.tryParse((sec['NEXTCOUPON'] ?? '').toString()),
    );
  }

  /// Загружает один режим торгов целиком.
  static Future<List<MoexQuote>> fetchBoard({
    required String market,
    required String board,
    String? ticker,
  }) async {
    final suffix = ticker == null ? 'securities.json' : 'securities/$ticker.json';
    final uri = Uri.https(_host, '/iss/engines/stock/markets/$market/boards/$board/$suffix', {
      'iss.meta': 'off',
      'iss.only': 'securities,marketdata',
      'securities.columns': _securitiesColumns,
      'marketdata.columns': _marketdataColumns,
    });

    final http.Response response;
    try {
      response = await _issGet(uri);
    } catch (e) {
      throw MoexException('нет связи с биржей ($e)');
    }

    if (response.statusCode != 200) {
      throw MoexException('биржа ответила кодом ${response.statusCode}');
    }

    final Map<String, dynamic> json;
    try {
      json = jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
    } catch (e) {
      throw const MoexException('не удалось разобрать ответ биржи');
    }

    final securities = _table(json, 'securities');
    final marketdata = <String, Map<String, dynamic>>{
      for (final row in _table(json, 'marketdata'))
        if (row['SECID'] is String) row['SECID'] as String: row,
    };

    final now = DateTime.now();
    final isBondMarket = market == 'bonds';
    final quotes = <MoexQuote>[];

    for (final sec in securities) {
      final ticker = sec['SECID'];
      if (ticker is! String || ticker.isEmpty) continue;

      final md = marketdata[ticker] ?? const <String, dynamic>{};
      final faceValue = isBondMarket ? _toDouble(sec['FACEVALUE']) : null;

      // Приоритет: цена последней сделки, затем текущая расчётная, затем
      // рыночная, и лишь потом закрытие прошлого дня. Ночью и в выходные
      // живых сделок нет, поэтому запасные варианты обязательны.
      final candidates = <(String, double?)>[
        ('LAST', _toDouble(md['LAST'])),
        ('LCURRENTPRICE', _toDouble(md['LCURRENTPRICE'])),
        ('MARKETPRICE', _toDouble(md['MARKETPRICE'])),
        ('PREVPRICE', _toDouble(sec['PREVPRICE'])),
        ('PREVLEGALCLOSEPRICE', _toDouble(sec['PREVLEGALCLOSEPRICE'])),
      ];

      String? field;
      double? raw;
      for (final c in candidates) {
        if (c.$2 != null && c.$2! > 0) {
          field = c.$1;
          raw = c.$2;
          break;
        }
      }
      if (raw == null || field == null) continue;

      // Облигации на бирже котируются в процентах от номинала: 110,5 значит
      // 110,5% от 1000 ₽, то есть 1105 ₽. В приложении цены хранятся в рублях,
      // поэтому пересчитываем сразу здесь.
      final code = (sec['FACEUNIT'] ?? '').toString().trim().toUpperCase();
      final unit = !isBondMarket || code == 'SUR' ? 'RUB' : code;
      if (isBondMarket && (faceValue == null || faceValue <= 0)) continue;
      final bond = isBondMarket ? priceBond(sec, raw, now: now) : null;
      if (isBondMarket && bond == null) continue;
      final price = bond?.totalRub ?? raw;
      final prevDate = DateTime.tryParse((sec['PREVDATE'] ?? '').toString());

      // Закрытие прошлого дня — для изменения «за сегодня». Официальное
      // закрытие точнее, цена последней сделки вчера — запасной вариант.
      double? prevRaw = _toDouble(sec['PREVLEGALCLOSEPRICE']);
      if (prevRaw == null || prevRaw <= 0) prevRaw = _toDouble(sec['PREVPRICE']);
      final prevClose = prevRaw == null || prevRaw <= 0
          ? null
          : isBondMarket
              ? priceBond(sec, prevRaw, now: now, previousDay: prevDate)?.totalRub
              : prevRaw;

      quotes.add(MoexQuote(
        ticker: ticker,
        shortName: (sec['SHORTNAME'] as String?) ?? ticker,
        price: price,
        bondPrice: bond,
        sourceField: field,
        board: board,
        market: market,
        lotSize: (_toDouble(sec['LOTSIZE'])?.round().clamp(1, 1000000) ?? 1).toInt(),
        isin: (sec['ISIN'] as String?) ?? '',
        faceValue: faceValue,
        faceUnit: unit,
        tradingCurrency: sec['CURRENCYID']?.toString(),
        matDate: DateTime.tryParse('${sec['MATDATE']}'),
        turnover: _toDouble(md['VALTODAY']) ?? 0,
        yieldPct: _toDouble(md['YIELD']),
        couponPercent: _toDouble(sec['COUPONPERCENT']),
        couponPeriodDays: _toDouble(sec['COUPONPERIOD'])?.round(),
        fetchedAt: now,
        prevClose: prevClose,
        secType: '${sec['SECTYPE'] ?? ''}',
      ));
    }

    return quotes;
  }


  // Только точные рублёвые пары. USD/RUB снова торгуется с 16.02.2026
  // как расчётный инструмент с рублёвыми расчётами, без поставки USD.
  // Встречающийся на странице ISS SECID отличается от SHORTNAME.
  static const _currencyPairs = <String,List<String>>{
    'USD': ['USD000UTSTOM', 'USDRUB_TOM', 'USD000000TOD', 'USDRUB_TOD'],
    'EUR': ['EUR_RUB__TOM', 'EURRUB_TOM', 'EUR_RUB__TOD', 'EURRUB_TOD'],
    'CNY': ['CNYRUB_TOM', 'CNYRUB_TOD'],
  };

  static final Map<String, String> resolvedCurrencySecIds = {};
  static final Set<String> unavailableCurrencies = {};
  static final Map<String, CurrencyMarketQuote> marketCurrencyQuotes = {};

  static Map<String, dynamic>? _matchingCurrencyRow(List<Map<String,dynamic>> rows,
      String currency, String id) {
    for (final row in rows) {
      if ('${row['SECID']}'.toUpperCase() != id) continue;
      final face = '${row['FACEUNIT'] ?? ''}'.trim().toUpperCase();
      final quote = '${row['CURRENCYID'] ?? ''}'.trim().toUpperCase();
      if (face.isNotEmpty && face != currency) continue;
      if (quote.isNotEmpty && !const {'RUB','SUR','RUR'}.contains(quote)) continue;
      return row;
    }
    return null;
  }

  static DateTime? _currencyObservationDate(Map<String,dynamic> md) {
    final system = DateTime.tryParse('${md['SYSTIME'] ?? ''}');
    final trade = DateTime.tryParse('${md['TRADEDATE'] ?? ''}');
    if (trade != null) return trade;
    // UPDATETIME без даты не выдаём за сегодняшнюю котировку.
    return system;
  }

  /// Чистый парсер для регрессий: исключает свопы/кроссы по точным SECID
  /// и сообщает дату источника, если её вернул ISS.
  static Map<String, CurrencyMarketQuote> parseCurrencyMarketQuotes(Map<String,dynamic> json) {
    final rows = _table(json,'securities');
    final md = <String,Map<String,dynamic>>{
      for (final r in _table(json,'marketdata')) if (r['SECID'] is String)
        r['SECID'] as String:r,
    };
    final result = <String,CurrencyMarketQuote>{};
    bool valid(double? value) => value != null && value.isFinite &&
        value >= CurrencyService.minPlausibleRate;
    for (final e in _currencyPairs.entries) {
      CurrencyMarketQuote? fallback;
      for (final id in e.value) {
        final row = _matchingCurrencyRow(rows,e.key,id);
        if (row == null) continue;
        final secId = row['SECID'] as String;
        final m = md[secId] ?? const <String,dynamic>{};
        final trades = _toDouble(m['NUMTRADES']);
        // При явном нуле торгов LAST/MARKETPRICE могут быть старой
        // расчётной ценой; берём закрытие с датой PREVDATE.
        if (trades == null || trades > 0) {
          for (final field in const ['LAST','MARKETPRICE']) {
            final value = _toDouble(m[field]);
            if (valid(value)) {
              result[e.key] = CurrencyMarketQuote(secId,value!,field,_currencyObservationDate(m));
              break;
            }
          }
        }
        if (result.containsKey(e.key)) break;
        final previous = _toDouble(row['PREVPRICE']);
        if (fallback == null && valid(previous)) {
          fallback = CurrencyMarketQuote(secId,previous!,'PREVPRICE',
            DateTime.tryParse('${row['PREVDATE'] ?? ''}'));
        }
      }
      if (!result.containsKey(e.key) && fallback != null) result[e.key] = fallback;
    }
    return result;
  }

  /// Биржевые валютные котировки — только для экрана «Биржа».
  /// Официальный ЦБ загружается другим, независимым запросом.
  static Future<Map<String, double>> fetchCurrencyRates() async {
    final uri = Uri.https(_host, '/iss/engines/currency/markets/selt/boards/CETS/securities.json', {
      'iss.meta': 'off',
      'iss.only': 'securities,marketdata',
      'securities.columns': 'SECID,SHORTNAME,FACEUNIT,CURRENCYID,PREVPRICE,PREVDATE',
      'marketdata.columns': 'SECID,LAST,MARKETPRICE,UPDATETIME,SYSTIME,TRADEDATE,NUMTRADES',
    });
    final json = await _getJson(uri);
    final rows = _table(json,'securities');
    final parsed = parseCurrencyMarketQuotes(json);
    resolvedCurrencySecIds.clear();
    marketCurrencyQuotes
      ..clear()
      ..addAll(parsed);
    unavailableCurrencies.clear();
    for (final e in _currencyPairs.entries) {
      // Для графика можно сохранить известный инструмент и когда текущая
      // цена отсутствует — это не делает его расчётным курсом.
      for (final id in e.value) {
        final row = _matchingCurrencyRow(rows,e.key,id);
        if (row != null) {
          resolvedCurrencySecIds[e.key] = parsed[e.key]?.secId ?? row['SECID'] as String;
          break;
        }
      }
      if (!parsed.containsKey(e.key)) unavailableCurrencies.add(e.key);
    }
    return {for (final e in parsed.entries) e.key:e.value.rate};
  }

  /// История закрытий: используется для графиков на вкладке «Биржа».
  /// [path] — раздел ISS, [secId] — инструмент.
  static Future<List<MapEntry<DateTime, double>>> _fetchHistory({
    required String path,
    required DateTime from,
  }) async {
    final points = <MapEntry<DateTime, double>>[];
    // ISS отдаёт историю страницами по 100 строк.
    for (int start = 0; start < 1000; start += 100) {
      final uri = Uri.https(_host, path, {
        'iss.meta': 'off',
        'iss.only': 'history',
        'history.columns': 'TRADEDATE,CLOSE',
        'from': '${from.year}-${from.month.toString().padLeft(2, '0')}-${from.day.toString().padLeft(2, '0')}',
        'start': '$start',
      });
      final rows = _table(await _getJson(uri), 'history');
      if (rows.isEmpty) break;
      for (final r in rows) {
        final date = DateTime.tryParse('${r['TRADEDATE']}');
        final close = _toDouble(r['CLOSE']);
        if (date != null && close != null && close > 0) {
          points.add(MapEntry(date, close));
        }
      }
      if (rows.length < 100) break;
    }
    points.sort((a, b) => a.key.compareTo(b.key));
    return points;
  }





  /// Кэш «ISIN → тикер на бирже». Один и тот же ISIN встречается в отчёте
  /// десятки раз, а спрашивать биржу нужно один раз.
  static final Map<String, String?> _tickerByIsin = {};

  /// Ищет бумагу на бирже по ISIN. Нужен для импорта брокерских отчётов: там
  /// тикеров нет, только название и ISIN. В отличие от списка котировок,
  /// поиск находит и то, что уже не торгуется, — а именно такие бумаги и
  /// оставались неопознанными.
  static Future<String?> tickerByIsin(String isin) async {
    final key = isin.trim().toUpperCase();
    if (key.isEmpty) return null;
    if (_tickerByIsin.containsKey(key)) return _tickerByIsin[key];

    try {
      final uri = Uri.https(_host, '/iss/securities.json', {
        'q': key,
        'iss.meta': 'off',
        'iss.only': 'securities',
        'securities.columns': 'secid,isin,primary_boardid,is_traded',
        'limit': '20',
      });
      final rows = _table(await _getJson(uri), 'securities');

      String? exact;
      for (final r in rows) {
        if ('${r['isin']}'.trim().toUpperCase() != key) continue;
        final secid = '${r['secid']}'.trim();
        if (secid.isEmpty) continue;
        // Торгуемая бумага предпочтительнее: у одного эмитента бывают старые
        // выпуски с тем же ISIN в архиве.
        if ('${r['is_traded']}' == '1') {
          exact = secid;
          break;
        }
        exact ??= secid;
      }

      _tickerByIsin[key] = exact;
      return exact;
    } catch (_) {
      // Нет сети — просто не смогли опознать, импорт продолжится без этой бумаги.
      return null;
    }
  }


  /// ISIN бумаги по её тикеру — нужен для поиска логотипа по эмитенту.
  /// Полное название бумаги — им ищется логотип эмитента в Викиданных.
  static Future<String?> nameOf(String secid) async {
    final key = secid.trim().toUpperCase();
    if (key.isEmpty) return null;
    if (_nameCache.containsKey(key)) return _nameCache[key];
    try {
      final uri = Uri.https(_host, '/iss/securities/$key.json', {
        'iss.meta': 'off',
        'iss.only': 'description',
        'description.columns': 'name,value',
      });
      String? name;
      for (final r in _table(await _getJson(uri), 'description')) {
        final field = '${r['name']}'.toUpperCase();
        if (field == 'NAME' || field == 'SHORTNAME') {
          name ??= '${r['value']}'.trim();
        }
      }
      _nameCache[key] = name;
      return name;
    } catch (_) {
      return null;
    }
  }

  static final Map<String, String?> _nameCache = {};

  static Future<String?> isinOf(String secid) async {
    final key = secid.trim().toUpperCase();
    if (key.isEmpty) return null;

    // Сначала смотрим то, что уже загружено с котировками.
    for (final q in MoexSyncService.marketSnapshot.value.values) {
      if (q.ticker.toUpperCase() == key && q.isin.isNotEmpty) return q.isin;
    }

    try {
      final uri = Uri.https(_host, '/iss/securities.json', {
        'q': key,
        'iss.meta': 'off',
        'iss.only': 'securities',
        'securities.columns': 'secid,isin',
        'limit': '10',
      });
      for (final r in _table(await _getJson(uri), 'securities')) {
        if ('${r['secid']}'.trim().toUpperCase() == key) {
          final isin = '${r['isin']}'.trim();
          if (isin.isNotEmpty) return isin;
        }
      }
    } catch (_) {
      // Без ISIN просто попробуем логотип по тикеру.
    }
    return null;
  }

  /// Кэш «бумага → бумага эмитента, у которой стоит искать логотип».
  static final Map<String, String?> _issuerProxy = {};
  static final Map<String, String?> _issuerShareById = {};

  static final Map<String, MoexIssuerInfo?> _issuerInfoCache = {};

  /// Returns the issuer itself, including issuers that have no listed shares.
  /// This is the primary identity for logos; [issuerShareFor] remains only as
  /// an additional source of a ticker/ISIN understood by broker CDNs.
  static Future<MoexIssuerInfo?> issuerInfoFor(String secid) async {
    final key = secid.trim().toUpperCase();
    if (key.isEmpty) return null;
    if (_issuerInfoCache.containsKey(key)) return _issuerInfoCache[key];

    try {
      final uri = Uri.https(_host, '/iss/securities/$key.json', {
        'iss.meta': 'off',
        'iss.only': 'description',
        'description.columns': 'name,value',
      });
      final values = <String, String>{};
      for (final row in _table(await _getJson(uri), 'description')) {
        final name = '${row['name']}'.trim().toUpperCase();
        final value = '${row['value']}'.trim();
        if (name.isNotEmpty && value.isNotEmpty && value != 'null') {
          values[name] = value;
        }
      }

      final id = values['EMITENT_ID'] ?? '';
      final title = values['EMITENT_TITLE'] ?? '';
      if (id.isEmpty || title.isEmpty) {
        _issuerInfoCache[key] = null;
        return null;
      }
      final info = MoexIssuerInfo(
        id: id,
        title: title,
        shortName: values['EMITENT_SHORTNAME'] ?? values['SHORTNAME'] ?? '',
        securityName: values['NAME'] ?? values['SHORTNAME'] ?? key,
        securityType: values['TYPE'] ?? values['GROUP'] ?? '',
        managementCompany: values['MANAGEMENT_COMPANY'] ??
            values['MANAGEMENTCOMPANY'] ??
            values['ASSET_MANAGER'] ??
            '',
        englishName: values['EMITENT_TITLE_EN'] ??
            values['EMITENT_ENGLISH_NAME'] ??
            values['LATNAME'] ??
            '',
      );
      _issuerInfoCache[key] = info;
      return info;
    } catch (_) {
      return null;
    }
  }

  /// Находит у того же эмитента акцию — её логотип и берём для облигации.
  ///
  /// У облигаций собственных логотипов почти нигде нет, а у эмитента есть.
  /// Поэтому для «Сбербанк оббП775» логотип ищется по SBER: картинка та же,
  /// что показывает и приложение брокера.
  static Future<String?> issuerShareFor(String secid) async {
    final key = secid.trim().toUpperCase();
    if (key.isEmpty) return null;
    if (_issuerProxy.containsKey(key)) return _issuerProxy[key];

    final identity = await issuerInfoFor(key);
    if (identity != null && _issuerShareById.containsKey(identity.id)) {
      final cached = _issuerShareById[identity.id];
      _issuerProxy[key] = cached;
      return cached;
    }

    try {
      // Описание бумаги: оттуда берём идентификатор и название эмитента.
      final descUri = Uri.https(_host, '/iss/securities/$key.json', {
        'iss.meta': 'off',
        'iss.only': 'description',
        'description.columns': 'name,value',
      });
      final rows = _table(await _getJson(descUri), 'description');

      String? emitentId;
      String? emitentTitle;
      for (final r in rows) {
        final name = '${r['name']}'.toUpperCase();
        final value = '${r['value']}';
        if (name == 'EMITENT_ID') emitentId = value;
        if (name == 'EMITENT_TITLE') emitentTitle = value;
      }
      if (emitentTitle == null || emitentTitle.isEmpty) {
        _issuerProxy[key] = null;
        return null;
      }

      // Ищем бумаги того же эмитента и берём акцию.
      final searchUri = Uri.https(_host, '/iss/securities.json', {
        'q': emitentTitle,
        'iss.meta': 'off',
        'iss.only': 'securities',
        'securities.columns': 'secid,isin,type,emitent_id,is_traded',
        'limit': '50',
      });
      final found = _table(await _getJson(searchUri), 'securities');

      String? best;
      for (final r in found) {
        final type = '${r['type']}';
        if (!type.contains('share')) continue;
        if (emitentId != null && '${r['emitent_id']}' != emitentId) continue;
        final candidate = '${r['secid']}'.trim();
        if (candidate.isEmpty) continue;
        // Обыкновенная акция предпочтительнее привилегированной: логотип у них
        // один, но обыкновенная чаще есть в справочниках.
        if (type == 'common_share') {
          best = candidate;
          break;
        }
        best ??= candidate;
      }

      _issuerProxy[key] = best;
      if (emitentId != null && emitentId.isNotEmpty) {
        _issuerShareById[emitentId] = best;
      }
      return best;
    } catch (_) {
      return null;
    }
  }


  /// Общий разбор ответа ISS (отдельно от сети для проверок формата).
  /// Сохраняет прежние значения amount/currency для существующих прогнозов,
  /// но отмечает, какие именно поля биржа действительно сообщила.
  static ({List<MoexPayout> rows, bool couponDatesKnown}) parseBondPayoutRows(
    Iterable<Map<String, dynamic>> coupons,
    Iterable<Map<String, dynamic>> amortizations,
  ) {
    final result = <MoexPayout>[];
    var datesKnown = true;
    void append(Map<String, dynamic> row, {required bool coupon}) {
      final r = <String, dynamic>{
        for (final e in row.entries) e.key.toLowerCase(): e.value,
      };
      final date = DateTime.tryParse('${r[coupon ? 'coupondate' : 'amortdate']}');
      if (date == null) {
        if (coupon) datesKnown = false;
        return;
      }
      final amount = _toDouble(r['value']);
      final currency = r['faceunit'];
      final prc = coupon ? _toDouble(r['valueprc']) : null;
      result.add(MoexPayout(
        date: date,
        amount: amount ?? 0,
        currency: '${currency ?? 'RUB'}',
        kind: coupon ? 'Купон' : 'Погашение номинала',
        extra: prc != null ? '${prc.toStringAsFixed(2)}% годовых' : null,
        amountKnown: amount != null && amount.isFinite && amount >= 0,
        currencyKnown: currency is String && currency.trim().isNotEmpty,
      ));
    }

    for (final row in coupons) {
      append(row, coupon: true);
    }
    for (final row in amortizations) {
      append(row, coupon: false);
    }
    return (
      rows: datesKnown
          ? result
          : result.map((p) => p.withScheduleSourceComplete(false)).toList(),
      couponDatesKnown: datesKnown,
    );
  }

  /// Выплата по бумаге: дивиденд у акции или купон у облигации.
  static Future<List<MoexPayout>> fetchPayouts(String ticker, {bool isBond = false}) async {
    final upper = ticker.toUpperCase();
    if (isBond) {
      // График купонов отдаётся страницами по 20 строк, а у длинных выпусков
      // их несколько десятков — забираем всё, иначе история обрывается.
      final result = <MoexPayout>[];
      var exhausted = false;
      var datesKnown = true;
      for (int start = 0; start < 400; start += 20) {
        final uri = Uri.https(_host, '/iss/securities/$upper/bondization.json', {
          'iss.meta': 'off',
          'iss.only': 'coupons,amortizations',
          'coupons.columns': 'coupondate,value,valueprc,faceunit',
          'amortizations.columns': 'amortdate,value,faceunit',
          'start': '$start',
        });
        final json = await _getJson(uri);
        final coupons = _table(json, 'coupons');
        final amortizations = _table(json, 'amortizations');
        if (coupons.isEmpty && amortizations.isEmpty) {
          exhausted = true;
          break;
        }

        final page = parseBondPayoutRows(coupons, amortizations);
        result.addAll(page.rows);
        datesKnown = datesKnown && page.couponDatesKnown;
        if (coupons.length < 20 && amortizations.length < 20) {
          exhausted = true;
          break;
        }
      }
      result.sort((a, b) => b.date.compareTo(a.date));
      return exhausted && datesKnown
          ? result
          : result.map((p) => p.withScheduleSourceComplete(false)).toList();
    }

    // Запрос делается дважды. Сначала — с явным списком колонок, он экономит
    // трафик. Если ответ пустой, повторяем БЕЗ фильтра колонок: биржа время от
    // времени переименовывает поля, и тогда отфильтрованный запрос возвращает
    // пустую таблицу вместо данных, а история дивидендов молча исчезает из
    // карточки. Полный ответ по одной бумаге весит немного.
    var rows = _table(
      await _getJson(Uri.https(_host, '/iss/securities/$upper/dividends.json', {
        'iss.meta': 'off',
        'iss.only': 'dividends',
        'dividends.columns': 'registryclosedate,value,currencyid',
      })),
      'dividends',
    );
    if (rows.isEmpty) {
      rows = _table(
        await _getJson(Uri.https(_host, '/iss/securities/$upper/dividends.json', {
          'iss.meta': 'off',
          'iss.only': 'dividends',
        })),
        'dividends',
      );
    }

    final result = <MoexPayout>[];
    for (final r in rows) {
      // Колонки читаем без учёта регистра: в разных ответах ISS встречается и
      // registryclosedate, и REGISTRYCLOSEDATE.
      final row = <String, dynamic>{
        for (final e in r.entries) e.key.toLowerCase(): e.value,
      };
      final amount = _toDouble(row['value']) ?? 0;
      final date = DateTime.tryParse('${row['registryclosedate']}');
      // Совсем пустая строка (ни суммы, ни даты) в списке ни к чему.
      if (amount <= 0 && date == null) continue;
      result.add(MoexPayout(
        // Совет директоров рекомендует дивиденд задолго до того, как биржа
        // проставит дату отсечки. Раньше такие строки отбрасывались целиком, и
        // объявленная выплата просто не появлялась. Теперь она показывается
        // как ожидаемая, с пометкой вместо даты.
        date: date ?? DateTime.now().add(const Duration(days: 365 * 5)),
        amount: amount,
        currency: '${row['currencyid'] ?? 'RUB'}',
        kind: 'Дивиденд',
        extra: date == null ? 'дата отсечки не назначена' : null,
        dateKnown: date != null,
      ));
    }
    result.sort((a, b) => b.date.compareTo(a.date));
    return result;
  }

  /// Отраслевые индексы Мосбиржи: состав каждого — это готовый список бумаг
  /// сектора. Другого источника отраслей у ISS нет, зато этот официальный.
  static const Map<String, String> sectorIndices = {
    'MOEXOG': 'Нефть и газ',
    'MOEXEU': 'Электроэнергетика',
    'MOEXTL': 'Телекоммуникации',
    'MOEXMM': 'Металлы и добыча',
    'MOEXFN': 'Финансы',
    'MOEXCN': 'Потребительский сектор',
    'MOEXTN': 'Транспорт',
    'MOEXIT': 'Информационные технологии',
    'MOEXRE': 'Строительство',
    'MOEXCH': 'Химия и нефтехимия',
  };

  /// Тикер -> отрасль, собранное по составам отраслевых индексов.
  static Future<Map<String, String>> fetchSectorMap() async {
    final result = <String, String>{};
    for (final entry in sectorIndices.entries) {
      try {
        final uri = Uri.https(_host, '/iss/statistics/engines/stock/markets/index/analytics/${entry.key}.json', {
          'iss.meta': 'off',
          'iss.only': 'analytics',
          'analytics.columns': 'ticker,secids,SECID',
          'limit': '100',
        });
        for (final row in _table(await _getJson(uri), 'analytics')) {
          final ticker = row['ticker'] ?? row['secids'] ?? row['SECID'];
          if (ticker is String && ticker.isNotEmpty) {
            result.putIfAbsent(ticker.toUpperCase(), () => entry.value);
          }
        }
      } catch (_) {
        // Один недоступный индекс не должен ломать остальные.
      }
    }
    return result;
  }

  /// Свечи — универсальный источник для всех графиков: и по бумагам, и по
  /// валютам, и по индексу. В отличие от истории торгов, тут можно взять
  /// внутридневные интервалы и не нужно знать режим торгов.
  ///
  /// [interval]: 1 — минута, 10 — десять минут, 60 — час, 24 — день,
  /// 7 — неделя, 31 — месяц.
  static Future<List<MapEntry<DateTime, double>>> fetchCandles({
    required String engine,
    required String market,
    required String secId,
    required DateTime from,
    required int interval,
    /// Правая граница окна — нужна для листания графика в прошлое.
    DateTime? till,
    int maxRows = 2000,
  }) async {
    final points = <MapEntry<DateTime, double>>[];
    for (int start = 0; start < maxRows; start += 500) {
      final uri = Uri.https(_host, '/iss/engines/$engine/markets/$market/securities/$secId/candles.json', {
        'iss.meta': 'off',
        'iss.only': 'candles',
        'candles.columns': 'begin,close',
        'from': _isoDate(from),
        if (till != null) 'till': _isoDate(till),
        'interval': '$interval',
        'start': '$start',
      });
      final rows = _table(await _getJson(uri), 'candles');
      if (rows.isEmpty) break;
      for (final r in rows) {
        final date = DateTime.tryParse('${r['begin']}');
        final close = _toDouble(r['close']);
        if (date != null && close != null && close > 0) points.add(MapEntry(date, close));
      }
      if (rows.length < 500) break;
    }
    points.sort((a, b) => a.key.compareTo(b.key));
    return points;
  }

  /// Свечи по бумаге: режим торгов не нужен, но рынок (акции или облигации)
  /// приходится подобрать — пробуем оба.
  static Future<List<MapEntry<DateTime, double>>> fetchSecurityCandles(
    String ticker, {
    required DateTime from,
    required int interval,
    DateTime? till,
    String? market,
    int maxRows = 2000,
  }) async {
    final markets = <String>[if (market != null) market, 'shares', 'bonds'];
    for (final m in markets.toSet()) {
      try {
        final points = await fetchCandles(
          engine: 'stock',
          market: m,
          secId: ticker.toUpperCase(),
          from: from,
          till: till,
          interval: interval,
          maxRows: maxRows,
        );
        if (points.isNotEmpty) return points;
      } catch (_) {
        // Пробуем следующий рынок.
      }
    }
    return const [];
  }

  static String _isoDate(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  /// История цен бумаги с биржи. Режим торгов берём из последнего снимка
  /// рынка, а если бумаги там нет — перебираем основные.
  static Future<List<MapEntry<DateTime, double>>> fetchSecurityHistory(
    String ticker, {
    required DateTime from,
    String? market,
    String? board,
  }) async {
    final variants = <({String market, String board})>[
      if (market != null && board != null) (market: market, board: board),
      ...boards.where((b) => b.market != market || b.board != board),
    ];

    for (final v in variants) {
      try {
        final points = await _fetchHistory(
          path: '/iss/history/engines/stock/markets/${v.market}/boards/${v.board}'
              '/securities/${ticker.toUpperCase()}.json',
          from: from,
        );
        if (points.isNotEmpty) return points;
      } catch (_) {
        // Пробуем следующий режим торгов.
      }
    }
    return const [];
  }

  /// История индекса МосБиржи (IMOEX).
  static Future<List<MapEntry<DateTime, double>>> fetchIndexHistory({required DateTime from}) =>
      _fetchHistory(
        path: '/iss/history/engines/stock/markets/index/boards/SNDX/securities/IMOEX.json',
        from: from,
      );

  /// История курса валюты.
  static Future<List<MapEntry<DateTime, double>>> fetchCurrencyHistory(
    String currency, {
    required DateTime from,
  }) async {
    // Идентификатор берём тот же, что дал текущий курс. Если его ещё нет —
    // сперва спрашиваем курсы, заодно определится и инструмент.
    if (!resolvedCurrencySecIds.containsKey(currency)) {
      try {
        await fetchCurrencyRates();
      } catch (_) {
        // Ниже вернём пустую историю — экран покажет это сам.
      }
    }
    final secId = resolvedCurrencySecIds[currency];
    if (secId == null) return const [];

    return _fetchHistory(
      path: '/iss/history/engines/currency/markets/selt/boards/CETS/securities/$secId.json',
      from: from,
    );
  }

  /// Строки режима торгов облигациями для подбора выплат: данные бумаги и
  /// рынка в одной записи. Один запрос на весь режим.
  static Future<List<Map<String, dynamic>>> bondBoardRows(String board) async {
    final uri = Uri.https(_host, '/iss/engines/stock/markets/bonds/boards/$board/securities.json', {
      'iss.meta': 'off',
      'iss.only': 'securities,marketdata',
      'securities.columns': 'SECID,SHORTNAME,COUPONVALUE,NEXTCOUPON,COUPONPERIOD,MATDATE,OFFERDATE,'
          'LISTLEVEL,FACEVALUE,FACEUNIT,PREVPRICE,ACCRUEDINT,COUPONPERCENT',
      'marketdata.columns': 'SECID,LAST,YIELD,VALTODAY',
    });
    final json = await _getJson(uri);
    final market = <String, Map<String, dynamic>>{
      for (final row in _table(json, 'marketdata'))
        if (row['SECID'] is String) row['SECID'] as String: row,
    };
    return [
      for (final row in _table(json, 'securities'))
        if (row['SECID'] is String) {...row, ...?market[row['SECID']], 'BOARD': board},
    ];
  }

  static Future<Map<String, dynamic>> _getJson(Uri uri) async {
    final http.Response response;
    try {
      response = await _issGet(uri);
    } catch (e) {
      throw MoexException('нет связи с биржей ($e)');
    }
    if (response.statusCode != 200) {
      throw MoexException('биржа ответила кодом ${response.statusCode}');
    }
    try {
      return jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
    } catch (_) {
      throw const MoexException('не удалось разобрать ответ биржи');
    }
  }

  /// Разбирает блок ISS вида {"columns": [...], "data": [[...], ...]} в список
  /// словарей. Колонки читаем по именам, а не по позициям: биржа может
  /// добавить поле, и жёсткие индексы тогда разъедутся.
  static List<Map<String, dynamic>> _table(Map<String, dynamic> json, String key) {
    final block = json[key];
    if (block is! Map) return const [];
    final columns = block['columns'];
    final data = block['data'];
    if (columns is! List || data is! List) return const [];

    final names = columns.map((c) => '$c').toList();
    final rows = <Map<String, dynamic>>[];
    for (final row in data) {
      if (row is! List) continue;
      final map = <String, dynamic>{};
      for (int i = 0; i < names.length && i < row.length; i++) {
        map[names[i]] = row[i];
      }
      rows.add(map);
    }
    return rows;
  }

  static double? _toDouble(dynamic v) {
    if (v is num) return v.toDouble();
    if (v is String) return double.tryParse(v.replaceAll(',', '.'));
    return null;
  }
}
