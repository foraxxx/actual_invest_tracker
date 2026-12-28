import 'dart:async';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:invest_tracker/models/purchase.dart';
import 'package:invest_tracker/services/currency_service.dart';
import 'package:invest_tracker/services/dividend_history_service.dart';
import 'package:invest_tracker/services/manual_price_service.dart';
import 'package:invest_tracker/services/moex_service.dart';
import 'package:invest_tracker/services/online_price_service.dart';
import 'package:invest_tracker/services/online_settings_service.dart';
import 'package:invest_tracker/services/payout_calendar_service.dart';
import 'package:invest_tracker/services/payout_forecast_service.dart';
import 'package:invest_tracker/services/portfolio_service.dart';
import 'package:invest_tracker/services/sector_service.dart';
import 'package:invest_tracker/services/storage_service.dart';

MoexPayout coupon(DateTime date,double amount,String currency) =>
    MoexPayout(date:date,amount:amount,currency:currency,kind:'Купон');

void main() {
  test('legacy future row cannot be treated as an announced dividend', () {
    final now=DateTime.now();
    final may=DateTime(now.year+1,5,4);
    final dec=DateTime(now.year+1,12,9);
    final raw=[dec.year*10000+1209,557,0,0];
    final old=DividendRecord.fromJson(raw)!;
    expect(old.forecast,isTrue);
    expect(old.isAnnounced,isFalse);
    final fresh=[
      DividendRecord(date:may,amount:550,forecast:true),
      DividendRecord(date:dec,amount:557,forecast:true),
    ];
    final h=DividendHistory(records:DividendHistoryService.merge([old],fresh,replaceForecasts:true));
    expect(h.nextAnnounced,isNull);
    expect(h.byYear()[dec.year]!.forecast,1107);
    expect(h.byYear()[dec.year]!.announced,0);
    final legacy=DividendRecord(date: dec, amount: 557);
    final merged=DividendHistoryService.merge([legacy],fresh,replaceForecasts:true);
    expect(merged.length,2);
    expect(merged.last.forecast,isTrue);
  });

  test('confirmed MOEX dividend survives forecast conflict and serialization', () {
    final date=DateTime.now().add(const Duration(days:45));
    final actual=DividendRecord(date:date,amount:535,confirmedByMoex:true);
    final merged=DividendHistoryService.merge([actual],
      [DividendRecord(date:date,amount:557,forecast:true)],replaceForecasts:true);
    expect(merged.single.amount,535);
    expect(merged.single.isAnnounced,isTrue);
    expect(DividendRecord.fromJson(actual.toJson())!.isAnnounced,isTrue);
  });

  test('Dohod future row without announcement is an estimate, even with no visible marker', () {
    const html = '<table><tr><th>Дата объявления дивиденда</th><th>Дата закрытия реестра</th>'
      '<th>Год для учета дивиденда</th><th>Дивиденд</th></tr>'
      '<tr><td>n/a</td><td>09.12.2099</td><td>n/a</td><td>557</td></tr>'
      '<tr><td>01.11.2026</td><td>09.12.2099</td><td>2099</td><td>535</td></tr></table>';
    final rows=DividendHistoryService.parseDohod(html);
    expect(rows.first.forecast,isTrue);
    expect(rows.last.isAnnounced,isTrue);
  });

  test('annual coupon sum uses each currency; no invented coupon beyond horizon', () {
    final date=DateTime(2026,12,28);
    final rows=[
      coupon(DateTime(2027,1,25),10,'USD'),
      coupon(DateTime(2027,4,25),20,'CNY'),
      coupon(DateTime(2027,6,25),100,'SUR'),
      coupon(DateTime(2027,10,25),0,'USD'),
      coupon(DateTime(2028,1,25),900,'USD'),
      MoexPayout(date:DateTime(2027,6,25),amount:1000,currency:'USD',kind:'Погашение номинала'),
    ];
    final r=PayoutForecastService.bondPerUnitRub(rows,from:date,
      convert:(a,c)=>a*({'USD':90.0,'CNY':12.5,'RUB':1.0}[c]!));
    expect(r.value,1250);
    expect(PayoutForecastService.bondPerUnitRub([rows[3],rows[4]],from:date,
      convert:(a,c)=>a*90).value,0);
  });

  group('shared bond calendar and portfolio forecast', () {
    late Directory temp;
    setUpAll(() async {
      temp=await Directory.systemTemp.createTemp('invest-tracker-payout-fix-');
      Hive.init(temp.path);
      StorageService.registerAdapters();
      await PortfolioService.init();
      await StorageService.init();
      await CurrencyService.init();
      await ManualPriceService.init();
      await OnlineSettingsService.init();
      await OnlinePriceService.init();
      await SectorService.init();
    });
    tearDownAll(() async {
      PayoutForecastService.clear();
      await Hive.close();
      await temp.delete(recursive:true);
    });
    test('card load fills the portfolio, updates memo, and survives an empty reply', () async {
      const ticker='RU000A105JT4';
      final now=DateTime.now();
      final first=DateTime(now.year,now.month+1,10);
      final second=DateTime(now.year,now.month+4,10);
      await CurrencyService.setRateAt('USD',now,90);
      await CurrencyService.setRateAt('CNY',now,12.5);
      await StorageService.addPurchase(Purchase(id:'gz',date:now.subtract(const Duration(days:2)),
        ticker:ticker,name:'GAZ',type:AssetType.bond,quantity:3,pricePerUnit:1000));
      PayoutForecastService.clear();
      expect(PayoutForecastService.portfolioForecast().total,0);
      final wait=Completer<List<MoexPayout>>();
      var requests=0;
      final a=PayoutForecastService.bondSchedule(' ru000a105jt4 ',force:true,fetch:(id){
        expect(id,ticker);
        requests++;
        return wait.future;
      });
      final b=PayoutForecastService.bondSchedule(ticker,force:true,fetch:(id) async {
        requests++;
        return [];
      });
      wait.complete([coupon(first,10,'USD'),coupon(second,20,'CNY')]);
      expect((await a).length,2);
      expect((await b).length,2);
      expect(requests,1);
      expect(PayoutForecastService.payoutsFor(ticker.toLowerCase()),hasLength(2));
      expect(PayoutForecastService.portfolioForecast().total,3450);
      final months=PayoutCalendarService.next12(now:now);
      expect(months.fold(0.0,(s,m)=>s+m.expected),closeTo(3450,0.001));
      expect(months[0].expected,closeTo(2700,0.001));
      expect(months[3].expected,closeTo(750,0.001));

      final kept=await PayoutForecastService.bondSchedule(ticker,force:true,fetch:(_) async => []);
      expect(kept,hasLength(2));
      final next=DateTime(now.year,now.month+2,10);
      await PayoutForecastService.bondSchedule(ticker,force:true,fetch:(_) async => [coupon(next,12,'USD')]);
      expect(PayoutForecastService.payoutsFor(ticker),hasLength(1));
      expect(PayoutForecastService.portfolioForecast().total,3240);
    });
  });
}

