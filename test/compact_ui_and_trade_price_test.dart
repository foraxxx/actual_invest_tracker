import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:invest_tracker/design/format.dart';
import 'package:invest_tracker/design/surfaces.dart';
import 'package:invest_tracker/design/trade_price_input.dart';
import 'package:invest_tracker/models/purchase.dart';

void main() {
  test('Expected payout uses the established price format without rounding tiny coupons to zero', () {
    expect(Fmt.payoutPerUnit(1449.9188, isBond: true), '1 450 ₽');
    expect(Fmt.payoutPerUnit(.0296, isBond: true), '0,0296 ₽');
    expect(Fmt.payoutPerUnit(.0296, isBond: false), '0,0296 ₽');
    expect(Fmt.payoutPerUnit(535.25, isBond: false), '535,25 ₽');
  });

  test('Suggested bond price is rounded in the field but exact in calculations until edited', () {
    final input = TradePriceInput();
    final displayed = input.fill(64612.8845, type: AssetType.bond);
    expect(displayed, '64613');
    expect(input.read(displayed), 64612.8845);
    expect(input.read(displayed)! * 2, closeTo(129225.769, 1e-8));
    // A real edit, even to the same rounded number, must be respected.
    input.userEdited();
    expect(input.read(displayed), 64613);
    expect(input.read('64612,1234567'), 64612.1234567);
  });

  test('Normal-price and small-price formats preserve precise automatic values', () {
    final input = TradePriceInput();
    expect(input.fill(123.456, type: AssetType.stock), '123.46');
    expect(input.read('123.46'), 123.456);
    expect(input.read('123.44'), 123.44);
    expect(input.fill(.0296, type: AssetType.bond), '0.0296');
    expect(input.read('0.0296'), .0296);
    expect(input.fill(.123456, type: AssetType.stock), '0.12346');
    expect(input.read('0.12346'), .123456);
  });

  test('Overdue heading uses quantity and correct Russian endings', () {
    expect(Fmt.paperQuantity(30), '30 бумаг');
    expect(Fmt.paperQuantity(1), '1 бумага');
    expect(Fmt.paperQuantity(2), '2 бумаги');
    expect(Fmt.paperQuantity(11), '11 бумаг');
    expect(Fmt.paperQuantity(21), '21 бумага');
    expect(Fmt.paperQuantity(1.5), '1.50 бумаги');
  });

  testWidgets('three allocation filters stay in one line and remain tappable on a narrow screen',
      (tester) async {
    const labels = ['По бумагам', 'По секторам', 'По валютам'];
    String? tapped;
    await tester.pumpWidget(MaterialApp(home: Scaffold(
      body: Center(child: SizedBox(width: 240, child: PillTabs<String>(
        values: labels,
        selected: labels.first,
        labelOf: (v) => v,
        scrollable: false,
        singleLine: true,
        onChanged: (v) => tapped = v,
      ))),
    )));
    expect(tester.takeException(), isNull);
    final first = tester.getCenter(find.text(labels.first));
    final second = tester.getCenter(find.text(labels[1]));
    final third = tester.getCenter(find.text(labels[2]));
    expect(second.dy, closeTo(first.dy, 1.0));
    expect(third.dy, closeTo(first.dy, 1.0));
    expect(second.dx, greaterThan(first.dx));
    expect(third.dx, greaterThan(second.dx));
    await tester.tap(find.text(labels[2]));
    await tester.pumpAndSettle();
    expect(tapped, labels[2]);
    expect(tester.takeException(), isNull);
  });
}
