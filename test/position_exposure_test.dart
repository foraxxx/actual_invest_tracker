import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:invest_tracker/models/purchase.dart';
import 'package:invest_tracker/services/moex_service.dart';
import 'package:invest_tracker/services/online_price_service.dart';
import 'package:invest_tracker/services/position_exposure.dart';

void main() {
  PositionExposure bond(String? face, {String? cached, String trade = 'RUB'}) =>
      PositionExposure.resolve(type: AssetType.bond, ticker: 'RU000A105JT4',
        faceUnit: face, cachedFaceUnit: cached, tradeCurrency: trade, quoteCurrency: 'RUB');

  test('section and currency follow the face, not the transaction or settlement', () {
    for (final fx in ['USD', 'CNY']) {
      final result = bond(fx);
      expect(result.section, HoldingSection.foreignBond);
      expect(result.section.type, AssetType.bond);
      expect(result.currency, fx);
    }
    expect(bond('SUR', trade: 'USD').currency, 'RUB');
    expect(bond('SUR', trade: 'USD').section.name, 'bond');
    expect(bond('USD').section.name, isNot(bond('RUB').section.name));
    expect(bond(null, trade: 'USD').section, HoldingSection.bond);
    expect(bond(null, trade: 'USD').currency, PositionExposure.unknown);
    expect(bond('', cached: 'cny').currency, 'CNY');
    expect(bond('USD', cached: 'CNY').currency, 'USD');
  });

  test('currency instruments use the base and securities prefer the quote currency', () {
    for (final ticker in ['USDRUB', 'EURRUB', 'CNYRUB', 'CNYRUB_TOM', 'EUR_RUB__TOM', 'USD000UTSTOM']) {
      final e = PositionExposure.resolve(type: AssetType.currency, ticker: ticker, tradeCurrency: 'RUB');
      expect(e.currency, ticker.substring(0, 3));
      expect(e.section, HoldingSection.currency);
    }
    expect(PositionExposure.resolve(type: AssetType.currency, ticker:'NOT-A-PAIR', tradeCurrency:'RUB').currency,
      PositionExposure.unknown);
    expect(PositionExposure.resolve(type: AssetType.etf, ticker: 'F', quoteCurrency: 'SUR',
      tradeCurrency: 'USD').currency, 'RUB');
    expect(PositionExposure.resolve(type: AssetType.stock, ticker: 'S', tradeCurrency: 'USD').currency, 'USD');
  });

  test('allocation sums existing ruble values exactly once, including unknown', () {
    final values = {'issue': 64753.0, 'ruble': 1100.0, 'usd': 122.0, 'unknown': 500.0};
    final sums = PositionExposure.totals(values, {'issue': bond('USD'), 'ruble': bond('RUB'),
      'usd': PositionExposure.resolve(type: AssetType.currency, ticker: 'USDRUB', tradeCurrency:'RUB')});
    expect(sums, {'USD': 64875.0, 'RUB': 1100.0, PositionExposure.unknown: 500.0});
    expect(sums.values.reduce((a,b) => a+b), values.values.reduce((a,b) => a+b));
  });

  test('legacy price has no face; new face survives missing feed data and an offline reopen', () async {
    final tmp = await Directory.systemTemp.createTemp('invest-tracker-exposure-');
    try {
      Hive.init(tmp.path);
      await OnlinePriceService.init();
      final old = OnlinePrice.fromJson({'rubWithAccrued':true, 'p':64753.0, 't':'2026-12-28', 'b':'TQOD'});
      expect(old, isNotNull);
      expect(old!.bondFaceUnit, isNull);
      const ticker = 'RU000A105JT4';
      MoexQuote quote(String face) => MoexQuote(ticker:ticker, shortName:ticker, market:'bonds',
        board:'TQOD', price:64753, fetchedAt:DateTime.utc(2026,12,28), sourceField:'LAST',
        faceUnit:face, tradingCurrency:'SUR');
      for (final face in ['USD', '']) {
        await OnlinePriceService.saveAll({ticker:quote(face)});
      }
      await Hive.close();
      await OnlinePriceService.init();
      final persisted = OnlinePriceService.get(ticker)!;
      expect(persisted.tradingCurrency, 'SUR');
      expect(bond(null, cached:persisted.bondFaceUnit).section, HoldingSection.foreignBond);
      expect(bond(null, cached:persisted.bondFaceUnit).currency, 'USD');
      expect(persisted.price, 64753);
    } finally {
      await Hive.close();
      await tmp.delete(recursive:true);
    }
  });
}
