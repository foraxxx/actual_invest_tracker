import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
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

void viewport(WidgetTester tester, double width,
    {double height = 880, double dpr = 1}) {
  tester.view.physicalSize = Size(width * dpr, height * dpr);
  tester.view.devicePixelRatio = dpr;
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

// The previous test checked that off-screen widgets existed, not that they
// were actually rendered inside the available width. Assert global painted
// bounds, header/data alignment and intact single-line amounts instead.
void checkWidth(WidgetTester tester, List<String> tickers,
    {required bool sideBySide,
    required double width,
    double minValueFont = 0}) {
  expect(key('comparison-horizontal-hint'), findsNothing);
  expect(key('comparison-horizontal-scroll'), findsNothing);
  final comparison = find.byType(BondComparisonScreen);
  final horizontalScrollables = find.descendant(
      of: comparison,
      matching: find.byWidgetPredicate((w) =>
          w is Scrollable &&
          (w.axisDirection == AxisDirection.left ||
              w.axisDirection == AxisDirection.right)));
  expect(horizontalScrollables, findsNothing);
  final header = [
    for (final ticker in tickers)
      tester.getRect(key('comparison-issue-$ticker')),
  ];
  for (var i = 0; i < tickers.length; i++) {
    final h = header[i];
    expect(h.left, greaterThanOrEqualTo(0));
    expect(h.right, lessThanOrEqualTo(width + .05));
    final remove = tester.getSize(key('comparison-remove-${tickers[i]}'));
    expect(remove.width, greaterThanOrEqualTo(48));
    expect(remove.height, greaterThanOrEqualTo(48));
    if (i > 0) {
      if (sideBySide) {
        expect(h.top, closeTo(header[0].top, .1));
        expect(h.bottom, closeTo(header[0].bottom, .1));
        expect(h.width, closeTo(header[0].width, .1));
        expect(h.left, greaterThan(header[i - 1].right));
      } else {
        expect(h.top, greaterThan(header[i - 1].bottom));
      }
    }
  }
  for (final metric in metrics) {
    Rect? previous;
    for (var i = 0; i < tickers.length; i++) {
      final c = cell(metric, tickers[i]);
      final rect = tester.getRect(c);
      expect(rect.left, greaterThanOrEqualTo(0));
      expect(rect.right, lessThanOrEqualTo(width + .05));
      if (sideBySide) {
        expect(rect.left, closeTo(header[i].left, .1));
        expect(rect.right, closeTo(header[i].right, .1));
        if (previous != null) expect(rect.left, greaterThan(previous.right));
      } else if (previous != null) {
        expect(rect.top, greaterThan(previous.bottom));
      }
      previous = rect;
      final texts = find.descendant(of: c, matching: find.byType(Text));
      for (var j = 0; j < texts.evaluate().length; j++) {
        final text = texts.at(j);
        final widget = tester.widget<Text>(text);
        expect(widget.maxLines, 1, reason: widget.data);
        expect(widget.softWrap, isFalse, reason: widget.data);
        expect(widget.overflow, isNot(TextOverflow.ellipsis));
        final paragraph = tester.renderObject<RenderParagraph>(text);
        expect(paragraph.didExceedMaxLines, isFalse, reason: widget.data);
        final painted = tester.getRect(text);
        expect(painted.left, greaterThanOrEqualTo(rect.left - .1),
            reason: '$metric: ${widget.data}');
        expect(painted.right, lessThanOrEqualTo(rect.right + .1),
            reason: '$metric: ${widget.data}');
        expect(painted.top, greaterThanOrEqualTo(rect.top - .1));
        expect(painted.bottom, lessThanOrEqualTo(rect.bottom + .1));
        if (widget.key == null && minValueFont > 0) {
          final ctx = tester.element(text);
          final size =
              MediaQuery.textScalerOf(ctx).scale(widget.style!.fontSize!) *
                  painted.width /
                  paragraph.size.width;
          expect(size, greaterThanOrEqualTo(minValueFont), reason: widget.data);
        }
      }
    }
  }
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
        for (final scale in [1.0, 1.10, 1.15, 1.2, 1.3, 1.5, 2.0]) {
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
          checkWidth(tester, chosen.map((q) => q.ticker).toList(),
              sideBySide: scale <= 1.3 || (count == 2 && scale == 1.5),
              width: width,
              minValueFont: 11.5);
          for (final ticker in chosen.map((q) => q.ticker)) {
            final frequency = key('comparison-frequency-$ticker');
            expect(frequency, findsOneWidget);
            expect(tester.widget<Text>(frequency).data,
                ticker == a ? '4 раза в год' : '2 раза в год');
            final amount = find
                .descendant(
                    of: cell('coupon', ticker), matching: find.byType(Text))
                .last;
            expect(tester.getRect(frequency).bottom,
                lessThanOrEqualTo(tester.getRect(amount).top));
          }
        }
      }
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'regression: 591 physical pixels, larger system text, long amounts and currencies fit together',
      (tester) async {
    final fake = FakeSources();
    addTearDown(fake.dispose);
    const width = 591 / 1.65;
    viewport(tester, width, dpr: 1.65);
    final chosen = [
      quote(a, 'Газовая компания ЗО31-1-Д длинное название', 63439, 1314, 'USD',
          DateTime(2031, 5, 18), 10.18, 6.8, 183),
      quote(b, 'Облигации крупного эмитента БО-01', 102301, 334, 'RUB',
          DateTime(2028, 9, 25), 16.8, 17.5, 30),
      quote(c, 'Международный выпуск 002Р-03', 321099, 5700, 'CNY',
          DateTime(2031, 5, 18), 7.7, 6.8, 183),
    ];
    fake.snapshot.value = {for (final q in chosen) q.ticker: q};
    fake.fetch = (ticker, _) async => ticker == b
        ? [
            for (var y = 2027; y <= 2028; y++)
              for (var m = 1; m <= 12; m++)
                if (!DateTime(y, m, 25).isAfter(DateTime(2028, 9, 25)))
                  coupon(DateTime(y, m, 25), 2085.75, 'RUB'),
          ]
        : [
            for (var y = 2027; y <= 2031; y++)
              for (final m in [5, 11])
                if (!DateTime(y, m, 18).isAfter(DateTime(2031, 5, 18)))
                  coupon(DateTime(y, m, 18), ticker == a ? 874.25 : 1234.56,
                      ticker == a ? 'USD' : 'CNY'),
          ];
    for (final scale in [1.0, 1.15, 1.3]) {
      await tester.pumpWidget(frame(
          BondComparisonScreen(
              key: ValueKey(scale), quotes: chosen, sources: fake.sources),
          scale: scale));
      await tester.pumpAndSettle();
      checkWidth(tester, [a, b, c],
          sideBySide: true, width: width, minValueFont: 11);
      expect(
          find.descendant(
              of: cell('price', a), matching: find.text('64 753 ₽')),
          findsOneWidget);
      expect(
          find.descendant(
              of: cell('price', b), matching: find.text('102 635 ₽')),
          findsOneWidget);
      expect(
          find.descendant(
              of: cell('coupon', c),
              matching: find.text('1\u00a0234,56\u00a0CNY')),
          findsOneWidget);
      expect(
          find.descendant(
              of: cell('total', c),
              matching: find.text('11\u00a0111,04\u00a0CNY')),
          findsOneWidget);
      expect(tester.widget<Text>(key('comparison-frequency-$b')).data,
          '12 раз в год');
      expect(tester.takeException(), isNull);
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
    Future<void> showStatus(String name) async {
      final target = key(name);
      if (target.evaluate().isEmpty) {
        final scroll = find
            .descendant(
                of: find.byType(BondComparisonScreen),
                matching: find.byType(Scrollable))
            .first;
        await tester.scrollUntilVisible(target, 120, scrollable: scroll);
      }
      await tester.ensureVisible(target);
      await tester.pumpAndSettle();
      expect(target, findsOneWidget);
    }

    await showStatus('comparison-offline');
    expect(
        find.descendant(
            of: cell('total', a), matching: find.text('385\u00a0RUB')),
        findsOneWidget);
    expect(find.descendant(of: cell('total', b), matching: find.text('н/д')),
        findsOneWidget);
    fake.online.value = 1;
    await tester.pump();
    await showStatus('comparison-loading');
    expect(find.descendant(of: cell('coupon', b), matching: find.text('…')),
        findsOneWidget);
    pending[a]!.completeError(StateError('network'));
    pending[b]!.complete(schedules[b]!);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await showStatus('comparison-schedule-unavailable');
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
    expect(tester.widget<Text>(key('comparison-frequency-$b')).data,
        'Частота н/д');
    expect(tester.widget<Text>(key('comparison-frequency-$c')).data,
        '4 раза в год');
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
      if (target.evaluate().isEmpty) {
        await tester.scrollUntilVisible(target, delta,
            scrollable: list, maxScrolls: 20);
      }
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
    tester.view.physicalSize = const Size(360, 880);
    await tester.pumpWidget(
        frame(MarketScreen(comparisonSources: fake.sources), scale: 1.15));
    await tester.pump();
    await tester.tap(key('market-comparison-open'));
    await tester.pumpAndSettle();
    expect(find.byType(BondComparisonScreen), findsOneWidget);
    checkWidth(tester, [a, b, c],
        sideBySide: true, width: 360, minValueFont: 11.5);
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
    await bring(key('market-comparison-cancel'), delta: -220);
    await tester.tap(key('market-comparison-cancel'));
    await tester.pump();
    expect(key('market-comparison-open'), findsNothing);
    expect(FavoritesService.isFavorite(a), isTrue);
    expect(StorageService.purchases, isEmpty);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
