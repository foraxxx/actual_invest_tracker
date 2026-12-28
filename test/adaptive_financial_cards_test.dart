import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:invest_tracker/design/format.dart';
import 'package:invest_tracker/services/payout_yield_service.dart';
import 'package:invest_tracker/services/position_exposure.dart';
import 'package:invest_tracker/widgets/compact_holding_header.dart';
import 'package:invest_tracker/widgets/payout_yield_sheet.dart';

Widget frame(Widget child, {required double width, double scale = 1}) =>
    MaterialApp(home: Scaffold(body: Center(
      child: MediaQuery(
        data: MediaQueryData(textScaler: TextScaler.linear(scale)),
        child: SizedBox(width: width, child: child),
      ),
    )));

void main() {
  test('portfolio group labels are names without security counts', () {
    expect(HoldingSection.values.map((section) => section.title).toList(),
      ['Акции', 'Облигации', 'Фонды', 'Валюта', 'Прочее']);
  });

  testWidgets('unified bond group keeps full title in one line and profit below',
      (tester) async {
    const title = 'Облигации';
    const profit = '+6 139 ₽ · +5.4%';
    const money = '119 394 ₽';
    const arrow = Icon(Icons.expand_more_rounded, size: 22);
    const header = CompactHoldingHeader(
      title: title,
      icon: SizedBox(width: 32, height: 32, child: Icon(Icons.receipt_long_rounded)),
      subtitle: Text(profit, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700)),
      amount: Text(money, style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700)),
      trailing: arrow,
    );
    await tester.pumpWidget(frame(header, width: 300));
    expect(tester.takeException(), isNull);
    expect(find.text('Облигации · 3'), findsNothing);
    expect(find.text('Валютные облигации'), findsNothing);
    final text = tester.widget<Text>(find.text(title));
    expect(text.maxLines, 1);
    expect(text.softWrap, isFalse);
    expect(text.overflow, isNot(TextOverflow.ellipsis));
    final titleCenter = tester.getCenter(find.text(title));
    expect(tester.getCenter(find.text(profit)).dy, greaterThan(titleCenter.dy));
    expect(tester.getCenter(find.text(money)).dx, greaterThan(titleCenter.dx));
    expect(tester.getSize(find.byIcon(Icons.expand_more_rounded)).width, 22);

    const stock = CompactHoldingHeader(
      key: ValueKey('stock-header'),
      title: 'Акции',
      icon: SizedBox(width: 32, height: 32, child: Icon(Icons.show_chart_rounded)),
      subtitle: Text('+4 030 ₽ · +9.7%', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700)),
      amount: Text('45 640 ₽', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700)),
      trailing: arrow,
    );
    for (final width in [302.0, 332.0]) {
      await tester.pumpWidget(frame(Column(mainAxisSize: MainAxisSize.min, children: [stock, header]), width: width));
      expect(tester.takeException(), isNull);
      final shares = tester.widget<Text>(find.text('Акции'));
      final bonds = tester.widget<Text>(find.text(title));
      expect(shares.style!.fontSize, 15);
      expect(bonds.style!.fontSize, shares.style!.fontSize);
      expect(bonds.style!.fontWeight, shares.style!.fontWeight);
      expect(tester.getSize(find.text(title)).height, tester.getSize(find.text('Акции')).height);
      expect(tester.getSize(find.byWidget(header)).height, tester.getSize(find.byWidget(stock)).height);
    }
    // Extremely compact width and large text use the safe second amount row.
    await tester.pumpWidget(frame(header, width: 150, scale: 1.8));
    expect(tester.takeException(), isNull);
    expect(tester.getCenter(find.text(money)).dy,
        greaterThan(tester.getCenter(find.text(profit)).dy));
  });

  testWidgets('yield metrics have equal bounds, full labels and dynamic year', (tester) async {
    const summary = PayoutYieldSummary(income: 17110, cost: 137156, value: 133672,
      lastYear: 11.6, lastYearNumber: 2025, byYear: {}, rows: [], without: []);
    await tester.pumpWidget(frame(const PayoutYieldMetrics(summary: summary), width: 240, scale: 1.6));
    expect(tester.takeException(), isNull);
    expect(find.text('К цене\nпокупки'), findsOneWidget);
    expect(find.text('К текущей\nцене'), findsOneWidget);
    expect(find.text('За\n2025'), findsOneWidget);
    final cost = tester.getSize(find.byKey(const ValueKey('payout-yield-metric-cost')));
    final value = tester.getSize(find.byKey(const ValueKey('payout-yield-metric-value')));
    final year = tester.getSize(find.byKey(const ValueKey('payout-yield-metric-year')));
    expect(cost.width, closeTo(value.width, 0.1));
    expect(cost.width, closeTo(year.width, 0.1));
    expect(cost.height, closeTo(value.height, 0.1));
    expect(cost.height, closeTo(year.height, 0.1));
    expect(find.text(yieldPct(summary.lastYear!)), findsOneWidget);
  });

  testWidgets('yield position preserves both percentages and wraps amount lines without clipping',
      (tester) async {
    const row = PayoutYieldRow(ticker: 'TEST', isBond: false, income: 17110, cost: 137156, value: 133672);
    const body = PayoutYieldPositionRow(
      row: row, maxYield: 20, name: 'Очень длинное название ценной бумаги',
      avatar: SizedBox(width: 34, height: 34, child: Icon(Icons.account_balance)),
    );
    final got = 'Получено: ${Fmt.money(row.income)}';
    final invested = 'Вложено: ${Fmt.money(row.cost)}';
    await tester.pumpWidget(frame(body, width: 600));
    expect(tester.takeException(), isNull);
    expect(find.text('$got · $invested'), findsOneWidget);
    expect(find.text(yieldPct(row.toCost)), findsOneWidget);
    expect(find.text('К текущей цене: ${yieldPct(row.toValue)}'), findsOneWidget);
    final progress = tester.widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator));
    expect(progress.value, closeTo(row.toCost / 20, 1e-8));
    await tester.pumpWidget(frame(body, width: 210, scale: 1.6));
    expect(tester.takeException(), isNull);
    expect(find.text(got), findsOneWidget);
    expect(find.text(invested), findsOneWidget);
    expect(tester.getCenter(find.text(invested)).dy, greaterThan(tester.getCenter(find.text(got)).dy));
  });
}
