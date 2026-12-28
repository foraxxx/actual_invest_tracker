import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:invest_tracker/design/app_theme.dart';
import 'package:invest_tracker/design/equal_height_row.dart';
import 'package:invest_tracker/design/fields.dart';
import 'package:invest_tracker/design/matched_fields.dart';
import 'package:invest_tracker/design/surfaces.dart';
import 'package:invest_tracker/design/motion.dart';
import 'package:invest_tracker/services/appearance_service.dart';
import 'package:invest_tracker/widgets/month_calendar.dart';
import 'package:invest_tracker/widgets/selected_security_card.dart';

Widget frame(Widget child, double width, double scale) => MaterialApp(
      theme: AppTheme.build(Colors.blue, Brightness.dark),
      home: Scaffold(
          body: Center(
              child: MediaQuery(
        data: MediaQueryData(textScaler: TextScaler.linear(scale)),
        child: SizedBox(
            width: width - 40, child: SingleChildScrollView(child: child)),
      ))),
    );

void sameHeight(WidgetTester tester, Finder a, Finder b,
    {bool sameWidth = true}) {
  final x = tester.getRect(a);
  final y = tester.getRect(b);
  expect(x.top, closeTo(y.top, 0.1));
  expect(x.bottom, closeTo(y.bottom, 0.1));
  if (sameWidth) expect(x.width, closeTo(y.width, 0.1));
}

Finder border(Finder field) => find
    .descendant(
      of: field,
      matching: find.byWidgetPredicate(
          (w) => w.runtimeType.toString() == '_BorderContainer'),
    )
    .first;

void main() {
  testWidgets(
      'measured peers grow without clipping, adapt to text and remain tappable',
      (tester) async {
    var taps = 0;
    Widget card(String id, String label) => GestureDetector(
          onTap: () => taps++,
          child: Container(
            key: ValueKey(id),
            color: Colors.blue,
            padding: const EdgeInsets.all(8),
            child: LayoutBuilder(builder: (context, _) => Text(label)),
          ),
        );
    double? small;
    for (final width in [360.0, 390.0]) {
      for (final scale in [1.0, 1.5, 2.0]) {
        await tester.pumpWidget(frame(
            EqualHeightRow(children: [
              card('short', 'Кратко'),
              card('long',
                  'Очень длинная подпись для проверки полного переноса текста и высоты'),
            ]),
            width,
            scale));
        expect(tester.takeException(), isNull);
        final a = find.byKey(const ValueKey('short'));
        final b = find.byKey(const ValueKey('long'));
        sameHeight(tester, a, b);
        final h = tester.getSize(a).height;
        if (scale == 1) small = h;
        if (scale == 2) expect(h, greaterThan(small!));
        await tester.tapAt(tester.getRect(a).bottomCenter.translate(0, -2));
      }
    }
    expect(taps, 6);
  });

  testWidgets(
      'real cash statistics and wrapped action buttons use one visual height',
      (tester) async {
    for (final width in [360.0, 390.0]) {
      for (final scale in [1.0, 1.5, 2.0]) {
        final row = EqualHeightRow(children: [
          StatTile(
              key: const ValueKey('cash1'),
              label: 'Вложено своих',
              icon: Icons.wallet,
              value: 1000,
              formatter: (v) => '1 000 ₽',
              compact: true),
          StatTile(
              key: const ValueKey('cash2'),
              label: 'Свободные деньги',
              icon: Icons.savings,
              value: 999999999.0,
              formatter: (v) => '999 999 999 ₽',
              compact: true),
        ]);
        await tester.pumpWidget(frame(row, width, scale));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        sameHeight(tester, find.byKey(const ValueKey('cash1')),
            find.byKey(const ValueKey('cash2')));
        await tester.pumpWidget(frame(
            EqualHeightRow(children: [
              GradientButton(
                  key: const ValueKey('b1'),
                  label: 'Пришло',
                  maxLines: 3,
                  onPressed: () {}),
              GradientButton(
                  key: const ValueKey('b2'),
                  label: 'Другая сумма',
                  secondary: true,
                  maxLines: 3,
                  onPressed: () {}),
            ]),
            width,
            scale));
        expect(tester.takeException(), isNull);
        sameHeight(tester, find.byKey(const ValueKey('b1')),
            find.byKey(const ValueKey('b2')));
      }
    }
  });

  testWidgets(
      'date and commission have matching actual borders, focus and editing',
      (tester) async {
    final ctrl = TextEditingController(text: '12345.67');
    String? edited;
    for (final width in [360.0, 390.0]) {
      for (final scale in [1.0, 1.5, 2.0]) {
        await tester.pumpWidget(frame(
            EqualHeightRow(gap: 10, flexes: const [
              3,
              2
            ], children: [
              AppDateField(
                  key: const ValueKey('date'),
                  value: DateTime(2026, 12, 28),
                  label: 'Дата',
                  onPicked: (_) {}),
              MatchedTextField(
                  key: const ValueKey('fee'),
                  controller: ctrl,
                  label: 'Комиссия',
                  number: true,
                  onChanged: (v) => edited = v),
            ]),
            width,
            scale));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        sameHeight(tester, find.byKey(const ValueKey('date')),
            border(find.byKey(const ValueKey('fee'))),
            sameWidth: false);
        await tester.tap(find.byType(TextField));
        await tester.enterText(find.byType(TextField), '50');
        await tester.pumpAndSettle();
        expect(edited, '50');
        sameHeight(tester, find.byKey(const ValueKey('date')),
            border(find.byKey(const ValueKey('fee'))),
            sameWidth: false);
        expect(tester.takeException(), isNull);
      }
    }
    await tester.pumpWidget(const SizedBox.shrink());
    ctrl.dispose();
  });

  testWidgets('income and trade currency dropdown keeps border and selection',
      (tester) async {
    String currency = 'RUB';
    for (final width in [360.0, 390.0]) {
      for (final scale in [1.0, 1.5, 2.0]) {
        await tester.pumpWidget(frame(
            StatefulBuilder(
                builder: (context, setState) =>
                    EqualHeightRow(gap: 10, flexes: const [
                      3,
                      2
                    ], children: [
                      AppDateField(
                          key: const ValueKey('date'),
                          value: DateTime(2026, 12, 28),
                          label: 'Дата поступления',
                          onPicked: (_) {}),
                      MatchedDropdown<String>(
                          key: const ValueKey('currency'),
                          value: currency,
                          label: 'Валюта',
                          items: [
                            for (final v in ['RUB', 'USD', 'EUR', 'CNY'])
                              DropdownMenuItem(value: v, child: Text(v))
                          ],
                          onChanged: (v) => setState(() => currency = v!)),
                    ])),
            width,
            scale));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        sameHeight(tester, find.byKey(const ValueKey('date')),
            border(find.byKey(const ValueKey('currency'))),
            sameWidth: false);
      }
    }
    await tester.tap(find.byType(DropdownButton<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('USD').last);
    await tester.pumpAndSettle();
    expect(currency, 'USD');
    expect(tester.takeException(), isNull);
  });

  testWidgets('lot field and price borders match while lot controls still work',
      (tester) async {
    final qty = TextEditingController(text: '1'),
        price = TextEditingController(text: '85000.25');
    int changed = 0;
    for (final width in [360.0, 390.0]) {
      for (final scale in [1.0, 1.5, 2.0]) {
        await tester.pumpWidget(frame(
            LotPriceFields(
              lots: LotStepper(
                  key: const ValueKey('lots'),
                  controller: qty,
                  lotSize: 10,
                  showLabel: false,
                  onChanged: () => changed++),
              price: MatchedTextField(
                  key: const ValueKey('price'),
                  controller: price,
                  label: 'Цена за бумагу',
                  number: true),
            ),
            width,
            scale));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        sameHeight(tester, find.byKey(const ValueKey('lots')),
            border(find.byKey(const ValueKey('price'))),
            sameWidth: false);
        await tester.tap(find.byIcon(Icons.add_rounded));
        await tester.pumpAndSettle();
      }
    }
    expect(changed, 6);
    expect(qty.text, '7');
    expect(price.text, '85000.25');
    await tester.pumpWidget(const SizedBox.shrink());
    qty.dispose();
    price.dispose();
  });

  late Directory dir;
  setUpAll(() async {
    dir = await Directory.systemTemp.createTemp('equal_calendar_');
    Hive.init(dir.path);
    await AppearanceService.init();
  });
  tearDownAll(() async {
    await Hive.close();
    await dir.delete(recursive: true);
  });

  testWidgets(
      'calendar cells remain equal when selecting and displaying big amounts',
      (tester) async {
    final months = [
      CalendarMonth(
          month: DateTime(2026, 12),
          value: 5,
          main: '5 ₽',
          captions: const [('одна выплата', null)]),
      CalendarMonth(
          month: DateTime(2027, 1),
          value: 1000000000,
          main: '1 000 000 000 ₽',
          captions: const [('Очень длинная подпись', null)],
          forecast: true,
          onlyForecast: true),
      CalendarMonth(month: DateTime(2027, 2), value: 2000, main: '2 000 ₽'),
      CalendarMonth(month: DateTime(2027, 3), value: 5000, main: '5 000 ₽'),
    ];
    for (final style in PayoutCalendarStyle.values) {
      await tester.runAsync(() => AppearanceService.setPayoutCalendar(style));
      for (final width in [360.0, 390.0]) {
        for (final scale in [1.0, 1.5, 2.0]) {
          await tester
              .pumpWidget(frame(MonthCalendar(months: months), width, scale));
          await tester.pumpAndSettle();
          final row = find.byType(EqualHeightRow).first;
          final peers =
              find.descendant(of: row, matching: find.byType(Pressable));
          final a = peers.at(0), b = peers.at(1);
          sameHeight(tester, a, b);
          final old = tester.getSize(a).height;
          await tester.tap(a);
          await tester.pumpAndSettle();
          sameHeight(tester, a, b);
          expect(tester.getSize(a).height, closeTo(old, 0.1));
          expect(tester.takeException(), isNull);
        }
      }
    }
  });
}
