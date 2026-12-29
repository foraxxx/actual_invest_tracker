import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:invest_tracker/screens/widget_constructor_screen.dart';
import 'package:invest_tracker/services/appearance_service.dart';
import 'package:invest_tracker/services/home_widget_service.dart';
import 'package:invest_tracker/services/portfolio_service.dart';
import 'package:invest_tracker/services/home_widget_config.dart';
import 'package:invest_tracker/widgets/home_widget_preview.dart';

int dateCode(DateTime t) => t.year * 10000 + t.month * 100 + t.day;

WidgetViewData example(
    {bool hidden = false,
    bool large = false,
    bool noQuotes = false,
    bool noBudget = false}) {
  final now = DateTime.now();
  return WidgetViewData(
    title: 'Все портфели',
    value: large ? 12345678 : 194554,
    dayRub: noQuotes ? null : (large ? 58975 : 922),
    dayPct: noQuotes ? null : 0.48,
    profit: large ? 1388779 : 21882,
    profitPct: 12.67,
    updatedAt: DateTime(now.year, now.month, now.day, 11, 20),
    hidden: hidden,
    chart: noQuotes ? const [] : const [100.0, 98.0, 111.0, 105.0, 117.0],
    payouts: noBudget
        ? const []
        : [
            {
              'd': dateCode(now.subtract(const Duration(days: 3))),
              'n': 'Аванс',
              'left': 4500.0,
              'plan': 18000.0
            },
            {
              'd': dateCode(now.add(const Duration(days: 10))),
              'n': 'Зарплата',
              'left': 23000.0,
              'plan': 25000.0
            },
          ],
    month: noBudget ? null : {'n': 'Месяц', 'plan': 43000.0, 'done': 15500.0},
    divs: [
      {
        'd': dateCode(now.add(const Duration(days: 8))),
        'n': 'Лукойл',
        'k': 'Дивиденд',
        'rub': 1234.0
      },
      {
        'd': dateCode(now.add(const Duration(days: 12))),
        'n': 'Газпром',
        'k': 'Купон',
        'rub': 4567.0
      },
    ],
    leaders: const [('Сбербанк', 1.12), ('Лукойл', -0.78), ('Газпром', 0.34)],
  );
}

Widget frame(
  WidgetSize size,
  WidgetSizeConfig cfg,
  WidgetViewData? data, {
  WidgetStyle style = const WidgetStyle(),
  double? width,
  double? height,
  double scale = 1,
}) =>
    MaterialApp(
        home: Scaffold(
            body: Center(
      child: MediaQuery(
        data: MediaQueryData(textScaler: TextScaler.linear(scale)),
        child: SizedBox(
            width: width ?? size.previewWidth,
            height: height ?? size.previewHeight,
            child: HomeWidgetPreview(
                size: size, cfg: cfg, style: style, data: data)),
      ),
    )));

final unified = find.byKey(const ValueKey('widget-preview-unified-metrics'));
final eye = find.byKey(const ValueKey('widget-preview-eye'));
final notice = find.text('Увеличьте\nвиджет');

Finder textPart(String s) => find.textContaining(s, findRichText: true);

void main() {
  // Width checks must use actual app glyphs rather than the test Ahem font.
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final fonts = FontLoader('Inter')
      ..addFont(rootBundle.load('assets/fonts/Inter-Regular.ttf'))
      ..addFont(rootBundle.load('assets/fonts/Inter-Bold.ttf'));
    await fonts.load();
  });

  testWidgets(
      '2×1 unified panel, exact long amounts and privacy at desktop cell sizes',
      (tester) async {
    final cfg = WidgetSizeConfig.defaults(WidgetSize.s21);
    for (final (width, height) in [(160.0, 82.0), (130.0, 70.0)]) {
      for (final scale in [1.0, 1.5, 2.0]) {
        await tester.pumpWidget(frame(
            WidgetSize.s21, cfg.copyWith(time: true), example(large: true),
            width: width, height: height, scale: scale));
        expect(tester.takeException(), isNull,
            reason: '$width × $height scale $scale');
        expect(notice, findsNothing, reason: '$width × $height scale $scale');
        expect(unified, findsOneWidget);
        expect(eye, findsOneWidget);
        expect(find.text('12\u00a0345\u00a0678\u00a0₽'), findsOneWidget);
        expect(textPart('58\u00a0975\u00a0₽'), findsOneWidget);
        expect(textPart('0,48%'), findsOneWidget);
        expect(textPart('1\u00a0388\u00a0779\u00a0₽'), findsOneWidget);
        expect(find.text('11:20'), findsOneWidget);
      }
      await tester.pumpWidget(frame(
          WidgetSize.s21, cfg, example(hidden: true, large: true),
          width: width, height: height));
      expect(tester.takeException(), isNull);
      expect(find.byIcon(Icons.visibility_off_outlined), findsOneWidget);
      expect(textPart('₽'), findsNothing);
      expect(textPart('0,48%'), findsOneWidget);
      expect(textPart('12,67%'), findsOneWidget);
      expect(find.text('••••••'), findsOneWidget);
    }
  });

  testWidgets(
      'small widget respects optional metrics and explicit impossible-size warning',
      (tester) async {
    final cfg = WidgetSizeConfig.defaults(WidgetSize.s21);
    await tester.pumpWidget(frame(
        WidgetSize.s21, cfg.copyWith(today: false, total: false), example()));
    expect(unified, findsNothing);
    expect(eye, findsOneWidget);
    expect(find.text('194\u00a0554\u00a0₽'), findsOneWidget);
    expect(textPart('922'), findsNothing);
    await tester.pumpWidget(
        frame(WidgetSize.s21, cfg.copyWith(today: false), example()));
    expect(unified, findsOneWidget);
    expect(textPart('922'), findsNothing);
    expect(textPart('21\u00a0882'), findsOneWidget);
    await tester
        .pumpWidget(frame(WidgetSize.s21, cfg, example(noQuotes: true)));
    expect(textPart('Нет цен с биржи'), findsOneWidget);
    await tester.pumpWidget(
        frame(WidgetSize.s21, cfg, example(), width: 110, height: 40));
    expect(tester.takeException(), isNull);
    expect(notice, findsOneWidget);
    expect(textPart('₽'), findsNothing);
    // Existing settings are not mutated by a cramped layout.
    expect(cfg.today && cfg.total, isTrue);
    await tester.pumpWidget(frame(WidgetSize.s21, cfg, example()));
    expect(notice, findsNothing);
    expect(unified, findsOneWidget);
  });

  testWidgets('budget-only does not show portfolio or uncover hidden money',
      (tester) async {
    final cfg =
        WidgetSizeConfig.defaults(WidgetSize.s21).copyWith(budgetOnly: true);
    await tester.pumpWidget(frame(WidgetSize.s21, cfg, example()));
    expect(tester.takeException(), isNull);
    expect(eye, findsOneWidget);
    expect(unified, findsNothing);
    expect(find.text('194\u00a0554\u00a0₽'), findsNothing);
    expect(textPart('осталось 4\u00a0500\u00a0₽'), findsOneWidget);
    await tester.pumpWidget(frame(WidgetSize.s21, cfg, example(hidden: true)));
    expect(tester.takeException(), isNull);
    expect(textPart('₽'), findsNothing);
    expect(textPart('75%'), findsOneWidget);
    expect(find.byIcon(Icons.visibility_off_outlined), findsOneWidget);
    await tester
        .pumpWidget(frame(WidgetSize.s21, cfg, example(noBudget: true)));
    expect(tester.takeException(), isNull);
    expect(textPart('не заполнен'), findsOneWidget);
    await tester
        .pumpWidget(frame(WidgetSize.s21, cfg.copyWith(fit: true), example()));
    expect(tester.takeException(), isNull);
    expect(notice, findsNothing);
    expect(textPart('осталось 4\u00a0500\u00a0₽'), findsOneWidget);
  });

  testWidgets(
      'all sizes and selectable modules render with normal and large text',
      (tester) async {
    for (final size in WidgetSize.values) {
      for (final slot
          in (size == WidgetSize.s21 ? [WidgetSlot.none] : slotsFor(size))) {
        final cfg = WidgetSizeConfig.defaults(size).copyWith(slot: slot);
        for (final scale in [1.0, 2.0]) {
          await tester.pumpWidget(frame(size, cfg, example(), scale: scale));
          expect(tester.takeException(), isNull,
              reason: '$size $slot scale $scale');
          expect(notice, findsNothing, reason: '$size $slot scale $scale');
          expect(find.text('194\u00a0554\u00a0₽'), findsOneWidget,
              reason: '$size $slot scale $scale');
          expect(eye, findsOneWidget);
          if (slot == WidgetSlot.budget)
            expect(textPart('осталось'), findsWidgets);
          if (slot == WidgetSlot.payouts)
            expect(textPart('1\u00a0234\u00a0₽'), findsOneWidget);
          if (slot == WidgetSlot.leaders)
            expect(textPart('1,12%'), findsOneWidget);
        }
      }
    }
  });

  testWidgets('4×2 budget tiles are equal and month footer is separate',
      (tester) async {
    final cfg = WidgetSizeConfig.defaults(WidgetSize.s42);
    await tester.pumpWidget(frame(WidgetSize.s42, cfg, example(), scale: 1.5));
    expect(tester.takeException(), isNull);
    final current = find.byKey(const ValueKey('widget-preview-budget-current'));
    final next = find.byKey(const ValueKey('widget-preview-budget-next'));
    expect(current, findsOneWidget);
    expect(next, findsOneWidget);
    expect(tester.getSize(current), tester.getSize(next));
    expect(tester.getCenter(current).dy, lessThan(tester.getCenter(next).dy));
    expect(textPart('Месяц: отложено'), findsOneWidget);
  });

  testWidgets('fit, width, height, shadows and all theme presets remain safe',
      (tester) async {
    for (final preset in WidgetStyle.presets.values) {
      for (final size in WidgetSize.values) {
        final cfg = WidgetSizeConfig.defaults(size)
            .copyWith(fit: true, width: 80, align: 'top');
        await tester.pumpWidget(frame(size, cfg, example(), style: preset.$2));
        expect(tester.takeException(), isNull,
            reason: '$size ${preset.$1} fit');
        await tester.pumpWidget(frame(size,
            cfg.copyWith(fit: false, height: 50, align: 'bottom'), example(),
            style: preset.$2.copyWith(shadow: 'strong', bgAlpha: 0)));
        expect(tester.takeException(), isNull,
            reason: '$size ${preset.$1} constrained');
      }
    }
    final cfg = WidgetSizeConfig.defaults(WidgetSize.s21);
    await tester.pumpWidget(frame(WidgetSize.s21, cfg, example(),
        style: const WidgetStyle(bgAlpha: 0)));
    final box = tester.widget<DecoratedBox>(unified);
    expect((box.decoration as BoxDecoration).color!.alpha, 0);
  });

  testWidgets('actual constructor switches between the six widget designs',
      (tester) async {
    late Directory dir;
    await tester.runAsync(() async {
      dir = await Directory.systemTemp
          .createTemp('invest_widget_constructor_test');
      Hive.init(dir.path);
      await AppearanceService.init();
      await PortfolioService.init();
    });
    addTearDown(() async {
      HomeWidgetService.lastSnapshot.value = null;
      await Hive.close();
      await dir.delete(recursive: true);
    });
    final d = example();
    HomeWidgetService.lastSnapshot.value = {
      'title': d.title,
      'value': d.value,
      'profit': d.profit,
      'pricesAt': d.updatedAt.millisecondsSinceEpoch,
      'pos': [
        {
          'q': 1.0,
          'k': 1.0,
          'p': d.value,
          'c': d.value - d.dayRub!,
          'n': 'TEST'
        }
      ],
      'chart': [
        [0, 100.0],
        [1, 200.0]
      ],
      'pay': d.payouts,
      'month': d.month,
      'divs': d.divs,
    };
    tester.view.physicalSize = const Size(360, 840);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData.dark(), home: const WidgetConstructorScreen()));
    expect(tester.takeException(), isNull);
    for (final size in WidgetSize.values) {
      await tester.tap(find.text(size.label));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: size.label);
      expect(
          tester.widget<HomeWidgetPreview>(find.byType(HomeWidgetPreview)).size,
          size);
      expect(find.text('194\u00a0554\u00a0₽'), findsOneWidget);
      if (size == WidgetSize.s21) expect(unified, findsOneWidget);
      if (size == WidgetSize.s42) {
        expect(find.byKey(const ValueKey('widget-preview-budget-current')),
            findsOneWidget);
        expect(find.byKey(const ValueKey('widget-preview-budget-next')),
            findsOneWidget);
      }
    }
    await tester.tap(find.text('Оформление'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(HomeWidgetPreview), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
