import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:invest_tracker/design/app_theme.dart';
import 'package:invest_tracker/design/charts.dart';
import 'package:invest_tracker/models/purchase.dart';
import 'package:invest_tracker/screens/dashboard_screen.dart';
import 'package:invest_tracker/services/appearance_service.dart';
import 'package:invest_tracker/services/beta_service.dart';
import 'package:invest_tracker/services/budget_service.dart';
import 'package:invest_tracker/services/cbr_service.dart';
import 'package:invest_tracker/services/currency_service.dart';
import 'package:invest_tracker/services/dividend_history_service.dart';
import 'package:invest_tracker/services/favorites_service.dart';
import 'package:invest_tracker/services/goal_service.dart';
import 'package:invest_tracker/services/iis_service.dart';
import 'package:invest_tracker/services/logo_service.dart';
import 'package:invest_tracker/services/manual_price_service.dart';
import 'package:invest_tracker/services/mini_history_service.dart';
import 'package:invest_tracker/services/online_price_service.dart';
import 'package:invest_tracker/services/online_settings_service.dart';
import 'package:invest_tracker/services/portfolio_service.dart';
import 'package:invest_tracker/services/position_exposure.dart';
import 'package:invest_tracker/services/price_history_cache.dart';
import 'package:invest_tracker/services/sector_service.dart';
import 'package:invest_tracker/services/storage_service.dart';
import 'package:invest_tracker/services/tax_service.dart';
import 'package:invest_tracker/services/theme_service.dart';
import 'package:invest_tracker/services/tour_service.dart';

const energy = 'Электроэнергетика';
const corporate = 'Корпоративные облигации';
const unknown = 'Не определена';
const energyTicker = 'DEMO-ENERGY-LONG-01';
const bondTicker = 'DEMO-CORPORATE-BOND-01';
const custom = 'Длинный пользовательский сектор';
const otherTicker = 'DEMO-OTHER-SECURITY';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;

  setUpAll(() async {
    dir = await Directory.systemTemp.createTemp('invest_distribution_labels');
    Hive.init(dir.path);
    StorageService.registerAdapters();
    await PortfolioService.init();
    await PortfolioService.create('Тестовый портфель');
    await StorageService.init();
    await ThemeService.init();
    await FavoritesService.init();
    await CurrencyService.init();
    await TaxService.init();
    await SectorService.init();
    await ManualPriceService.init();
    await LogoService.init();
    await OnlineSettingsService.init();
    await OnlineSettingsService.setEnabled(false);
    await OnlinePriceService.init();
    await TourService.init();
    await TourService.markDone('dashboard');
    await AppearanceService.init();
    await MiniHistoryService.init();
    await GoalService.init();
    await IisService.init();
    await BudgetService.init();
    await CbrService.init();
    await BetaService.init();
    await PriceHistoryCache.init();
    await DividendHistoryService.init();

    final date = DateTime.now().subtract(const Duration(days: 3));
    await StorageService.replaceFinancialData(
      deposits: const [],
      incomes: const [],
      plans: const [],
      purchases: [
        Purchase(
            id: 'energy',
            date: date,
            ticker: energyTicker,
            name: 'Энергия',
            type: AssetType.stock,
            quantity: 5,
            pricePerUnit: 1000),
        Purchase(
            id: 'bond',
            date: date,
            ticker: bondTicker,
            name: 'Облигация',
            type: AssetType.bond,
            quantity: 2,
            pricePerUnit: 1000),
        Purchase(
            id: 'other',
            date: date,
            ticker: otherTicker,
            name: 'Демо',
            type: AssetType.stock,
            quantity: 1,
            pricePerUnit: 1300),
      ],
    );
    await SectorService.assignSector(energyTicker, energy);
    // The existing normalization must still display the full canonical name.
    await SectorService.assignSector(bondTicker, 'Корп. облигации');
    await SectorService.assignSector(otherTicker, custom);
    // Use a configured, collapsed passive goal so the test exercises the
    // allocation card rather than unrelated goal-setup/goal-amount rows.
    // Seed fresh market-yield metadata to keep the fixture wholly offline.
    await GoalService.savePassive(const PassiveGoal(
        monthly: 500, monthlySaving: 100, newYieldPct: 10));
    await GoalService.setMeta('marketYield', jsonEncode({
      'v': 10,
      'at': DateTime.now().toIso8601String(),
    }));
    await AppearanceService.setGroupCollapsed('sec_passive', true);
    await AppearanceService.setHoldingsGrouping(HoldingsGrouping.collapsible);
    await AppearanceService.setGroupCollapsed(HoldingSection.stock.name, true);
    await AppearanceService.setGroupCollapsed(HoldingSection.bond.name, true);
    await AppearanceService.setSectionPreview(SectionPreview.preview);
    // The alternate tile layout avoids unrelated legacy list-metric overflow
    // when the collapsed distribution brings those rows into the viewport.
    await AppearanceService.setMetricsLayout(MetricsLayout.tiles);
  });

  setUp(() async {
    await AppearanceService.setGroupCollapsed('sec_alloc', false);
    await AppearanceService.setAllocationTab('sectors');
  });

  tearDownAll(() async {
    await Hive.close();
    await dir.delete(recursive: true);
  });

  Finder by(String key) => find.byKey(ValueKey(key));

  Widget frame(Widget screen, double scale) => MaterialApp(
        theme: AppTheme.build(Colors.blue, Brightness.dark),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: screen,
      );

  void viewport(WidgetTester tester, double width, {double height = 900}) {
    tester.view.physicalSize = Size(width, height);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  Future<void> settle(WidgetTester tester) async {
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 35));
    });
    await tester.pumpAndSettle();
  }

  void checkOneLine(WidgetTester tester, Finder finder) {
    final text = tester.widget<Text>(finder);
    expect(text.softWrap, isFalse);
    expect(text.maxLines, 1);
    expect(text.overflow, isNot(TextOverflow.ellipsis));
    final paragraph = tester.renderObject<RenderParagraph>(finder);
    expect(paragraph.didExceedMaxLines, isFalse);
  }

  void checkLegend(WidgetTester tester, String name, String percentage) {
    final chip = by('donut-legend-$name');
    final label = by('donut-legend-label-$name');
    final percent = by('donut-legend-percent-$name');
    expect(chip, findsOneWidget);
    expect(tester.widget<Text>(label).data, name);
    expect(tester.widget<Text>(percent).data, percentage);
    checkOneLine(tester, label);
    checkOneLine(tester, percent);
    final chipRect = tester.getRect(chip);
    final labelRect = tester.getRect(label);
    final percentRect = tester.getRect(percent);
    expect(labelRect.width, greaterThan(0));
    expect(percentRect.width, greaterThan(0));
    expect(labelRect.left, greaterThanOrEqualTo(chipRect.left - .5));
    expect(percentRect.right, lessThanOrEqualTo(chipRect.right + .5));
    expect(labelRect.right, lessThanOrEqualTo(percentRect.left + .5));
    // Names and percentages stay on the same row, even when the name scales.
    expect(labelRect.center.dy, closeTo(percentRect.center.dy, 1));
  }

  Future<void> select(WidgetTester tester, String name) async {
    final chart = tester.widget<DonutChart>(find.byType(DonutChart));
    final total = chart.data.values.fold<double>(0, (a, b) => a + b);
    final part = chart.data[name]!;
    final percent = '${(part / total * 100).toStringAsFixed(0)}%';
    checkLegend(tester, name, percent);
    await tester.ensureVisible(by('donut-legend-$name'));
    await settle(tester);
    final center = by('donut-center-label');
    // The existing chart selection index is retained when changing tabs.
    // If this entry is already selected, exercise its deselect/reselect action.
    if (tester.widget<Text>(center).data == name) {
      await tester.tap(by('donut-legend-$name'));
      await settle(tester);
      expect(tester.widget<Text>(center).data, isNot(name));
    }
    await tester.tap(by('donut-legend-$name'));
    await settle(tester);
    expect(tester.widget<Text>(center).data, name);
    checkOneLine(tester, center);
    checkOneLine(tester, by('donut-center-value'));
    checkOneLine(tester, by('donut-center-percent'));
    expect(tester.widget<Text>(by('donut-center-percent')).data,
        '${(part / total * 100).toStringAsFixed(1)}%');
    expect(tester.getRect(center).width, lessThanOrEqualTo(chart.size * .56 + 1));
    expect(tester.takeException(), isNull);
  }

  // Test the shared chart in exactly the horizontal space available inside
  // a dashboard distribution card. The longer legend may use a whole row,
  // but numeric values must remain at their normal text scale and not clip.
  testWidgets('long full labels and percentages fit all distribution widths and scales',
      (tester) async {
    const data = {
      energy: 5000.0,
      corporate: 2000.0,
      custom: 1300.0,
      energyTicker: 300.0,
      unknown: 100.0,
    };
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    tester.view.devicePixelRatio = 1;
    for (final width in [320.0, 360.0, 390.0]) {
      tester.view.physicalSize = Size(width, 900);
      for (final scale in [1.0, 1.5, 2.0]) {
        await tester.pumpWidget(frame(
          Scaffold(
            body: Center(
              child: SizedBox(
                width: width - 58,
                child: DonutChart(
                  key: ValueKey('$width-$scale'),
                  data: data,
                  valueFormatter: (v) => '${v.toStringAsFixed(0)} ₽',
                ),
              ),
            ),
          ),
          scale,
        ));
        await settle(tester);
        expect(tester.takeException(), isNull);
        for (final name in [energy, corporate, custom, energyTicker, unknown]) {
          final total = data.values.fold<double>(0, (a, b) => a + b);
          checkLegend(tester, name, '${(data[name]! / total * 100).toStringAsFixed(0)}%');
        }
        await select(tester, energy);
        await select(tester, corporate);
      }
    }
  });

  Future<void> showAllocation(WidgetTester tester) async {
    final title = find.text('Распределение');
    if (title.evaluate().isEmpty) {
      final mainScroll = find.descendant(
          of: find.byType(ListView).first, matching: find.byType(Scrollable)).first;
      await tester.scrollUntilVisible(title, 400, scrollable: mainScroll);
    }
    await tester.ensureVisible(title);
    await settle(tester);
    checkOneLine(tester, title);
  }

  // Exercise the real Dashboard entry point, tab changes and tap selection
  // instead of relying only on a detached chart harness.
  for (final width in [320.0, 360.0, 390.0]) {
    testWidgets('Dashboard distribution at $width dp and enlarged text',
        (tester) async {
      viewport(tester, width);
      final oldHitTestWarning = WidgetController.hitTestWarningShouldBeFatal;
      WidgetController.hitTestWarningShouldBeFatal = true;
      addTearDown(() =>
          WidgetController.hitTestWarningShouldBeFatal = oldHitTestWarning);
      await tester.pumpWidget(frame(const DashboardScreen(), 1));
      await settle(tester);
      await showAllocation(tester);
      expect(find.byType(DonutChart), findsOneWidget);
      for (final scale in [1.0, 1.5, 2.0]) {
        await tester.pumpWidget(frame(const DashboardScreen(), scale));
        await settle(tester);
        await showAllocation(tester);
        final sectors = find.text('По секторам');
        await tester.ensureVisible(sectors);
        await settle(tester);
        await tester.tap(sectors);
        await settle(tester);
        final chart = tester.widget<DonutChart>(find.byType(DonutChart));
        expect(chart.data.keys, containsAll([energy, corporate, custom]));
        await select(tester, energy);

        final tickers = find.text('По бумагам');
        await tester.ensureVisible(tickers);
        await settle(tester);
        await tester.tap(tickers);
        await settle(tester);
        await select(tester, energyTicker);

        final currencies = find.text('По валютам');
        await tester.ensureVisible(currencies);
        await settle(tester);
        await tester.tap(currencies);
        await settle(tester);
        expect(tester.widget<DonutChart>(find.byType(DonutChart)).data.keys,
            contains(unknown));
        await select(tester, unknown);
        expect(tester.takeException(), isNull);
      }

      // Collapsed distribution also preserves complete names and percentages.
      await tester.ensureVisible(find.text('По секторам'));
      await settle(tester);
      await tester.tap(find.text('По секторам'));
      await settle(tester);
      final title = find.text('Распределение');
      await tester.ensureVisible(title);
      await settle(tester);
      await tester.runAsync(() async {
        await tester.tap(title);
        await Future<void>.delayed(const Duration(milliseconds: 80));
      });
      await settle(tester);
      for (final name in [energy, corporate, custom]) {
        final pair = by('allocation-preview-$name');
        expect(pair, findsOneWidget);
        expect(tester.widget<Text>(pair).data, startsWith('$name '));
        expect(tester.widget<Text>(pair).data, endsWith('%'));
        checkOneLine(tester, pair);
      }
      expect(tester.takeException(), isNull);
    });
  }
}
