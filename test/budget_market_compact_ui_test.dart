import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:invest_tracker/design/app_theme.dart';
import 'package:invest_tracker/design/fields.dart';
import 'package:invest_tracker/screens/budget_screen.dart';
import 'package:invest_tracker/screens/market_screen.dart';
import 'package:invest_tracker/services/appearance_service.dart';
import 'package:invest_tracker/services/budget_service.dart';
import 'package:invest_tracker/services/cbr_fx_service.dart';
import 'package:invest_tracker/services/currency_service.dart';
import 'package:invest_tracker/services/moex_service.dart';
import 'package:invest_tracker/services/moex_sync_service.dart';
import 'package:invest_tracker/services/tour_service.dart';

void main() {
  late Directory dir;
  final now = DateTime.now();
  final y = now.year;
  final m = now.month;

  setUpAll(() async {
    dir = await Directory.systemTemp.createTemp('invest_compact_ui');
    Hive.init(dir.path);
    await AppearanceService.init();
    await BudgetService.init();
    await CurrencyService.init();
    await TourService.init();
    await TourService.markDone('budget');
  });

  setUp(() async {
    await BudgetService.replaceAll(const {});
    await BudgetService.ensureStarted();
    await BudgetService.checkMonthChange();
    await BudgetService.saveMonth(
      year: y, month: m,
      income: const [1250000, 45000],
      dayOverride: [1, math.min(now.day + 1, daysInMonth(y, m))],
      living: 10000,
      extras: const [BudgetExtra(id: 'extra', name: 'Премия длинное название',
          day: 1, amount: 12500, payout: 0)],
    );
    for (final (id, name, source) in [
      ('half', 'Старая пополам', BudgetSource.half),
      ('salary', 'Старая зарплата', BudgetSource.salary),
      ('advance', 'Старая аванс', BudgetSource.advance),
      ('auto', 'Старая авто', BudgetSource.auto),
    ]) {
      await BudgetService.saveCategory(BudgetCategory(id: id, name: name, emoji: '•'));
      await BudgetService.setItem(y, m, id, BudgetItem(amount: 4500, source: source));
    }
    await BudgetService.saveCategory(const BudgetCategory(id: 'new', name: 'Новая тестовая', emoji: '•'));
  });

  tearDownAll(() async {
    await Hive.close();
    await dir.delete(recursive: true);
  });

  Widget frame(Widget screen, {double scale = 1}) =>
      MaterialApp(theme: AppTheme.build(Colors.blue, Brightness.dark),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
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
    await tester.runAsync(() async { await Future<void>.delayed(const Duration(milliseconds: 40)); });
    await tester.pumpAndSettle();
  }

  ValueKey<String> key(String name) => ValueKey(name);
  Finder by(String name) => find.byKey(key(name));

  Future<void> openBudget(WidgetTester tester, {double scale = 1}) async {
    await tester.pumpWidget(frame(const BudgetScreen(), scale: scale));
    await settle(tester);
    expect(by('budget-pay-tile-0'), findsOneWidget);
    expect(tester.takeException(), isNull);
  }

  Future<void> save(WidgetTester tester) async {
    final button = find.text('Сохранить').last;
    await tester.ensureVisible(button);
    await tester.runAsync(() async {
      await tester.tap(button);
      await Future<void>.delayed(const Duration(milliseconds: 150));
    });
    await settle(tester);
    expect(tester.takeException(), isNull);
  }

  void checkModes(WidgetTester tester) {
    final manual = find.text('Вручную');
    final auto = find.text('Авто');
    expect(manual, findsOneWidget);
    expect(auto, findsOneWidget);
    expect(find.text('Пополам'), findsNothing);
    final toggle = find.byType(SegmentedToggle<BudgetSource>);
    expect(toggle, findsOneWidget);
    expect(tester.widget<SegmentedToggle<BudgetSource>>(toggle).values,
        [BudgetSource.manual, BudgetSource.auto]);
    expect(tester.widget<Text>(manual).style!.fontSize, tester.widget<Text>(auto).style!.fontSize);
  }

  testWidgets('карточки выплат одинаковые при разной дате, премии и крупном числе; поля доходов тоже', (tester) async {
    viewport(tester, 360);
    await openBudget(tester);
    for (final width in [360.0, 390.0, 320.0]) {
      tester.view.physicalSize = Size(width, 900);
      await settle(tester);
      final a = tester.getSize(by('budget-pay-tile-0'));
      final b = tester.getSize(by('budget-pay-tile-1'));
      expect(a.width, closeTo(b.width, .01));
      expect(a.height, closeTo(b.height, .01));
      expect(tester.getTopLeft(by('budget-pay-tile-0')).dy,
          closeTo(tester.getTopLeft(by('budget-pay-tile-1')).dy, .01));
      expect(tester.takeException(), isNull);
    }

    tester.view.physicalSize = const Size(360, 900);
    await settle(tester);
    await tester.tap(find.text('Зарплата').first);
    await settle(tester);
    for (int i = 0; i < 2; i++) {
      final amount = by('budget-income-amount-$i');
      final date = by('budget-income-date-$i');
      expect(amount, findsOneWidget);
      expect(date, findsOneWidget);
      expect(tester.getSize(amount).width, closeTo(tester.getSize(date).width, .01));
      expect(tester.getSize(amount).height, closeTo(tester.getSize(date).height, .01));
      expect(tester.getTopLeft(amount).dy, closeTo(tester.getTopLeft(date).dy, .01));
    }
    await tester.tap(by('budget-income-date-0'));
    await settle(tester);
    // Календарь действительно открывается из нового поля, а не имитация.
    expect(find.text('Сегодня'), findsOneWidget);
    expect(find.textContaining(RegExp(r'^Выбрать 1 ')), findsOneWidget);
    await tester.tap(find.text('2').last);
    await settle(tester);
    await tester.tap(find.textContaining(RegExp(r'^Выбрать 2 ')));
    await settle(tester);
    expect(find.descendant(of: by('budget-income-date-0'), matching: find.textContaining(RegExp(r'^02\.'))), findsOneWidget);
    final extra = find.textContaining('Премия длинное название ·').first;
    await tester.ensureVisible(extra);
    await settle(tester);
    await tester.tap(extra);
    await settle(tester);
    final extraAmount = by('budget-extra-amount');
    final extraDate = by('budget-extra-date');
    expect(tester.getSize(extraAmount).width, closeTo(tester.getSize(extraDate).width, .01));
    expect(tester.getSize(extraAmount).height, closeTo(tester.getSize(extraDate).height, .01));
    await tester.tap(find.byIcon(Icons.close_rounded).last);
    await settle(tester);
    final autoBefore = List<double>.of(BudgetService.view(y, m).lineFor('auto')!.basePlan);
    final amount = find.descendant(of: by('budget-income-amount-0'), matching: find.byType(TextField));
    await tester.enterText(amount, '1450000');
    await save(tester);
    final month = BudgetService.monthData(y, m)!;
    expect(month.income[0], 1450000);
    expect(BudgetService.view(y, m).payDay(0), 2);
    expect(BudgetService.view(y, m).lineFor('auto')!.basePlan, autoBefore);
  });

  for (final (id, source) in [
    ('half', BudgetSource.half),
    ('salary', BudgetSource.salary),
    ('advance', BudgetSource.advance),
  ]) {
    testWidgets('старый режим ${source.name}: два поля, сохранение без изменения', (tester) async {
      viewport(tester, 390);
      await openBudget(tester);
      final previous = BudgetService.view(y, m).lineFor(id)!;
      final pair = List<double>.of(previous.basePlan);
      final before = BudgetService.monthData(y, m)!.toJson();
      final row = by('budget-category-row-$id');
      await tester.ensureVisible(row);
      await settle(tester);
      await tester.tap(row);
      await settle(tester);
      checkModes(tester);
      for (int i = 0; i < 2; i++) {
        final field = tester.widget<AppTextField>(by('budget-split-$i'));
        expect(double.tryParse(field.controller.text) ?? 0, pair[i]);
      }
      await save(tester);
      expect(find.text('Вручную'), findsNothing);
      final after = BudgetService.view(y, m).lineFor(id)!;
      expect(after.item!.source, source);
      expect(after.basePlan, pair);
      expect(BudgetService.monthData(y, m)!.toJson(), before);
    });
  }

  testWidgets('изменение одного поля старого плана сохраняет новую независимую пару', (tester) async {
    viewport(tester, 390);
    await openBudget(tester);
    final row = by('budget-category-row-salary');
    await tester.ensureVisible(row);
    await settle(tester);
    await tester.tap(row);
    await settle(tester);
    final entry = find.descendant(of: by('budget-split-1'), matching: find.byType(TextField));
    await tester.enterText(entry, '1234');
    await save(tester);
    final changed = BudgetService.view(y, m).lineFor('salary')!;
    expect(changed.item!.source, BudgetSource.manual);
    expect(changed.basePlan, [4500, 1234]);
  });

  testWidgets('добавление категории: только два режима, авто сохраняет выбранную сумму', (tester) async {
    viewport(tester, 390);
    await openBudget(tester);
    await tester.tap(find.text('+ Добавить'));
    await settle(tester);
    checkModes(tester);
    await tester.ensureVisible(find.text('• Новая тестовая'));
    await tester.tap(find.text('• Новая тестовая'));
    await settle(tester);
    await tester.ensureVisible(find.text('Авто'));
    await tester.tap(find.text('Авто'));
    await settle(tester);
    expect(by('budget-split-0'), findsNothing);
    final field = find.descendant(of: by('budget-total'), matching: find.byType(TextField));
    await tester.enterText(field, '4321');
    final button = find.text('Добавить').last;
    await tester.ensureVisible(button);
    await tester.runAsync(() async {
      await tester.tap(button);
      await Future<void>.delayed(const Duration(milliseconds: 150));
    });
    await settle(tester);
    final line = BudgetService.view(y, m).lineFor('new')!;
    expect(line.item!.source, BudgetSource.auto);
    expect(line.item!.amount, 4321);
    expect(tester.takeException(), isNull);
  });

  testWidgets('крупный текст и узкая ширина: поля бюджета остаются доступны', (tester) async {
    viewport(tester, 300);
    await openBudget(tester, scale: 1.6);
    await tester.tap(find.text('Зарплата').first);
    await settle(tester);
    final amount = by('budget-income-amount-0');
    final date = by('budget-income-date-0');
    expect(tester.getSize(amount).width, closeTo(tester.getSize(date).width, .01));
    expect(tester.getTopLeft(date).dy, greaterThan(tester.getTopLeft(amount).dy));
    expect(tester.takeException(), isNull);
  });

  testWidgets('биржа показывает в одной строке только официальные курсы без дат и МБ', (tester) async {
    viewport(tester, 360);
    await tester.runAsync(() async {
      final date = CbrFxService.moscowDay();
      final stamp = '${date.day.toString().padLeft(2, '0')}.${date.month.toString().padLeft(2, '0')}.${date.year}';
      final xml = '<ValCurs Date="$stamp">'
          '<Valute><CharCode>USD</CharCode><Nominal>1</Nominal><Value>81,9040</Value></Valute>'
          '<Valute><CharCode>EUR</CharCode><Nominal>1</Nominal><Value>87,5963</Value></Valute>'
          '<Valute><CharCode>CNY</CharCode><Nominal>1</Nominal><Value>12,2364</Value></Valute>'
          '</ValCurs>';
      final client = MockClient((_) async => http.Response(xml, 200));
      expect(await CurrencyService.refreshOfficialRates(force: true, client: client), true);
    });
    MoexService.marketCurrencyQuotes['USD'] = CurrencyMarketQuote('USD000UTSTOM', 82.76, 'LAST', now);
    MoexSyncService.currencyRates.value = const {'USD': 82.76};
    addTearDown(() {
      MoexService.marketCurrencyQuotes.clear();
      MoexSyncService.currencyRates.value = const {};
    });
    for (final width in [360.0, 320.0, 250.0]) {
      tester.view.physicalSize = Size(width, 900);
      await tester.pumpWidget(frame(const Scaffold(body: MarketRatesCard()), scale: 1.3));
      await settle(tester);
      for (final text in ['USD', 'EUR', 'CNY', '81,90', '87,60', '12,24']) {
        expect(find.text(text), findsOneWidget);
      }
      expect(find.text('ЦБ РФ'), findsNothing);
      expect(find.text('МБ 82,76'), findsNothing);
      expect(find.text('Не обновлён'), findsNothing);
      expect(find.text('Дата неизвестна'), findsNothing);
      final ys = ['81,90', '87,60', '12,24'].map((s) => tester.getCenter(find.text(s)).dy).toList();
      expect(ys[0], closeTo(ys[1], .1));
      expect(ys[1], closeTo(ys[2], .1));
      expect(tester.takeException(), isNull);
    }
  });
}
