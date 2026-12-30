import 'dart:math' as math;

import 'cbr_fx_service.dart';
import 'moex_service.dart';
import 'online_price_service.dart';
import 'payout_forecast_service.dart';

/// Amounts are for one security, in the denomination of the exchange row.
/// Unknown is null, distinct from an explicitly reported zero coupon.
class BondComparisonCoupon {
  final DateTime date;
  final double? amount;
  final String? currency;
  final bool conflict;

  const BondComparisonCoupon({
    required this.date,
    required this.amount,
    required this.currency,
    this.conflict = false,
  });
}

/// Strict comparison data. No conversion/estimate is invented for coupons.
class BondComparisonData {
  final double? priceRub;
  final bool priceEstimated;
  final DateTime? priceFetchedAt;
  final bool priceFromCache;
  final double? nominal;
  final String? nominalCurrency;
  final DateTime? maturity;
  final BondComparisonCoupon? nextCoupon;

  /// Null means an incomplete or unknown total, never zero. A complete
  /// schedule can contain several currencies; keep each amount separately.
  final Map<String, double>? futureCouponTotals;

  /// Known non-conflicting amounts only, useful as a labelled partial subtotal
  /// when [futureCouponTotals] is null.
  final Map<String, double> knownCouponSubtotal;
  final String? completenessReason;

  const BondComparisonData({
    required this.priceRub,
    required this.priceEstimated,
    required this.priceFetchedAt,
    required this.priceFromCache,
    required this.nominal,
    required this.nominalCurrency,
    required this.maturity,
    required this.nextCoupon,
    required this.futureCouponTotals,
    required this.knownCouponSubtotal,
    required this.completenessReason,
  });
}

class BondComparisonService {
  BondComparisonService._();

  static String? currencyCode(String? raw) {
    final code = raw?.trim().toUpperCase();
    if (code == 'SUR' || code == 'RUR') return 'RUB';
    if (code == null ||
        !RegExp(r'^[A-Z]{3}$').hasMatch(code) ||
        const {'XXX', 'NAN', 'UNK'}.contains(code)) {
      return null;
    }
    return code;
  }

  /// Call only when exchange loading is enabled. Uses the same coalesced
  /// schedule request as the existing forecast but sees incomplete replies.
  static Future<BondComparisonData> load(
    MoexQuote quote, {
    OnlinePrice? cachedPrice,
    DateTime? now,
    bool force = false,
  }) async {
    final rows = await PayoutForecastService.bondComparisonSchedule(
      quote.ticker,
      force: force,
    );
    return compare(quote, rows, cachedPrice: cachedPrice, now: now);
  }

  /// ISS dates are calendar dates. Today is Moscow calendar day, regardless
  /// of device timezone and hour; today itself is not a future coupon.
  static BondComparisonData compare(
    MoexQuote quote,
    Iterable<MoexPayout> schedule, {
    OnlinePrice? cachedPrice,
    DateTime? now,
  }) {
    final today = CbrFxService.moscowDay(now);
    final maturity =
        quote.matDate == null ? null : CbrFxService.calendarDay(quote.matDate!);
    final nominal = _positive(quote.faceValue) ? quote.faceValue : null;
    final nominalCurrency =
        nominal == null ? null : currencyCode(quote.faceUnit);

    double? price;
    DateTime? priceAt;
    var estimated = false;
    var fromCache = false;
    final bond = quote.bondPrice;
    if (bond != null &&
        _positive(bond.cleanRub) &&
        _nonnegative(bond.accruedRub) &&
        _positive(bond.totalRub)) {
      price = bond.totalRub;
      priceAt = quote.fetchedAt;
      estimated = bond.estimated;
    } else if (quote.sourceField == 'cache' &&
        cachedPrice != null &&
        cachedPrice.board == quote.board &&
        cachedPrice.fetchedAt.isAtSameMomentAs(quote.fetchedAt) &&
        (cachedPrice.price - quote.price).abs() <= 1e-6 &&
        _positive(cachedPrice.price) &&
        _nonnegative(cachedPrice.accruedRubPerUnit) &&
        cachedPrice.accruedRubPerUnit! <= cachedPrice.price) {
      // The persisted accrued belongs to this exact dirty price. Never
      // attach an older known accrued to a fresh quote with missing NKD.
      price = cachedPrice.price;
      priceAt = cachedPrice.fetchedAt;
      fromCache = true;
    }

    var sourceComplete = true;
    var unknownDate = false;
    final byDate = <DateTime, Set<({double? amount, String? currency})>>{};
    for (final row in schedule) {
      if (!row.scheduleSourceComplete) sourceComplete = false;
      if (row.kind != 'Купон') continue;
      if (!row.dateKnown) {
        unknownDate = true;
        continue;
      }
      final date = CbrFxService.calendarDay(row.date);
      if (!date.isAfter(today) ||
          (maturity != null && date.isAfter(maturity))) {
        continue;
      }
      final amount =
          row.amountKnown && _nonnegative(row.amount) ? row.amount : null;
      final currency = row.currencyKnown ? currencyCode(row.currency) : null;
      byDate
          .putIfAbsent(date, () => {})
          .add((amount: amount, currency: currency));
    }
    final dates = byDate.keys.toList()..sort();
    final rows = <BondComparisonCoupon>[];
    final subtotal = <String, double>{};
    final overflowCurrencies = <String>{};
    for (final date in dates) {
      final variants = byDate[date]!;
      final conflict = variants.length != 1;
      final currencies = variants.map((v) => v.currency).toSet();
      final amount = conflict ? null : variants.single.amount;
      final currency = currencies.length == 1 ? currencies.single : null;
      final row = BondComparisonCoupon(
        date: date,
        amount: amount,
        currency: currency,
        conflict: conflict,
      );
      rows.add(row);
      if (!conflict &&
          amount != null &&
          currency != null &&
          !overflowCurrencies.contains(currency)) {
        final sum = (subtotal[currency] ?? 0) + amount;
        if (sum.isFinite) {
          subtotal[currency] = sum;
        } else {
          overflowCurrencies.add(currency);
          subtotal.remove(currency);
        }
      }
    }

    String? reason;
    if (maturity == null) {
      reason = 'Неизвестна дата погашения';
    } else if (!maturity.isAfter(today)) {
      // Comparison starts after today and ends at maturity, so the interval
      // is empty even when historical schedule metadata is missing.
      reason = null;
    } else if (!sourceComplete || unknownDate) {
      reason = 'Биржа вернула неполный график купонов';
    } else if (rows.isEmpty) {
      reason = 'Будущий график купонов недоступен';
    } else if (rows.any((p) => p.conflict)) {
      reason = 'В графике есть противоречивые выплаты на одну дату';
    } else if (rows.any((p) => p.amount == null || p.currency == null)) {
      reason = 'У будущих купонов не указана сумма или валюта';
    } else if (dates.last != maturity) {
      reason = 'График купонов не подтверждён до даты погашения';
    } else if (_hasGap(dates, today, quote.couponPeriodDays)) {
      reason = 'В графике купонов есть возможные пропуски';
    } else if (overflowCurrencies.isNotEmpty) {
      reason = 'Сумму купонов не удалось подтвердить';
    }

    // If the source is truncated/has undated rows or the first period is
    // missing, a later visible row cannot be asserted to be the very next
    // coupon. Unknown amount on a proven date is a different case.
    final nearestKnown = sourceComplete &&
        !unknownDate &&
        rows.isNotEmpty &&
        !_hasGap([dates.first], today, quote.couponPeriodDays);
    final keys = subtotal.keys.toList()..sort();
    final known = Map<String, double>.unmodifiable({
      for (final key in keys) key: subtotal[key]!,
    });
    return BondComparisonData(
      priceRub: price,
      priceEstimated: estimated,
      priceFetchedAt: priceAt,
      priceFromCache: fromCache,
      nominal: nominal,
      nominalCurrency: nominalCurrency,
      maturity: maturity,
      nextCoupon: nearestKnown ? rows.first : null,
      futureCouponTotals: reason == null ? known : null,
      knownCouponSubtotal: known,
      completenessReason: reason,
    );
  }

  /// A regular annual payment frequency, not the number of dates remaining
  /// before maturity. Prefer a reported coupon period and check it against
  /// available future dates. Without a usable period, require a consistent
  /// calendar cadence in at least three dates of a complete schedule. An
  /// ambiguous four-week/February period, irregular schedule or missing data
  /// is not rounded/clamped to an invented frequency.
  static int? annualCouponFrequency(
    MoexQuote quote,
    Iterable<MoexPayout> schedule, {
    DateTime? now,
  }) {
    final today = CbrFxService.moscowDay(now);
    final maturity =
        quote.matDate == null ? null : CbrFxService.calendarDay(quote.matDate!);
    if (maturity != null && !maturity.isAfter(today)) return null;

    var complete = true;
    final unique = <DateTime>{};
    for (final row in schedule) {
      if (!row.scheduleSourceComplete) complete = false;
      if (row.kind != 'Купон') continue;
      if (!row.dateKnown) {
        complete = false;
        continue;
      }
      final date = CbrFxService.calendarDay(row.date);
      if (date.isAfter(today) &&
          (maturity == null || !date.isAfter(maturity))) {
        unique.add(date);
      }
    }
    final dates = unique.toList()..sort();
    final gaps = [
      for (var i = 1; i < dates.length; i++)
        dates[i].difference(dates[i - 1]).inDays,
    ];

    final period = quote.couponPeriodDays;
    final reported =
        period == null || period < 30 ? null : _regularFrequency(period);
    if (reported != null) {
      // A shortened final coupon or missing intervening dates could make the
      // schedule irregular/incomplete. Avoid suggesting it is regular then.
      return gaps.every((gap) => _regularFrequency(gap) == reported)
          ? reported
          : null;
    }
    if (period != null && period > 0 && period != 28 && period != 29) {
      return null;
    }
    if (!complete || gaps.length < 2) return null;
    final frequency = _regularFrequency(gaps.first);
    if (frequency == null ||
        gaps.any((gap) => _regularFrequency(gap) != frequency) ||
        (period != null &&
            period > 0 &&
            _regularFrequency(period) != frequency)) {
      return null;
    }
    final months = 12 ~/ frequency;
    for (var i = 1; i < dates.length; i++) {
      // Don't confuse approximate fixed intervals or a partial list with a
      // confirmed calendar cadence. Typical month-end dates are allowed.
      final a = dates[i - 1];
      final b = dates[i];
      if ((b.year - a.year) * 12 + b.month - a.month != months ||
          (a.day - b.day).abs() > 5) {
        return null;
      }
    }
    // Several exactly 28/29-day gaps may be four-week rather than monthly.
    if (frequency == 12 && gaps.every((gap) => gap < 30)) return null;
    return frequency;
  }

  static int? _regularFrequency(int days) {
    if (days >= 360 && days <= 370) return 1;
    if (days >= 178 && days <= 188) return 2;
    if (days >= 118 && days <= 126) return 3;
    if (days >= 88 && days <= 95) return 4;
    if (days >= 58 && days <= 64) return 6;
    if (days >= 28 && days <= 32) return 12;
    return null;
  }

  static bool _positive(double? value) =>
      value != null && value.isFinite && value > 0;

  static bool _nonnegative(double? value) =>
      value != null && value.isFinite && value >= 0;

  /// With known frequency, a larger-than-period gap may hide a row. A small
  /// tolerance covers month length and exchange holiday shifts, not a missing
  /// coupon period. No reconstruction/extrapolation.
  static bool _hasGap(List<DateTime> dates, DateTime today, int? period) {
    if (period == null || period <= 0) return false;
    final tolerance = math.min(
      math.min(math.max(3, (period * 0.05).ceil()), 7),
      period ~/ 4,
    );
    var previous = today;
    for (final date in dates) {
      if (date.difference(previous).inDays > period + tolerance) return true;
      previous = date;
    }
    return false;
  }
}
