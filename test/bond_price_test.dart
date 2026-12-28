import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:invest_tracker/services/currency_service.dart';
import 'package:invest_tracker/services/moex_service.dart';
import 'package:invest_tracker/services/online_price_service.dart';

void main() {
  final today = DateTime(2026, 12, 28);
  late Directory temp;
  setUpAll(() async {
    temp = await Directory.systemTemp.createTemp('invest_fx_test');
    Hive.init(temp.path);
    await CurrencyService.init();
    for (final entry in {'USD': 82.0, 'CNY': 12.0, 'EUR': 100.0}.entries) {
      await CurrencyService.setRateAt(entry.key, DateTime.now(), entry.value);
    }
  });
  tearDownAll(() async {
    await Hive.close();
    await temp.delete(recursive: true);
  });
  const gas = {
    'FACEVALUE': 1000,
    'FACEUNIT': 'USD',
    'CURRENCYID': 'SUR',
    'COUPONVALUE': 17.5,
    'NEXTCOUPON': '2027-01-14',
    'COUPONPERIOD': 184
  };
  test('ГазКЗ-31Д: 76,3% от 1000 USD плюс НКД в рублях ровно один раз', () {
    final p =
        MoexService.priceBond({...gas, 'ACCRUEDINT': 1314}, 76.3, now: today)!;
    expect(p.cleanRub, closeTo(62566, .001));
    expect(p.totalRub, closeTo(63880, .001));
    expect(p.estimated, false);
  });
  test('Юани: одинаковая стоимость при разных валютах расчётов', () {
    for (final unit in ['CNY', 'RUB']) {
      final p = MoexService.priceBond({
        'FACEVALUE': 1000,
        'FACEUNIT': 'CNY',
        'CURRENCYID': unit,
        'ACCRUEDINT': unit == 'CNY' ? 3 : 36
      }, 97, now: today)!;
      expect(p.totalRub, 11676);
    }
  });
  test('Нулевой НКД биржи приоритетнее оценки', () {
    expect(
        MoexService.priceBond({...gas, 'ACCRUEDINT': 0}, 76.3, now: today)!
            .accruedRub,
        0);
  });
  test('Оценка на дату расчётов, половина 184-дневного периода', () {
    final p = MoexService.priceBond({...gas, 'SETTLEDATE': '2026-10-14'}, 76.3,
        now: today)!;
    expect(p.accruedRub, closeTo(8.75 * 82, .001));
    expect(p.estimated, true);
  });
  test('Дисконтная облигация в рублях', () {
    final p = MoexService.priceBond(
        {'FACEVALUE': 1000, 'FACEUNIT': 'SUR', 'COUPONPERCENT': 0}, 57.67,
        now: today)!;
    expect(p.totalRub, closeTo(576.7, .001));
  });
  test('Нет данных о купоне — не подставлять вымышленную сумму', () {
    final p = MoexService.priceBond({'FACEVALUE': 100, 'FACEUNIT': 'EUR'}, 90,
        now: today)!;
    expect(p.totalRub, 9000);
    expect(p.accruedRub, isNull);
    expect(
        MoexService.priceBond({'FACEVALUE': 100, 'FACEUNIT': 'XYZ'}, 90,
            now: today),
        isNull);
  });
  test('Обновление курса в приложении меняет цену, номинал сохраняется',
      () async {
    await CurrencyService.setRateAt('USD', DateTime.now(), 90);
    final p =
        MoexService.priceBond({...gas, 'ACCRUEDINT': 100}, 76.3, now: today)!;
    expect(p.totalRub, closeTo(68770, .001));
    expect(gas['FACEVALUE'], 1000);
    await CurrencyService.setRateAt('USD', DateTime.now(), 82);
  });
  test('Старый кэш без конвертации не использовать', () {
    expect(
        OnlinePrice.fromJson(
            {'p': 763, 't': today.toIso8601String(), 'b': 'TQOD'}),
        isNull);
  });
}
