import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:invest_tracker/design/app_theme.dart';
import 'package:invest_tracker/screens/bond_comparison_screen.dart';
import 'package:invest_tracker/screens/market_screen.dart';
import 'package:invest_tracker/services/appearance_service.dart';
import 'package:invest_tracker/services/bond_price.dart';
import 'package:invest_tracker/services/currency_service.dart';
import 'package:invest_tracker/services/favorites_service.dart';
import 'package:invest_tracker/services/logo_service.dart';
import 'package:invest_tracker/services/market_filter_service.dart';
import 'package:invest_tracker/services/moex_service.dart';
import 'package:invest_tracker/services/moex_sync_service.dart';
import 'package:invest_tracker/services/online_price_service.dart';
import 'package:invest_tracker/services/online_settings_service.dart';
import 'package:invest_tracker/services/portfolio_service.dart';
import 'package:invest_tracker/services/storage_service.dart';
import 'package:invest_tracker/services/tour_service.dart';

final now = DateTime.utc(2026, 12, 30, 8);
const a = 'DEMO-BOND-01',
    b = 'DEMO-BOND-02',
    c = 'DEMO-BOND-03',
    d = 'DEMO-BOND-04',
    stock = 'DEMO-STOCK';

MoexQuote quote(String id, String name, double clean, double nkd, String face,
        DateTime maturity, double ytm, double rate, int period,
        {bool estimated = false}) =>
    MoexQuote(
      ticker: id,
      shortName: name,
      price: clean + nkd,
      bondPrice: BondPrice(clean, nkd, estimated),
      sourceField: 'LAST',
      board: 'TQCB',
      market: 'bonds',
      fetchedAt: now,
      faceValue: 1000,
      faceUnit: face,
      tradingCurrency: 'RUB',
      matDate: maturity,
      yieldPct: ytm,
      couponPercent: rate,
      couponPeriodDays: period,
      turnover: 1000,
    );

final quotes = <String, MoexQuote>{
  a: quote(
      a, 'Север БО-01', 980, 14, 'SUR', DateTime(2029, 7, 14), 15.4, 14, 92),
  b: quote(b, 'Вектор 001Р-02', 1013, 23, 'RUB', DateTime(2028, 9, 25), 16.8,
      17.5, 183),
  c: quote(c, 'Атлас 001Р-03', 79300, 1200, 'USD', DateTime(2031, 5, 18), 7.7,
      6.8, 183),
  d: quote(
      d, 'Меридиан БО-04', 1000, 12, 'RUB', DateTime(2027, 3, 25), 12, 13, 92),
  stock: MoexQuote(
      ticker: stock,
      shortName: 'Демо акция',
      price: 99,
      sourceField: 'LAST',
      board: 'TQBR',
      market: 'shares',
      fetchedAt: now),
};

MoexPayout coupon(DateTime date, double amount, String currency,
        {bool amountKnown = true}) =>
    MoexPayout(
        date: date,
        amount: amount,
        currency: currency,
        kind: 'Купон',
        amountKnown: amountKnown);

final schedules = <String, List<MoexPayout>>{
  a: [
    for (var y = 2027; y <= 2029; y++)
      for (final m in [1, 4, 7, 10])
        if (!DateTime(y, m, 14).isAfter(DateTime(2029, 7, 14)))
          coupon(DateTime(y, m, 14), 35, 'SUR'),
    MoexPayout(
        date: DateTime(2029, 7, 14),
        amount: 1000,
        currency: 'RUB',
        kind: 'Погашение номинала')
  ],
  b: [
    for (var y = 2027; y <= 2028; y++)
      for (final m in [3, 9]) coupon(DateTime(y, m, 25), 87.5, 'RUB')
  ],
  c: [
    for (var y = 2027; y <= 2031; y++)
      for (final m in [5, 11])
        if (!DateTime(y, m, 18).isAfter(DateTime(2031, 5, 18)))
          coupon(DateTime(y, m, 18), 34, 'USD')
  ],
  d: [coupon(DateTime(2027, 3, 25), 32.5, 'RUB')],
};

class FakeSources {
  final online = ValueNotifier<int>(1);
  final snapshot = ValueNotifier<Map<String, MoexQuote>>(quotes);
  final cached = <String, List<MoexPayout>>{};
  final calls = <(String, bool)>[];
  Future<List<MoexPayout>> Function(String, bool)? fetch;
  FakeSources({bool enabled = true}) {
    online.value = enabled ? 1 : 0;
  }
  BondComparisonSources get sources => BondComparisonSources(
        quotes: snapshot,
        onlineUpdates: online,
        onlineEnabled: () => online.value == 1,
        cachedSchedule: (t) => cached[t] ?? const [],
        loadSchedule: (t, force) {
          calls.add((t, force));
          return fetch?.call(t, force) ??
              Future.value(schedules[t] ?? const []);
        },
        cachedPrice: (_) => null,
        now: () => now,
      );
  void dispose() {
    online.dispose();
    snapshot.dispose();
  }
}

const metrics = [
  'yield',
  'maturity',
  'nominal',
  'price',
  'rate',
  'coupon',
  'total'
];
const titles = [
  'Доходность к погашению',
  'Дата погашения',
  'Номинал',
  'Текущая цена за 1 шт. (с НКД)',
  'Купон (годовая ставка)',
  'Размер купона',
  'Сумма купонов до погашения'
];
Finder key(String name) => find.byKey(ValueKey(name));
Finder cell(String metric, String ticker) =>
    key('comparison-cell-$metric-$ticker');

Widget frame(Widget child, {double scale = 1}) => MaterialApp(
      theme: AppTheme.build(Colors.blue, Brightness.dark),
      builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!),
      home: child,
    );

void viewport(WidgetTester tester, double width, {double height = 880}) {
  tester.view.physicalSize = Size(width, height);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void checkRows(WidgetTester tester) {
  double prev = -double.infinity;
  for (var i = 0; i < metrics.length; i++) {
    final row = key('comparison-metric-${metrics[i]}');
    expect(row, findsOneWidget);
    expect(find.descendant(of: row, matching: find.text(titles[i])),
        findsOneWidget);
    final y = tester.getTopLeft(row).dy;
    expect(y, greaterThan(prev));
    prev = y;
  }
  expect(find.text('Чистая цена'), findsNothing);
  expect(find.text('НКД за 1 шт.'), findsNothing);
  expect(find.text('Частота выплат'), findsNothing);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  setUpAll(() async {
    final fonts = FontLoader('Inter')
      ..addFont(rootBundle.load('assets/fonts/Inter-Regular.ttf'))
      ..addFont(rootBundle.load('assets/fonts/Inter-SemiBold.ttf'))
      ..addFont(rootBundle.load('assets/fonts/Inter-Bold.ttf'));
    await fonts.load();
    dir = await Directory.systemTemp.createTemp('invest_comparison_ui');
    Hive.init(dir.path);
    StorageService.registerAdapters();
    await PortfolioService.init();
    await StorageService.init();
    await OnlineSettingsService.init();
    await OnlinePriceService.init();
    await AppearanceService.init();
    await CurrencyService.init();
    await FavoritesService.init();
    await LogoService.init();
    await TourService.init();
    await TourService.markDone('market');
    await MarketFilterService.init();
  });
  tearDownAll(() async {
    await Hive.close();
    await dir.delete(recursive: true);
  });

  testWidgets(
      'seven rows, 2/3 issues, no clipping at 320–390 dp and accessibility text scales',
      (tester) async {
    final fake = FakeSources();
    addTearDown(fake.dispose);
    viewport(tester, 360);
    for (final count in [3, 2]) {
      for (final width in [320.0, 360.0, 390.0]) {
        for (final scale in [1.0, 1.5, 2.0]) {
          tester.view.physicalSize = Size(width, 880);
          final chosen =
              [quotes[a]!, quotes[b]!, quotes[c]!].take(count).toList();
          await tester.pumpWidget(frame(
              BondComparisonScreen(
                  key: ValueKey('count-$count-$width-$scale'),
                  quotes: chosen,
                  sources: fake.sources),
              scale: scale));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull,
              reason: 'count $count width $width scale $scale');
          checkRows(tester);
          expect(
              find.descendant(
                  of: cell('coupon', a), matching: find.text('35\u00a0RUB')),
              findsOneWidget);
          expect(
              find.descendant(
                  of: cell('total', a), matching: find.text('385\u00a0RUB')),
              findsOneWidget);
          expect(
              find.descendant(
                  of: cell('total', b), matching: find.text('350\u00a0RUB')),
              findsOneWidget);
          expect(
              find.descendant(
                  of: cell('coupon', b), matching: find.text('87,50\u00a0RUB')),
              findsOneWidget);
          if (count == 3) {
            expect(
                find.descendant(
                    of: cell('nominal', c),
                    matching: find.text('1\u00a0000\u00a0USD')),
                findsOneWidget);
            expect(
                find.descendant(
                    of: cell('price', c), matching: find.text('80 500 ₽')),
                findsOneWidget);
            expect(
                find.descendant(
                    of: cell('coupon', c), matching: find.text('34\u00a0USD')),
                findsOneWidget);
            expect(
                find.descendant(
                    of: cell('total', c), matching: find.text('306\u00a0USD')),
                findsOneWidget);
          }
          if (count == 3 && scale == 2)
            expect(key('comparison-horizontal-hint'), findsOneWidget);
          if (scale == 1 && width >= 360)
            expect(key('comparison-horizontal-hint'), findsNothing);
          // Same peer widths; the enlarged layout scrolls as one table.
          expect(tester.getSize(cell('price', a)).width,
              closeTo(tester.getSize(cell('price', b)).width, .1));
          if (count == 3)
            expect(tester.getSize(cell('price', a)).width,
                closeTo(tester.getSize(cell('price', c)).width, .1));
        }
      }
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'offline cached schedule, delayed load, failure and retry do not invent values',
      (tester) async {
    final fake = FakeSources(enabled: false);
    addTearDown(fake.dispose);
    fake.cached[a] = schedules[a]!;
    final pending = {
      a: Completer<List<MoexPayout>>(),
      b: Completer<List<MoexPayout>>()
    };
    fake.fetch = (ticker, force) =>
        force ? Future.value(schedules[ticker]!) : pending[ticker]!.future;
    viewport(tester, 360);
    await tester.pumpWidget(frame(BondComparisonScreen(
        quotes: [quotes[a]!, quotes[b]!], sources: fake.sources)));
    await tester.pump();
    expect(fake.calls, isEmpty);
    expect(key('comparison-offline'), findsOneWidget);
    expect(
        find.descendant(
            of: cell('total', a), matching: find.text('385\u00a0RUB')),
        findsOneWidget);
    expect(find.descendant(of: cell('total', b), matching: find.text('н/д')),
        findsOneWidget);
    fake.online.value = 1;
    await tester.pump();
    expect(key('comparison-loading'), findsOneWidget);
    expect(find.descendant(of: cell('coupon', b), matching: find.text('…')),
        findsOneWidget);
    pending[a]!.completeError(StateError('network'));
    pending[b]!.complete(schedules[b]!);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(key('comparison-schedule-unavailable'), findsOneWidget);
    expect(
        find.descendant(
            of: cell('total', a), matching: find.text('385\u00a0RUB')),
        findsOneWidget);
    await tester.ensureVisible(key('comparison-retry'));
    await tester.pumpAndSettle();
    await tester.tap(key('comparison-retry'));
    await tester.pumpAndSettle();
    expect(fake.calls.where((v) => v.$2).length, 2);
    expect(key('comparison-schedule-unavailable'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'unknown coupon or NKD remains n/d, mixed currencies display separately, quote refresh stays selected',
      (tester) async {
    final fake = FakeSources();
    addTearDown(fake.dispose);
    viewport(tester, 320);
    final maturity = DateTime(2027, 6, 30);
    final q = quote(c, 'Атлас', 79300, 1200, 'USD', maturity, 7.7, 6.8, 92,
        estimated: true);
    final incomplete = MoexQuote(
        ticker: b,
        shortName: 'Вектор',
        price: 1013,
        sourceField: 'LAST',
        board: 'TQCB',
        market: 'bonds',
        fetchedAt: now,
        faceValue: 1000,
        faceUnit: 'RUB',
        matDate: maturity,
        bondPrice: const BondPrice(1013, null, false));
    fake.fetch = (ticker, _) async => ticker == b
        ? [
            coupon(DateTime(2027, 3, 30), 0, 'RUB', amountKnown: false),
            coupon(maturity, 80, 'RUB')
          ]
        : [
            coupon(DateTime(2027, 3, 30), 34, 'USD'),
            coupon(maturity, 12, 'CNY')
          ];
    await tester.pumpWidget(frame(
        BondComparisonScreen(quotes: [incomplete, q], sources: fake.sources)));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.descendant(of: cell('price', b), matching: find.text('н/д')),
        findsOneWidget);
    expect(find.descendant(of: cell('coupon', b), matching: find.text('н/д')),
        findsOneWidget);
    expect(find.descendant(of: cell('total', b), matching: find.text('н/д')),
        findsOneWidget);
    expect(
        find.descendant(
            of: cell('price', c), matching: find.text('≈ 80 500 ₽')),
        findsOneWidget);
    expect(
        find.descendant(
            of: cell('total', c), matching: find.text('34\u00a0USD')),
        findsOneWidget);
    expect(
        find.descendant(
            of: cell('total', c), matching: find.text('12\u00a0CNY')),
        findsOneWidget);
    fake.snapshot.value = {
      c: quote(c, 'Атлас', 80000, 1200, 'USD', maturity, 7.8, 6.8, 92)
    };
    await tester.pumpAndSettle();
    expect(
        find.descendant(of: cell('price', c), matching: find.text('81 200 ₽')),
        findsOneWidget);
    expect(key('comparison-issue-$b'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'actual MarketScreen select/search/filter and return without touching trades or favorites',
      (tester) async {
    final fake = FakeSources();
    addTearDown(fake.dispose);
    viewport(tester, 390);
    await tester.runAsync(() async {
      await OnlineSettingsService.setEnabled(true);
      if (!FavoritesService.isFavorite(a)) await FavoritesService.toggle(a);
    });
    MoexSyncService.marketSnapshot.value = quotes;
    addTearDown(() => MoexSyncService.marketSnapshot.value = const {});
    await tester
        .pumpWidget(frame(MarketScreen(comparisonSources: fake.sources)));
    // Flutter's test binding uses a rejecting HTTP client; wait for any chart
    // fallback, while the actual list uses the synthetic market snapshot.
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pump(const Duration(milliseconds: 450));
    expect(tester.takeException(), isNull);
    final list = find
        .descendant(
            of: key('market-security-list'), matching: find.byType(Scrollable))
        .first;
    Future<void> bring(Finder target, {double delta = 220}) async {
      if (target.evaluate().isEmpty)
        await tester.scrollUntilVisible(target, delta,
            scrollable: list, maxScrolls: 20);
      await tester.ensureVisible(target);
      await tester.pump(const Duration(milliseconds: 200));
    }

    await bring(key('market-comparison-start'));
    await tester.tap(key('market-comparison-start'));
    await tester.pump();
    expect(tester.widget<FilledButton>(key('market-comparison-open')).onPressed,
        isNull);
    await bring(key('market-comparison-check-$a'));
    await tester.tap(key('market-comparison-check-$a'));
    await tester.pump();
    expect(tester.widget<Checkbox>(key('market-comparison-check-$a')).value,
        isTrue);
    expect(key('market-comparison-count'), findsOneWidget);
    tester.view.physicalSize = const Size(320, 880);
    await tester.pumpWidget(
        frame(MarketScreen(comparisonSources: fake.sources), scale: 1.5));
    await tester.pump();
    await bring(key('market-comparison-check-$a'));
    expect(tester.takeException(), isNull);
    expect(tester.widget<Checkbox>(key('market-comparison-check-$a')).value,
        isTrue);
    tester.view.physicalSize = const Size(390, 880);
    await tester
        .pumpWidget(frame(MarketScreen(comparisonSources: fake.sources)));
    await tester.pump();
    final search = find.byType(TextField).first;
    await bring(search, delta: -160);
    await tester.enterText(search, 'Вектор');
    await tester.pump();
    await bring(key('market-comparison-check-$b'));
    await tester.tap(key('market-comparison-check-$b'));
    await tester.pump();
    expect(tester.widget<FilledButton>(key('market-comparison-open')).onPressed,
        isNotNull);
    // Changing the actual existing filter retains the two checked IDs.
    await bring(search, delta: -180);
    await tester.enterText(search, '');
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    await bring(key('market-filter-button'), delta: -180);
    await tester.tap(key('market-filter-button'));
    await tester.pumpAndSettle();
    final foreign = find.text('Валютные').last;
    await tester.ensureVisible(foreign);
    await tester.tap(foreign);
    await tester.pump();
    final apply = find.text('Применить').last;
    await tester.ensureVisible(apply);
    await tester.tap(apply);
    await tester.pumpAndSettle();
    await bring(key('market-comparison-check-$c'));
    await tester.tap(key('market-comparison-check-$c'));
    await tester.pump();
    expect(tester.widget<FilledButton>(key('market-comparison-open')).onPressed,
        isNotNull);
    // Remove the currency filter. Fourth issue cannot be selected until one is removed.
    final chip = find.text('Валютные');
    await bring(chip, delta: -180);
    await tester.tap(chip);
    await tester.pump();
    await bring(key('market-comparison-check-$d'));
    expect(tester.widget<Checkbox>(key('market-comparison-check-$d')).onChanged,
        isNull);
    expect(key('market-comparison-check-$stock'), findsNothing);
    await tester.tap(key('market-comparison-open'));
    await tester.pumpAndSettle();
    expect(find.byType(BondComparisonScreen), findsOneWidget);
    checkRows(tester);
    expect(key('comparison-issue-$a'), findsOneWidget);
    expect(key('comparison-issue-$b'), findsOneWidget);
    expect(key('comparison-issue-$c'), findsOneWidget);
    await tester.tap(key('comparison-remove-$c'));
    await tester.pumpAndSettle();
    expect(key('comparison-issue-$c'), findsNothing);
    await tester.tap(key('comparison-change-selection'));
    await tester.pumpAndSettle();
    await bring(key('market-comparison-count'), delta: -220);
    expect(find.text('Выбрано 2 из 3'), findsOneWidget);
    await tester.tap(key('market-comparison-clear'));
    await tester.pump();
    expect(find.text('Выбрано 0 из 3'), findsOneWidget);
    await tester.tap(key('market-comparison-cancel'));
    await tester.pump();
    expect(key('market-comparison-open'), findsNothing);
    expect(FavoritesService.isFavorite(a), isTrue);
    expect(StorageService.purchases, isEmpty);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
