import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:invest_tracker/models/plan.dart';
import 'package:invest_tracker/models/purchase.dart';
import 'package:invest_tracker/services/asset_type_resolver.dart';
import 'package:invest_tracker/services/moex_service.dart';
import 'package:invest_tracker/services/portfolio_service.dart';
import 'package:invest_tracker/services/storage_service.dart';

MoexQuote quote(String id, String market, String board, String faceUnit) =>
    MoexQuote(ticker: id, shortName: id, price: 99, sourceField: 'LAST',
      board: board, market: market, faceUnit: faceUnit, fetchedAt: DateTime.utc(2026, 12, 28));

Purchase trade(String id, String ticker, {AssetType type = AssetType.stock,
    String currency = 'RUB', bool sell = false}) => Purchase(
    id: id, ticker: ticker, name: 'Manual name', type: type, date: DateTime.utc(2026, 11, 1),
    quantity: 3, pricePerUnit: 57.125, fee: 0.19, currency: currency,
    isSell: sell, note: 'keep', sector: 'Корпоративные облигации', planId: 'p', planQuantity: 2);

List<Object?> tradeFields(Purchase p) => [p.id, p.ticker, p.name, p.date.millisecondsSinceEpoch,
  p.quantity, p.pricePerUnit, p.fee, p.currency, p.sector, p.note, p.isSell, p.planId, p.planQuantity];

List<Object?> planFields(Plan p) => [p.id,p.ticker,p.name,p.targetQuantity,p.targetPrice,
  p.targetDate?.millisecondsSinceEpoch,p.status,p.note,p.createdAt.millisecondsSinceEpoch,
  p.purchasedQuantity,p.purchasedAvgPrice,p.wholeMonth];

void main() {
  test('first and repeat quick trade: confirmed type wins over legacy stock', () {
    for (final id in [' ru000a105jt4 ', 'RU000A10FC62', 'SU26238RMFS4']) {
      expect(AssetTypeResolver.resolve(id), AssetType.bond);
      expect(AssetTypeResolver.resolve(id, previous: AssetType.stock), AssetType.bond);
    }
    expect(AssetTypeResolver.resolve('SBER'), AssetType.stock);
    expect(AssetTypeResolver.resolve('SBMX'), AssetType.etf);
    expect(AssetTypeResolver.resolve('USDRUB'), AssetType.currency);
    expect(AssetTypeResolver.resolve('RU000-NO-EVIDENCE'), isNull);
    expect(AssetTypeResolver.resolve('manual', previous: AssetType.other), AssetType.other);
  });

  test('exchange market determines type, not denomination, ISIN prefix or sector', () {
    for (final pair in [('TQOD','USD'), ('TQOY','CNY'), ('TQCB','RUB')]) {
      final q = quote('ISSUE-ONLY', 'bonds', pair.$1, pair.$2);
      expect(AssetTypeResolver.resolve('ISSUE-ONLY', quote:q, previous:AssetType.stock), AssetType.bond);
      expect(AssetTypeResolver.resolve('DIFFERENT-ID', quote:q), isNull);
    }
    final cached = quote('CACHED-ID','','TQOY','SUR');
    expect(cached.isBond,isTrue);
    expect(cached.kindLabel,'Облигация');
    expect(AssetTypeResolver.resolve(cached.ticker, quote:cached),AssetType.bond);
    expect(AssetTypeResolver.resolve('SH', quote:quote('SH','shares','TQBR','USD')), AssetType.stock);
    expect(AssetTypeResolver.resolve('FU', quote:quote('FU','shares','TQTF','CNY')), AssetType.etf);
  });

  group('local Hive migration', () {
    late Directory temp;
    setUpAll(() async {
      temp = await Directory.systemTemp.createTemp('invest-tracker-type-test-');
      Hive.init(temp.path);
      StorageService.registerAdapters();
      await PortfolioService.init();
      await PortfolioService.create('Test');
      await StorageService.init();
    });
    setUp(() async {
      await StorageService.purchasesBox.clear();
      await StorageService.plansBox.clear();
    });
    tearDownAll(() async {
      await Hive.close();
      await temp.delete(recursive:true);
    });
    test('repairs confirmed buys, sells and plans; keys and financial fields survive reopen', () async {
      final buy = trade('b', 'RU000A105JT4', currency:'USD');
      final sell = trade('s', 'RU000A10FC62', currency:'CNY', sell:true);
      final equity = trade('e','SBER');
      final unknown = trade('u','RU000-NO-EVIDENCE', currency:'USD');
      final other = trade('o','RU000A105JT4', type:AssetType.other);
      final plan = Plan(id:'p',ticker:buy.ticker,name:'Goal',type:AssetType.stock,
        targetQuantity:8,targetPrice:57.125,targetDate:DateTime.utc(2027,1),
        createdAt:DateTime.utc(2026,11),note:'keep',purchasedQuantity:3,
        purchasedAvgPrice:51.1,wholeMonth:true);
      final rows = {'key-buy':buy,'key-sell':sell,'e':equity,'u':unknown,'o':other};
      final before = {for (final e in rows.entries) e.key:tradeFields(e.value)};
      final beforePlan = planFields(plan);
      await StorageService.purchasesBox.putAll(rows);
      await StorageService.plansBox.put('key-plan',plan);
      for (var pass=0; pass<2; pass++) {
        await StorageService.reopenBoxesFor(PortfolioService.activeId);
        expect(StorageService.purchasesBox.keys.toSet(), rows.keys.toSet());
        for (final key in rows.keys) {
          expect(tradeFields(StorageService.purchasesBox.get(key)!),before[key]);
        }
        expect(StorageService.purchasesBox.get('key-buy')!.type,AssetType.bond);
        expect(StorageService.purchasesBox.get('key-sell')!.type,AssetType.bond);
        expect(StorageService.purchasesBox.get('e')!.type,AssetType.stock);
        expect(StorageService.purchasesBox.get('u')!.type,AssetType.stock);
        expect(StorageService.purchasesBox.get('o')!.type,AssetType.other);
        expect(StorageService.plansBox.keys.toSet(),{'key-plan'});
        expect(StorageService.plansBox.get('key-plan')!.type,AssetType.bond);
        expect(planFields(StorageService.plansBox.get('key-plan')!),beforePlan);
      }
    });
    test('offline restart: cached exact MOEX bond board repairs an unlisted issue', () async {
      const id = 'CACHED-USD-ISSUE';
      await StorageService.addPurchase(trade('cached',id,currency:'USD'));
      AssetTypeResolver.observeCachedBondBoards(const [MapEntry(id,'TQOD'),MapEntry('RU000-NO-EVIDENCE','')]);
      await StorageService.repairAfterQuotes();
      expect(StorageService.purchasesBox.get('cached')!.type,AssetType.bond);
      expect(AssetTypeResolver.resolve('RU000-NO-EVIDENCE'),isNull);
    });
    test('new issue outside catalogue: online proof repairs once, future trades stored correctly', () async {
      const id = 'NEW-CNY-ISSUE';
      await StorageService.addPurchase(trade('before',id,currency:'CNY'));
      expect(StorageService.purchasesBox.get('before')!.type,AssetType.stock);
      final q = quote(id,'bonds','TQOY','CNY');
      AssetTypeResolver.observe([q]);
      await StorageService.repairAfterQuotes();
      expect(StorageService.purchasesBox.get('before')!.type,AssetType.bond);
      final version = StorageService.dataVersion.value;
      AssetTypeResolver.observe([q]);
      await StorageService.repairAfterQuotes();
      expect(StorageService.dataVersion.value,version);
      await StorageService.addPurchase(trade('after',id,currency:'CNY'));
      expect(StorageService.purchasesBox.get('after')!.type,AssetType.bond);
      expect(StorageService.assetTypeFor(id),AssetType.bond);
    });
  });
}
