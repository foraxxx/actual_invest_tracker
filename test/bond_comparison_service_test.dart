import 'package:flutter_test/flutter_test.dart';
import 'package:invest_tracker/services/bond_comparison_service.dart';
import 'package:invest_tracker/services/bond_price.dart';
import 'package:invest_tracker/services/moex_service.dart';
import 'package:invest_tracker/services/online_price_service.dart';
import 'package:invest_tracker/services/payout_forecast_service.dart';

final today = DateTime.utc(2027, 1, 1, 10);
final maturity = DateTime(2027, 4, 1);
final fetchedAt = DateTime.utc(2027, 1, 1, 9);
const ticker = 'RU000TESTCOMPARE';

MoexQuote quote({
  BondPrice? bond = const BondPrice(62000, 1200, false),
  double price = 63200,
  String source = 'LAST',
  DateTime? matDate,
  bool noMaturity = false,
  int? period = 30,
  double? faceValue = 1000,
  String faceUnit = 'USD',
}) =>
    MoexQuote(
      ticker: ticker,
      shortName: 'Demo',
      price: price,
      bondPrice: bond,
      sourceField: source,
      board: 'TQCB',
      market: 'bonds',
      fetchedAt: fetchedAt,
      faceValue: faceValue,
      faceUnit: faceUnit,
      tradingCurrency: 'RUB',
      matDate: noMaturity ? null : matDate ?? maturity,
      couponPeriodDays: period,
    );

MoexPayout coupon(
  DateTime date,
  double amount,
  String currency, {
  bool amountKnown = true,
  bool currencyKnown = true,
  bool dateKnown = true,
  bool complete = true,
  String kind = 'Купон',
}) =>
    MoexPayout(
      date: date,
      amount: amount,
      currency: currency,
      kind: kind,
      dateKnown: dateKnown,
      amountKnown: amountKnown,
      currencyKnown: currencyKnown,
      scheduleSourceComplete: complete,
    );

List<MoexPayout> completeSchedule() => [
      coupon(DateTime(2026, 12, 1), 777, 'USD'),
      coupon(DateTime(2027, 1, 1, 23), 999, 'USD'),
      coupon(DateTime(2027, 2, 1), 12, 'USD'),
      coupon(DateTime(2027, 3, 1), 20, 'CNY'),
      coupon(maturity, 100, 'SUR'),
      coupon(maturity, 100, 'RUR'), // normalised exact duplicate
      coupon(maturity, 1000, 'USD', kind: 'Погашение номинала'),
      coupon(DateTime(2027, 5, 1), 333, 'USD'),
    ];

BondComparisonData compare(
  List<MoexPayout> rows, {
  MoexQuote? q,
  OnlinePrice? cached,
  DateTime? now,
}) =>
    BondComparisonService.compare(
      q ?? quote(),
      rows,
      cachedPrice: cached,
      now: now ?? today,
    );

void main() {
  test('frequency uses reported regular period, not count of future coupons',
      () {
    for (final entry
        in {365: 1, 182: 2, 122: 3, 91: 4, 61: 6, 30: 12}.entries) {
      final q = quote(period: entry.key, matDate: DateTime(2028, 1, 1));
      expect(BondComparisonService.annualCouponFrequency(q, [], now: today),
          entry.value);
    }
    // One remaining date is not "once a year".
    expect(
        BondComparisonService.annualCouponFrequency(
            quote(period: 182), [coupon(maturity, 34, 'USD')],
            now: today),
        2);
    expect(
        BondComparisonService.annualCouponFrequency(quote(period: 100), [],
            now: today),
        isNull);
    expect(
        BondComparisonService.annualCouponFrequency(quote(period: 28), [],
            now: today),
        isNull);
    expect(
        BondComparisonService.annualCouponFrequency(quote(period: 0), [],
            now: today),
        isNull);
    expect(
        BondComparisonService.annualCouponFrequency(quote(period: null), [],
            now: today),
        isNull);
  });

  test(
      'frequency from a complete calendar schedule, including unknown amounts, no guessed irregular periods',
      () {
    final q = quote(period: null, matDate: DateTime(2027, 5, 31));
    final dates = [
      coupon(DateTime(2027, 2, 28), 0, 'RUB', amountKnown: false),
      coupon(DateTime(2027, 3, 31), 10, 'RUB'),
      coupon(DateTime(2027, 3, 31), 10, 'RUB'), // duplicate same date
      coupon(DateTime(2027, 4, 30), 10, 'RUB'),
      coupon(DateTime(2027, 5, 31), 10, 'RUB'),
      coupon(DateTime(2027, 5, 31), 1000, 'USD', kind: 'Погашение номинала'),
    ];
    expect(
        BondComparisonService.annualCouponFrequency(q, dates, now: today), 12);
    expect(
        BondComparisonService.annualCouponFrequency(q, dates.take(2),
            now: today),
        isNull);
    expect(
        BondComparisonService.annualCouponFrequency(
            q,
            [
              dates.first,
              dates[1],
              dates.last,
              coupon(DateTime(2027, 5, 31), 1, 'RUB')
            ],
            now: today),
        isNull);
    expect(
        BondComparisonService.annualCouponFrequency(q,
            [...dates, coupon(DateTime(2027, 2, 1), 0, 'RUB', complete: false)],
            now: today),
        isNull);
    final irregular = [
      coupon(DateTime(2027, 2, 1), 12, 'RUB'),
      coupon(DateTime(2027, 2, 10), 12, 'RUB'),
      coupon(DateTime(2027, 4, 1), 12, 'RUB')
    ];
    expect(
        BondComparisonService.annualCouponFrequency(
            quote(period: 30), irregular,
            now: today),
        isNull);
    expect(
        BondComparisonService.annualCouponFrequency(
            quote(period: null), irregular,
            now: today),
        isNull);
    expect(
        BondComparisonService.annualCouponFrequency(quote(period: 30), [],
            now: DateTime.utc(2027, 5, 1)),
        isNull);
  });

  test('nominal and dirty price independent from coupon currency', () {
    final r = compare(completeSchedule());
    expect(r.nominal, 1000);
    expect(r.nominalCurrency, 'USD');
    expect(r.priceRub, 63200);
    expect(r.priceEstimated, isFalse);
    expect(r.priceFetchedAt, fetchedAt);
    expect(r.nextCoupon!.amount, 12);
    expect(r.nextCoupon!.currency, 'USD');
    expect(r.nextCoupon!.date, DateTime.utc(2027, 2, 1));
    expect(r.futureCouponTotals, {'USD': 12, 'CNY': 20, 'RUB': 100});
    expect(r.knownCouponSubtotal, r.futureCouponTotals);
    expect(r.completenessReason, isNull);
  });

  test('coupon schedule parser preserves actual zero vs absent values', () {
    final page = MoexService.parseBondPayoutRows([
      {'coupondate': '2027-02-01', 'value': null, 'faceunit': null},
      {'coupondate': '2027-03-01', 'value': 0, 'faceunit': 'SUR'},
      {'coupondate': '2027-04-01', 'value': 'NaN', 'faceunit': 'USD'},
      {'coupondate': 'invalid', 'value': 12, 'faceunit': 'USD'},
    ], []);
    expect(page.couponDatesKnown, isFalse);
    expect(page.rows, hasLength(3));
    expect(page.rows.first.amount, 0); // unchanged old forecast interface
    expect(page.rows.first.currency, 'RUB');
    expect(page.rows.first.amountKnown, isFalse);
    expect(page.rows.first.currencyKnown, isFalse);
    expect(page.rows[1].amountKnown, isTrue);
    expect(page.rows[1].currencyKnown, isTrue);
    expect(page.rows[2].amountKnown, isFalse);
    expect(page.rows.every((p) => !p.scheduleSourceComplete), isTrue);
    final r = compare(page.rows);
    expect(r.nextCoupon, isNull);
    expect(r.futureCouponTotals, isNull);
    expect(r.knownCouponSubtotal, {'RUB': 0});
  });

  test('earliest unknown coupon is not replaced by a later known coupon', () {
    final r = compare([
      coupon(DateTime(2027, 2, 1), 0, 'RUB',
          amountKnown: false, currencyKnown: false),
      coupon(DateTime(2027, 3, 1), 10, 'USD'),
      coupon(maturity, 15, 'USD'),
    ]);
    expect(r.nextCoupon!.date, DateTime.utc(2027, 2, 1));
    expect(r.nextCoupon!.amount, isNull);
    expect(r.nextCoupon!.currency, isNull);
    expect(r.futureCouponTotals, isNull);
    expect(r.knownCouponSubtotal, {'USD': 25});
  });

  test('explicit zero coupon is a known value', () {
    final r = compare([
      coupon(DateTime(2027, 2, 1), 0, 'USD'),
      coupon(DateTime(2027, 3, 1), 0, 'USD'),
      coupon(maturity, 0, 'USD'),
    ]);
    expect(r.nextCoupon!.amount, 0);
    expect(r.futureCouponTotals, {'USD': 0});
  });

  test('same-date conflicts never double count or choose arbitrary amount', () {
    final r = compare([
      coupon(DateTime(2027, 2, 1), 11, 'USD'),
      coupon(DateTime(2027, 2, 1), 12, 'USD'),
      coupon(DateTime(2027, 3, 1), 20, 'CNY'),
      coupon(maturity, 100, 'RUB'),
    ]);
    expect(r.nextCoupon!.conflict, isTrue);
    expect(r.nextCoupon!.amount, isNull);
    expect(r.futureCouponTotals, isNull);
    expect(r.knownCouponSubtotal, {'CNY': 20, 'RUB': 100});
  });

  test('same-date inconsistent currency is conflict, not a mixed sum', () {
    final r = compare([
      coupon(DateTime(2027, 2, 1), 12, 'USD'),
      coupon(DateTime(2027, 2, 1), 12, 'RUB'),
      coupon(DateTime(2027, 3, 1), 20, 'CNY'),
      coupon(maturity, 100, 'RUB'),
    ]);
    expect(r.nextCoupon!.conflict, isTrue);
    expect(r.nextCoupon!.currency, isNull);
    expect(r.futureCouponTotals, isNull);
  });

  test('final maturity, first and interior interval coverage are required', () {
    expect(
        compare([
          coupon(DateTime(2027, 2, 1), 12, 'USD'),
          coupon(DateTime(2027, 3, 1), 12, 'USD'),
          coupon(maturity, 1000, 'USD', kind: 'Погашение номинала'),
        ]).futureCouponTotals,
        isNull);
    expect(
        compare([
          coupon(DateTime(2027, 3, 1), 12, 'USD'),
          coupon(maturity, 12, 'USD'),
        ]).futureCouponTotals,
        isNull);
    expect(
        compare([
          coupon(DateTime(2027, 2, 1), 12, 'USD'),
          coupon(maturity, 12, 'USD'),
        ]).futureCouponTotals,
        isNull);
    expect(
        compare(completeSchedule(), q: quote(noMaturity: true))
            .futureCouponTotals,
        isNull);
    expect(compare([]).futureCouponTotals, isNull);
  });

  test('truncated source or undated coupon invalidates total', () {
    final rows = completeSchedule();
    final r = compare([
      ...rows,
      coupon(DateTime(2026, 1, 1), 0, 'USD', complete: false),
    ]);
    expect(r.futureCouponTotals, isNull);
    expect(r.knownCouponSubtotal, {'USD': 12, 'CNY': 20, 'RUB': 100});
    expect(
        compare([
          ...rows,
          coupon(DateTime(2099), 10, 'USD', dateKnown: false),
        ]).futureCouponTotals,
        isNull);
  });

  test('Moscow day excludes coupons on today even when UTC still yesterday',
      () {
    final result =
        compare(completeSchedule(), now: DateTime.utc(2026, 12, 31, 22, 30));
    expect(result.nextCoupon!.date, DateTime.utc(2027, 2, 1));
    expect(result.futureCouponTotals, {'USD': 12, 'CNY': 20, 'RUB': 100});
  });

  test('matured bond has empty future interval, not an invented RUB sum', () {
    final result = compare([], q: quote(matDate: DateTime(2026, 12, 31)));
    expect(result.nextCoupon, isNull);
    expect(result.futureCouponTotals, isEmpty);
    expect(result.completenessReason, isNull);
  });

  test('dirty price: estimate flagged; missing accrued never uses clean price',
      () {
    final estimated = compare([],
        q: quote(
          bond: const BondPrice(62000, 1150, true),
          price: 63150,
        ));
    expect(estimated.priceRub, 63150);
    expect(estimated.priceEstimated, isTrue);
    expect(
        compare([],
            q: quote(
              bond: const BondPrice(62000, null, false),
              price: 62000,
            )).priceRub,
        isNull);
    expect(
        compare([],
            q: quote(
              bond: const BondPrice(62000, 0, false),
              price: 62000,
            )).priceRub,
        62000);
  });

  test('cached quote requires exact same price, timestamp, board and known NKD',
      () {
    OnlinePrice cache(
            {double? accrued = 1200,
            double price = 63200,
            DateTime? at,
            String board = 'TQCB'}) =>
        OnlinePrice(
          price: price,
          fetchedAt: at ?? fetchedAt,
          shortName: 'Demo',
          board: board,
          accruedRubPerUnit: accrued,
          bondFaceUnit: 'USD',
        );
    final q = quote(bond: null, source: 'cache', faceValue: null, faceUnit: '');
    expect(compare([], q: q, cached: cache()).priceRub, 63200);
    expect(compare([], q: q, cached: cache()).priceFromCache, isTrue);
    expect(compare([], q: q, cached: cache()).nominal, isNull);
    expect(compare([], q: q, cached: cache(accrued: null)).priceRub, isNull);
    expect(compare([], q: q, cached: cache(accrued: -1)).priceRub, isNull);
    expect(compare([], q: q, cached: cache(accrued: 100000)).priceRub, isNull);
    expect(compare([], q: q, cached: cache(price: 63000)).priceRub, isNull);
    expect(compare([], q: q, cached: cache(board: 'TQOB')).priceRub, isNull);
    expect(compare([], q: q, cached: cache(at: DateTime.utc(2026))).priceRub,
        isNull);
    expect(compare([], q: quote(bond: null), cached: cache()).priceRub, isNull);
  });

  test('raw comparison reply stays unknown while legacy forecast retains data',
      () async {
    PayoutForecastService.clear();
    addTearDown(PayoutForecastService.clear);
    await PayoutForecastService.bondSchedule(ticker,
        force: true, fetch: (_) async => completeSchedule());
    final raw = await PayoutForecastService.bondComparisonSchedule(ticker,
        force: true,
        fetch: (_) async => [
              coupon(DateTime(2027, 2, 1), 0, 'RUB',
                  amountKnown: false, currencyKnown: false),
            ]);
    expect(raw, hasLength(1));
    expect(compare(raw).nextCoupon!.amount, isNull);
    expect(PayoutForecastService.cachedBondComparisonSchedule(ticker), raw);
    expect(PayoutForecastService.payoutsFor(ticker), hasLength(8));
    final empty = await PayoutForecastService.bondComparisonSchedule(ticker,
        force: true, fetch: (_) async => []);
    expect(empty, isEmpty);
    expect(PayoutForecastService.cachedBondComparisonSchedule(ticker), isEmpty);
    expect(PayoutForecastService.payoutsFor(ticker), hasLength(8));
  });
  test('truncated/undated/missing first period cannot prove nearest coupon',
      () {
    final truncated = compare([
      ...completeSchedule(),
      coupon(DateTime(2026, 1, 1), 0, 'USD', complete: false),
    ]);
    expect(truncated.nextCoupon, isNull);
    final unknown = compare([
      ...completeSchedule(),
      coupon(DateTime(2099), 10, 'USD', dateKnown: false),
    ]);
    expect(unknown.nextCoupon, isNull);
    final gap = compare([
      coupon(DateTime(2027, 3, 1), 12, 'USD'),
      coupon(maturity, 12, 'USD'),
    ]);
    expect(gap.nextCoupon, isNull);
    final interiorGap = compare([
      coupon(DateTime(2027, 2, 1), 12, 'USD'),
      coupon(maturity, 12, 'USD'),
    ]);
    expect(interiorGap.nextCoupon!.date, DateTime.utc(2027, 2, 1));
  });

  test(
      'comparison reports throttled failed refresh; old schedule is explicit cache',
      () async {
    PayoutForecastService.clear();
    addTearDown(PayoutForecastService.clear);
    await PayoutForecastService.bondSchedule(ticker,
        force: true, fetch: (_) async => completeSchedule());
    final error = StateError('offline');
    await expectLater(
      PayoutForecastService.bondComparisonSchedule(ticker,
          force: true, fetch: (_) async => throw error),
      throwsA(same(error)),
    );
    var hits = 0;
    await expectLater(
      PayoutForecastService.bondComparisonSchedule(ticker, fetch: (_) async {
        hits++;
        return [];
      }),
      throwsA(same(error)),
    );
    expect(hits, 0);
    expect(PayoutForecastService.cachedBondComparisonSchedule(ticker),
        hasLength(8));
    // Legacy forecast still uses the old cache as before.
    expect(await PayoutForecastService.bondSchedule(ticker), hasLength(8));
    // A real successful response clears the error, even if it is empty.
    expect(
        await PayoutForecastService.bondComparisonSchedule(ticker,
            force: true, fetch: (_) async => []),
        isEmpty);
  });
}
