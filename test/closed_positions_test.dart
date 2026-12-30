import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:invest_tracker/design/app_theme.dart';
import 'package:invest_tracker/models/income.dart';
import 'package:invest_tracker/models/purchase.dart';
import 'package:invest_tracker/screens/closed_positions_screen.dart';
import 'package:invest_tracker/screens/purchases_screen.dart';
import 'package:invest_tracker/services/appearance_service.dart';
import 'package:invest_tracker/services/closed_positions_service.dart';
import 'package:invest_tracker/services/currency_service.dart';
import 'package:invest_tracker/services/logo_service.dart';
import 'package:invest_tracker/services/portfolio_service.dart';
import 'package:invest_tracker/services/sector_service.dart';
import 'package:invest_tracker/services/storage_service.dart';
import 'package:invest_tracker/services/tax_service.dart';
import 'package:invest_tracker/services/theme_service.dart';
import 'package:invest_tracker/services/tour_service.dart';

final d1 = DateTime(2025, 1, 1);
final d2 = DateTime(2025, 2, 1);
final d3 = DateTime(2025, 3, 1);
final d4 = DateTime(2025, 4, 1);
final d5 = DateTime(2025, 5, 1);
final d6 = DateTime(2025, 6, 1);

Purchase trade(String id, DateTime date, double qty, double price,
        {bool sell = false,
        double fee = 0,
        String ticker = 'DEMO-S',
        AssetType type = AssetType.stock,
        String currency = 'RUB',
        double? nkd,
        bool? inPrice,
        String? note,
        String? name}) =>
    Purchase(
        id: id,
        date: date,
        ticker: ticker,
        name: name ?? ticker,
        type: type,
        quantity: qty,
        pricePerUnit: price,
        fee: fee,
        isSell: sell,
        currency: currency,
        accruedInterest: nkd,
        accruedInPrice: inPrice,
        note: note);
Income payout(String id, DateTime date, double gross,
        {String ticker = 'DEMO-S',
        double tax = 0,
        String currency = 'RUB',
        IncomeType type = IncomeType.dividend}) =>
    Income(
        id: id,
        date: date,
        ticker: ticker,
        name: ticker,
        type: type,
        amountGross: gross,
        taxPaid: tax,
        currency: currency);

ClosedPositionsArchive archive(List<Purchase> trades,
        [List<Income> payouts = const []]) =>
    ClosedPositionsService.build(purchases: trades, incomes: payouts);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  setUpAll(() async {
    dir = await Directory.systemTemp.createTemp('invest_closed_archive');
    Hive.init(dir.path);
    StorageService.registerAdapters();
    await PortfolioService.init();
    await PortfolioService.create('Основной портфель');
    await StorageService.init();
    await SectorService.init();
    await CurrencyService.init();
    await TaxService.init();
    await LogoService.init();
    await ThemeService.init();
    await AppearanceService.init();
    await TourService.init();
    await TourService.markDone('purchases');
  });
  setUp(() async {
    await PortfolioService.switchTo(PortfolioService.defaultId);
    await StorageService.replaceFinancialData(
        purchases: const [],
        deposits: const [],
        incomes: const [],
        plans: const []);
  });
  tearDownAll(() async {
    await Hive.close();
    await dir.delete(recursive: true);
  });

  test('partial sales do not close a cycle until quantity is zero', () {
    final buy = trade('b', d1, 10, 100, fee: 10);
    final sell1 = trade('s1', d2, 4, 130, sell: true, fee: 5);
    final sell2 = trade('s2', d3, 6, 140, sell: true, fee: 7);
    expect(archive([buy, sell1]).positions, isEmpty);
    final p = archive([sell2, buy, sell1], [payout('i', d2, 100, tax: 13)])
        .positions
        .single;
    expect(p.quantity, 10);
    expect(p.trades.map((e) => e.id), ['b', 's1', 's2']);
    expect(p.openedAt, d1);
    expect(p.closedAt, d3);
    expect(p.holdingDays, 59);
    expect(p.cleanResultRub, 360);
    expect(p.commissionsRub, 22);
    expect(p.payoutNetRub, 87);
    expect(p.resultRub, 425);
    expect(p.breakdownComplete, true);
  });

  test('reopening same ticker does not overwrite prior fully closed cycles',
      () {
    final trades = [
      trade('b1', d1, 2, 100),
      trade('s1', d2, 2, 125, sell: true),
      trade('b2', d3, 3, 30),
      trade('s2', d4, 3, 35, sell: true),
      trade('b3', d5, 4, 50)
    ];
    final a = archive(trades,
        [payout('i1', d1, 4), payout('i2', d3, 6), payout('i3', d6, 9)]);
    expect(a.positions.map((p) => p.id), ['b2', 'b1']);
    expect(a.positions.map((p) => p.payoutNetRub), [6, 4]);
    expect(a.positions.map((p) => p.resultRub), [21, 54]);
    expect(a.unassignedPayouts, isEmpty);
  });

  test(
      'same timestamp uses buy before sell and same-day competing cycles leave payout unassigned',
      () {
    final same = DateTime(2025, 1, 1, 10);
    final a = archive([
      trade('a_sell', same, 2, 120, sell: true),
      trade('z_buy', same, 2, 100)
    ]);
    expect(a.positions.single.holdingDays, 0);
    expect(a.positions.single.resultRub, 40);
    final b = archive([
      trade('b1', d1, 2, 100),
      trade('s1', DateTime(2025, 2, 1, 9), 2, 120, sell: true),
      trade('b2', DateTime(2025, 2, 1, 12), 1, 100),
      trade('s2', d3, 1, 130, sell: true)
    ], [
      payout('ambiguous', d2, 11),
      payout('after', d4, 14)
    ]);
    expect(b.positions.length, 2);
    expect(b.positions.map((p) => p.payoutNetRub), everyElement(0));
    expect(
        b.unassignedPayouts.map((p) => p.id).toSet(), {'ambiguous', 'after'});
    expect(b.unassignedPayoutRub, 25);
  });

  test(
      'confirmed clean / dirty bond semantics reconcile and use each operation date FX',
      () async {
    await CurrencyService.setRateAt('USD', d1, 80);
    await CurrencyService.setRateAt('USD', d2, 85);
    await CurrencyService.setRateAt('USD', d3, 90);
    final buy = trade('b', d1, 2, 100,
        ticker: 'DEMO-BOND',
        type: AssetType.bond,
        currency: 'USD',
        nkd: 4,
        inPrice: false,
        fee: 5); // clean 200 + NKD 4 + fee 1
    final sell = trade('s', d3, 2, 110,
        ticker: 'DEMO-BOND',
        type: AssetType.bond,
        currency: 'USD',
        nkd: 6,
        inPrice: true,
        sell: true,
        fee: 2); // dirty 220, clean 214
    final p = archive([
      buy,
      sell
    ], [
      payout('i', d2, 10,
          tax: 1, ticker: 'DEMO-BOND', currency: 'USD', type: IncomeType.coupon)
    ]).positions.single;
    expect(p.cleanBoughtRub, 16000);
    expect(p.cleanSoldRub, 19260);
    expect(p.cleanResultRub, 3260);
    expect(p.accruedPaidRub, 320);
    expect(p.accruedReceivedRub, 540);
    expect(p.accruedBalanceRub, 220);
    expect(p.commissionsRub, 260);
    expect(p.payoutTaxRub, 85);
    expect(p.payoutNetRub, 765);
    expect(p.resultRub, 3985);
    expect(p.unseparatedTradeRub, closeTo(0, .0001));
    expect(
        p.resultRub,
        p.cleanResultRub! +
            p.accruedBalanceRub! -
            p.commissionsRub! +
            p.payoutNetRub);
  });

  test(
      'legacy unknown NKD and mixed fee preserved in unseparated flow, never invented as zero',
      () {
    final buy = trade('b', d1, 2, 100,
        ticker: 'DEMO-BOND',
        type: AssetType.bond,
        fee: 5,
        note: 'Импорт из отчёта брокера');
    final sell = trade('s', d3, 2, 110,
        ticker: 'DEMO-BOND',
        type: AssetType.bond,
        sell: true,
        fee: -2,
        inPrice: false);
    final p = archive([buy, sell]).positions.single;
    expect(p.cleanResultRub, 20);
    expect(p.accruedBalanceRub, isNull);
    expect(p.commissionsRub, isNull);
    expect(p.tradeResultRub, 17);
    expect(p.unseparatedTradeRub, -3);
    expect(p.resultRub, 17);
    expect(p.breakdownComplete, false);
    final manual = archive([
      trade('manual', d1, 2, 100,
          ticker: 'DEMO-BOND', type: AssetType.bond, fee: 5),
      sell
    ]).positions.single;
    expect(manual.cleanResultRub, isNull);
    expect(manual.unseparatedTradeRub, 17);
  });

  test('orphan sale and oversell are not fabricated as closed holdings', () {
    final a = archive([
      trade('s0', d1, 4, 100, sell: true),
      trade('b', d2, 2, 100),
      trade('s', d3, 3, 150, sell: true)
    ]);
    expect(a.positions, isEmpty);
    expect(a.excludedTradeCount, 3);
  });

  test(
      'sale tax estimate is explicitly separate from actual logged cash result',
      () {
    final trades = [trade('b', d1, 1, 100), trade('s', d2, 1, 200, sell: true)];
    final taxes = TaxService.saleTaxBreakdown(purchases: trades);
    final p = ClosedPositionsService.build(
            purchases: trades, incomes: [], saleTaxByTrade: taxes)
        .positions
        .single;
    expect(p.resultRub, 100);
    expect(p.estimatedSaleTaxRub, 13);
    expect(p.resultAfterEstimatedTaxRub, 87);
  });

  test('portfolio isolation: switching resets archive to active storage',
      () async {
    await StorageService.addPurchase(trade('b', d1, 2, 100));
    await StorageService.addPurchase(trade('s', d2, 2, 125, sell: true));
    final other = await PortfolioService.create('Другой портфель');
    expect(ClosedPositionsService.current().positions.single.resultRub, 50);
    await PortfolioService.switchTo(other.id);
    expect(ClosedPositionsService.current().positions, isEmpty);
    await StorageService.addPurchase(trade('b', d1, 2, 100));
    await StorageService.addPurchase(trade('s', d2, 2, 75, sell: true));
    expect(ClosedPositionsService.current().positions.single.resultRub, -50);
    await PortfolioService.switchTo(PortfolioService.defaultId);
    expect(ClosedPositionsService.current().positions.single.resultRub, 50);
  });

  testWidgets(
      'actual Deals entry: archive, search, details and operation receipt on narrow screens',
      (t) async {
    await t.runAsync(() async {
      await StorageService.addPurchase(
          trade('b', d1, 10, 100, name: 'Север Энерго'));
      await StorageService.addPurchase(
          trade('s', d2, 10, 200, sell: true, name: 'Север Энерго'));
      await StorageService.addIncome(payout('i', d1, 100, tax: 13));
    });
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    for (final (width, scale) in [
      (320.0, 1.0),
      (360.0, 1.0),
      (390.0, 1.0),
      (320.0, 1.5),
      (390.0, 2.0),
      (320.0, 2.0)
    ]) {
      t.view.physicalSize = Size(width, 800);
      await t.pumpWidget(MaterialApp(
          theme: AppTheme.build(Colors.blue, Brightness.dark),
          builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(scale)),
              child: child!),
          home: const PurchasesScreen()));
      await t.pump();
      await t.pump(const Duration(milliseconds: 600));
      await t.pump();
      expect(t.takeException(), isNull);
      await t.tap(find.byType(ClosedPositionsEntry));
      await t.pump();
      await t.pump(const Duration(milliseconds: 600));
      await t.pump();
      expect(find.text('Закрытые позиции'), findsOneWidget);
      expect(t.takeException(), isNull);
      if (width == 360.0 && scale == 1.0) {
        final field = find.descendant(
            of: find.byType(ClosedPositionsScreen),
            matching: find.byType(TextField));
        await t.enterText(field, 'несуществующая');
        await t.pump();
        expect(find.text('Север Энерго'), findsNothing);
        await t.enterText(field, 'Север');
        await t.pump();
        t.testTextInput.hide();
        await t.pump();
        // Clear search, then verify the type filter excludes the stock.
        await t.enterText(field, '');
        await t.pump();
        t.testTextInput.hide();
        await t.pump();
        await t.ensureVisible(find.text('Облигации'));
        await t.tap(find.text('Облигации'));
        await t.pump();
        expect(find.text('Север Энерго'), findsNothing);
        await t.tap(find.text('Все'));
        await t.pump();
      }
      final list = find
          .descendant(
              of: find.byType(ClosedPositionsScreen),
              matching: find.byWidgetPredicate((w) =>
                  w is Scrollable && w.axisDirection == AxisDirection.down))
          .first;
      await t.scrollUntilVisible(find.text('Север Энерго').hitTestable(), 150,
          scrollable: list);
      await t.tap(find.text('Север Энерго'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 600));
      await t.pump();
      expect(find.text('Закрытая позиция'), findsOneWidget);
      expect(t.takeException(), isNull);
      final detailList = find
          .descendant(
              of: find.byType(ClosedPositionDetailScreen),
              matching: find.byWidgetPredicate((w) =>
                  w is Scrollable && w.axisDirection == AxisDirection.down))
          .first;
      await t.scrollUntilVisible(
          find.text('Из чего сложился итог').hitTestable(), 150,
          scrollable: detailList);
      expect(t.takeException(), isNull);
      await t.scrollUntilVisible(
          find.text('Сделки и выплаты').hitTestable(), 150,
          scrollable: detailList);
      await t.tap(find.text('Сделки и выплаты'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 600));
      await t.pump();
      expect(find.text('Продажа · DEMO-S'), findsOneWidget);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox.shrink());
      await t.pump();
      await t.pump(const Duration(milliseconds: 600));
      await t.pump();
    }
  });
}
