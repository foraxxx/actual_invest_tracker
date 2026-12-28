import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:invest_tracker/services/cbr_fx_service.dart';
import 'package:invest_tracker/services/currency_service.dart';
import 'package:invest_tracker/services/moex_service.dart';

String daily(String date, {String usd = '81,9040', String eur = '87,5963',
    String cny = '122,3640', String nominal = '10'}) =>
    '<ValCurs Date="$date">'
    '<Valute><CharCode>USD</CharCode><Nominal>1</Nominal><Value>$usd</Value></Valute>'
    '<Valute><CharCode>EUR</CharCode><Nominal>1</Nominal><Value>$eur</Value></Valute>'
    '<Valute><CharCode>CNY</CharCode><Nominal>$nominal</Nominal><Value>$cny</Value></Valute>'
    '</ValCurs>';

String dynamicUsd(Uri uri) {
  final from = uri.queryParameters['date_req1']!.replaceAll('/', '.');
  final through = uri.queryParameters['date_req2']!.replaceAll('/', '.');
  return '<ValCurs ID="R01235" DateRange1="$from" DateRange2="$through">'
      '<Record Date="22.12.2026" Id="R01235"><Nominal>1</Nominal><Value>83,2114</Value></Record>'
      '<Record Date="23.12.2026" Id="R01235"><Nominal>1</Nominal><Value>82,7624</Value></Record>'
      '<Record Date="24.12.2026" Id="R01235"><Nominal>1</Nominal><Value>82,3316</Value></Record>'
      '<Record Date="25.12.2026" Id="R01235"><Nominal>1</Nominal><Value>82,0458</Value></Record>'
      '<Record Date="26.12.2026" Id="R01235"><Nominal>1</Nominal><Value>81,9040</Value></Record>'
      '</ValCurs>';
}

void main() {
  final late28 = DateTime.utc(2026, 12, 28, 20);
  final midnight = DateTime.utc(2026, 12, 28, 21, 0, 5);
  final day28 = DateTime.utc(2026, 12, 28);
  final day26 = DateTime.utc(2026, 12, 26);
  final day29 = DateTime.utc(2026, 12, 29);
  late Directory temp;
  setUp(() async {
    temp = await Directory.systemTemp.createTemp('invest_cbr_fx');
    Hive.init(temp.path);
    await CurrencyService.init();
  });
  tearDown(() async {
    await Hive.close();
    await temp.delete(recursive: true);
  });

  test('ЦБ 28 декабря: действующий курс с 26-го, номинал делится', () async {
    var requests = 0;
    final client = MockClient((req) async {
      requests++;
      expect(req.url.host, 'www.cbr.ru');
      expect(req.url.path, '/scripts/XML_daily.asp');
      expect(req.url.queryParameters['date_req'], '28/12/2026');
      return http.Response(daily('26.12.2026'), 200);
    });
    expect(await CurrencyService.refreshOfficialRates(now: late28, client: client), true);
    expect(await CurrencyService.refreshOfficialRates(now: late28, client: client), true);
    expect(requests, 1);
    final usd = CbrFxService.current('USD', now: late28)!;
    expect(usd.rate, 81.904);
    expect(usd.effectiveDate, day26);
    expect(usd.verifiedFor, day28);
    expect(usd.isCurrent(day28), true);
    expect(CbrFxService.current('EUR', now: late28)!.rate, 87.5963);
    expect(CbrFxService.current('CNY', now: late28)!.rate, closeTo(12.2364, 1e-8));
    expect(CbrFxService.nextRefreshDelay(late28), const Duration(hours: 1, seconds: 5));
    expect(CbrFxService.rateAt('USD', day29), isNull);
    await Hive.close();
    Hive.init(temp.path);
    await CurrencyService.init();
    expect(CbrFxService.current('USD', now: late28)!.rate, 81.904);
    expect(CbrFxService.current('USD', now: midnight)!.isCurrent(day29), false);
  });

  test('завтрашний курс отклоняется; полночь МСК, сетевой отказ и backoff', () async {
    final old = MockClient((_) async => http.Response(daily('26.12.2026'), 200));
    expect(await CurrencyService.refreshOfficialRates(now: late28, client: old), true);
    final future = MockClient((_) async => http.Response(daily('29.12.2026', usd: '81,9726'), 200));
    expect(await CurrencyService.refreshOfficialRates(now: late28, force: true, client: future), false);
    expect(CbrFxService.current('USD', now: late28)!.rate, 81.904);
    var requests = 0;
    final fail = MockClient((req) async {
      requests++;
      expect(req.url.queryParameters['date_req'], '29/12/2026');
      return http.Response('unavailable', 503);
    });
    expect(await CurrencyService.refreshOfficialRates(now: midnight, client: fail), false);
    expect(CbrFxService.current('USD', now: midnight)!.rate, 81.904);
    expect(CbrFxService.current('USD', now: midnight)!.isCurrent(day29), false);
    expect(await CurrencyService.refreshOfficialRates(
        now: midnight.add(const Duration(seconds: 10)), client: fail), false);
    expect(requests, 1);
    expect(CbrFxService.nextRefreshDelay(midnight), const Duration(minutes: 5));
    final next = MockClient((req) async {
      expect(req.url.queryParameters['date_req'], '29/12/2026');
      return http.Response(daily('29.12.2026', usd: '81,9726',
          eur: '87,6697', cny: '122,6400'), 200);
    });
    expect(await CurrencyService.refreshOfficialRates(
        now: midnight.add(const Duration(minutes: 5)), client: next), true);
    expect(CbrFxService.current('USD', now: midnight)!.rate, 81.9726);
    expect(CbrFxService.current('USD', now: midnight)!.effectiveDate, day29);
  });

  test('повреждённый или неполный XML не попадает в кэш', () {
    for (final xml in [
      daily('29.12.2026'),
      daily('31.11.2026'),
      daily('26.12.2026', usd: 'NaN'),
      daily('26.12.2026', nominal: '0'),
      daily('26.12.2026', eur: 'Infinity'),
      daily('26.12.2026', usd: '0,08'),
      '<ValCurs Date="26.12.2026"><Valute><CharCode>USD</CharCode>'
          '<Nominal>1</Nominal><Value>81,9040</Value></Valute></ValCurs>',
      daily('26.12.2026').replaceAll('</ValCurs>',
          '<Valute><CharCode>USD</CharCode><Nominal>1</Nominal><Value>89</Value></Valute></ValCurs>'),
    ]) {
      expect(() => CbrFxService.parseDaily(xml, requestedDate: day28,
          fetchedAt: late28), throwsFormatException);
    }
  });

  test('история ЦБ на выходных, неизвестные даты, отдельный ручной курс', () async {
    final old = MockClient((_) async => http.Response(daily('26.12.2026'), 200));
    await CurrencyService.setRateAt('USD', DateTime(2026, 12, 23), 99);
    await CurrencyService.setRateAt('USD', DateTime(2026, 12, 24), 88, source: null);
    final manualBefore = CurrencyService.historyFor('USD').map((p) => p.toJson()).toList();
    expect(await CurrencyService.refreshOfficialRates(now: late28, client: old), true);
    var requests = 0;
    final client = MockClient((req) async {
      requests++;
      expect(req.url.path, '/scripts/XML_dynamic.asp');
      expect(req.url.queryParameters['VAL_NM_RQ'], 'R01235');
      expect(req.url.queryParameters['date_req2'], '28/12/2026');
      return http.Response(dynamicUsd(req.url), 200);
    });
    final history = await CurrencyService.officialHistory('USD',
        from: DateTime(2026, 12, 22), now: late28, client: client);
    expect(history.length, 5);
    expect(CbrFxService.rateAt('USD', DateTime(2026, 12, 25))!.rate, 82.0458);
    expect(CbrFxService.rateAt('USD', DateTime(2026, 12, 27))!.rate, 81.904);
    expect(CbrFxService.rateAt('USD', DateTime(2026, 12, 21)), isNull);
    expect(CurrencyService.rateFor('USD', date: DateTime(2026, 12, 23)), 99);
    expect(CurrencyService.rateFor('USD', date: DateTime(2026, 12, 24)), 88);
    expect(CurrencyService.marketRateFor('USD', date: DateTime(2026, 12, 23)), 82.7624);
    CurrencyService.setMarketHistory('USD', [MapEntry(DateTime(2026, 12, 25), 90)]);
    expect(CurrencyService.marketRateFor('USD', date: DateTime(2026, 12, 25)), 82.0458);
    expect(CurrencyService.historyFor('USD').map((p) => p.toJson()).toList(), manualBefore);
    await CurrencyService.officialHistory('USD',
        from: DateTime(2026, 12, 22), now: late28, client: client);
    expect(requests, 1);
    final fail = MockClient((_) async => http.Response('error', 503));
    await CurrencyService.officialHistory('USD', from: DateTime(2026, 12, 22),
        now: midnight, client: fail);
    expect(CbrFxService.rateAt('USD', day29), isNull);
    await Hive.close();
    Hive.init(temp.path);
    await CurrencyService.init();
    expect(CurrencyService.marketRateFor('USD', date: DateTime(2026, 12, 23)), 82.7624);
    expect(CurrencyService.rateFor('USD', date: DateTime(2026, 12, 23)), 99);
  });

  test('валютная облигация в RUB: расчёт от ЦБ, рублёвый НКД один раз', () async {
    final client = MockClient((_) async => http.Response(daily('26.12.2026'), 200));
    await CurrencyService.setRateAt('USD', DateTime(2026, 12, 28), 82.7624, source: null);
    expect(await CurrencyService.refreshOfficialRates(now: late28, client: client), true);
    final gas = MoexService.priceBond({
      'FACEVALUE': 1000, 'FACEUNIT': 'USD', 'CURRENCYID': 'SUR', 'ACCRUEDINT': 1314,
    }, 76.3, now: late28)!;
    expect(gas.cleanRub, closeTo(0.763 * 1000 * 81.904, .001));
    expect(gas.totalRub, closeTo(0.763 * 1000 * 81.904 + 1314, .001));
    final cny = MoexService.priceBond({
      'FACEVALUE': 1000, 'FACEUNIT': 'CNY', 'CURRENCYID': 'CNY', 'ACCRUEDINT': 3,
    }, 97, now: late28)!;
    expect(cny.totalRub, closeTo((970 + 3) * 12.2364, .001));
    final rub = MoexService.priceBond({
      'FACEVALUE': 1000, 'FACEUNIT': 'SUR', 'CURRENCYID': 'SUR', 'ACCRUEDINT': 42,
    }, 97, now: late28)!;
    expect(rub.totalRub, 1012);
  });

  test('ISS отдельно: точные пары, свопы и кроссы исключены, дата закрытия сохранена', () async {
    final quotes = MoexService.parseCurrencyMarketQuotes({
      'securities': {
        'columns': ['SECID','FACEUNIT','CURRENCYID','PREVPRICE','PREVDATE'],
        'data': [
          ['USDRUB_TODTOM','USD','RUB',0.08,'2026-12-28'],
          ['USDKZT_TOM','USD','KZT',500,'2026-12-28'],
          ['USD000UTSTOM','USD','RUB',82.7624,'2026-12-23'],
          ['CNYRUB_TOM','CNY','RUB',12.23,'2026-12-25'],
        ],
      },
      'marketdata': {
        'columns': ['SECID','LAST','MARKETPRICE','NUMTRADES','TRADEDATE'],
        'data': [
          ['USDRUB_TODTOM',0.08,0.08,10,'2026-12-28'],
          ['USDKZT_TOM',500,500,10,'2026-12-28'],
          ['USD000UTSTOM',82.76,82.76,0,'2026-12-28'],
          ['CNYRUB_TOM',0,12.24,100,'2026-12-28'],
        ],
      },
    });
    expect(quotes.keys, unorderedEquals(['USD','CNY']));
    expect(quotes['USD']!.rate, 82.7624);
    expect(quotes['USD']!.sourceField, 'PREVPRICE');
    expect(quotes['USD']!.observedAt, DateTime(2026, 12, 23));
    expect(quotes['CNY']!.rate, 12.24);
    expect(quotes['CNY']!.observedAt, DateTime(2026, 12, 28));
    final client = MockClient((_) async => http.Response(daily('26.12.2026'), 200));
    expect(await CurrencyService.refreshOfficialRates(now: late28, client: client), true);
    expect(CurrencyService.currentRate('USD'), 81.904);
    expect(CurrencyService.currentRate('USD'), isNot(quotes['USD']!.rate));
  });
}
