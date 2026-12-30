import '../models/income.dart';
import '../models/purchase.dart';
import 'analytics_service.dart';
import 'currency_service.dart';
import 'storage_service.dart';
import 'tax_service.dart';

/// One contiguous ownership cycle, from zero holdings to zero again.
/// No values are inferred from today's quotes or today's accrued interest.
class ClosedPosition {
  final String ticker;
  final String name;
  final AssetType type;
  final List<Purchase> trades;
  final List<Income> payouts;
  final double quantity;
  final DateTime openedAt;
  final DateTime closedAt;
  final double boughtRub;
  final double soldRub;
  final double? cleanBoughtRub;
  final double? cleanSoldRub;
  final double? accruedPaidRub;
  final double? accruedReceivedRub;
  final double? commissionsRub;
  final double grossPayoutRub;
  final double payoutTaxRub;
  final double netCouponRub;
  final double netDividendRub;

  /// Existing tax-service estimate, not an actual debited tax.
  final double? estimatedSaleTaxRub;

  const ClosedPosition._({
    required this.ticker,
    required this.name,
    required this.type,
    required this.trades,
    required this.payouts,
    required this.quantity,
    required this.openedAt,
    required this.closedAt,
    required this.boughtRub,
    required this.soldRub,
    required this.cleanBoughtRub,
    required this.cleanSoldRub,
    required this.accruedPaidRub,
    required this.accruedReceivedRub,
    required this.commissionsRub,
    required this.grossPayoutRub,
    required this.payoutTaxRub,
    required this.netCouponRub,
    required this.netDividendRub,
    required this.estimatedSaleTaxRub,
  });

  double? get cleanResultRub => cleanBoughtRub == null || cleanSoldRub == null
      ? null
      : cleanSoldRub! - cleanBoughtRub!;
  double? get accruedBalanceRub =>
      accruedPaidRub == null || accruedReceivedRub == null
          ? null
          : accruedReceivedRub! - accruedPaidRub!;
  double get payoutNetRub => grossPayoutRub - payoutTaxRub;
  double get tradeResultRub => soldRub - boughtRub;

  /// Cash flow using the stored settlement amounts and recorded net income.
  /// Do not deduct an estimated tax from actual cash receipts.
  double get resultRub => tradeResultRub + payoutNetRub;
  double? get resultAfterEstimatedTaxRub =>
      estimatedSaleTaxRub == null ? null : resultRub - estimatedSaleTaxRub!;
  bool get breakdownComplete =>
      cleanResultRub != null &&
      accruedBalanceRub != null &&
      commissionsRub != null;

  /// Residual of the actual cash flow if an old record has no component
  /// breakdown; never substitute zero for missing accrued interest/fees.
  double get unseparatedTradeRub =>
      tradeResultRub -
      (cleanResultRub ?? 0) -
      (accruedBalanceRub ?? 0) +
      (commissionsRub ?? 0);
  int get holdingDays => _day(closedAt).difference(_day(openedAt)).inDays;
  String get id => trades.first.id;
}

class ClosedPositionsArchive {
  final List<ClosedPosition> positions;

  /// Income with no unique matching ownership cycle on its receipt date.
  /// Shown separately; these amounts are never attributed to a closed cycle.
  final List<Income> unassignedPayouts;
  final double unassignedPayoutRub;

  /// Sales without enough known purchases, or unsupported/malformed trades.
  /// Do not turn them into a fabricated profitable cycle.
  final int excludedTradeCount;
  const ClosedPositionsArchive._(
      {required this.positions,
      required this.unassignedPayouts,
      required this.unassignedPayoutRub,
      required this.excludedTradeCount});
}

DateTime _day(DateTime d) => DateTime.utc(d.year, d.month, d.day);
String _ticker(String t) => t.trim().toUpperCase();
const _eps = 1e-9;

class _Cycle {
  final String ticker;
  final List<Purchase> trades = [];
  final List<Income> payouts = [];
  double balance = 0;
  bool closed = false;
  _Cycle(this.ticker);
  DateTime get openedAt => trades.first.date;
  DateTime? get closedAt => closed ? trades.last.date : null;
  bool covers(DateTime date) {
    final d = _day(date);
    return !d.isBefore(_day(openedAt)) &&
        (!closed || !d.isAfter(_day(closedAt!)));
  }
}

/// Derived view of *one* portfolio's transactions, without persisting an
/// archive table or mutating the existing portfolio calculations.
class ClosedPositionsService {
  static ClosedPositionsArchive current() {
    final trades = StorageService.purchases;
    final incomes = StorageService.incomes;
    final tax = TaxService.enabled
        ? TaxService.saleTaxBreakdown(purchases: trades)
        : const <String, SaleTaxResult>{};
    return build(purchases: trades, incomes: incomes, saleTaxByTrade: tax);
  }

  static ClosedPositionsArchive build(
      {required List<Purchase> purchases,
      required List<Income> incomes,
      Map<String, SaleTaxResult> saleTaxByTrade = const {}}) {
    final sorted = [...purchases]..sort(AnalyticsService.compareTrades);
    final active = <String, _Cycle>{};
    final byTicker = <String, List<_Cycle>>{};
    final invalidTickers = <String>{};
    var excluded = 0;
    for (final p in sorted) {
      final ticker = _ticker(p.ticker);
      if (ticker.isEmpty ||
          !p.quantity.isFinite ||
          p.quantity <= _eps ||
          !p.pricePerUnit.isFinite ||
          p.pricePerUnit < 0 ||
          !p.fee.isFinite ||
          !p.settlementAmount.isFinite) {
        final old = active.remove(ticker);
        excluded += 1 + (old?.trades.length ?? 0);
        invalidTickers.add(ticker);
        continue;
      }
      if (!p.isSell) {
        final cycle = active.putIfAbsent(ticker, () => _Cycle(ticker));
        cycle.balance += p.quantity;
        cycle.trades.add(p);
        continue;
      }
      final cycle = active[ticker];
      if (cycle == null || p.quantity > cycle.balance + _eps) {
        // Missing initial history or oversell: a reliable result cannot be
        // reconstructed without inventing a cost basis or splitting money.
        excluded += 1 + (cycle?.trades.length ?? 0);
        active.remove(ticker);
        invalidTickers.add(ticker);
        continue;
      }
      cycle.trades.add(p);
      cycle.balance -= p.quantity;
      if (cycle.balance.abs() <= _eps) {
        cycle.closed = true;
        byTicker.putIfAbsent(ticker, () => []).add(cycle);
        active.remove(ticker);
      }
    }
    // Open cycles are considered when matching a payout, but never archived.
    for (final entry in active.entries) {
      byTicker.putIfAbsent(entry.key, () => []).add(entry.value);
    }
    final unassigned = <Income>[];
    for (final payout in incomes) {
      final ticker = _ticker(payout.ticker);
      final cycles = byTicker[ticker];
      if (cycles == null || !cycles.any((c) => c.closed)) continue;
      final candidates = cycles.where((c) => c.covers(payout.date)).toList();
      if (candidates.length == 1 && !invalidTickers.contains(ticker)) {
        candidates.single.payouts.add(payout);
      } else {
        // No date of entitlement exists in Income. In particular do not
        // attach a delayed payout to the last sale, or split it across two
        // cycles that both touch the same calendar date.
        unassigned.add(payout);
      }
    }
    final result = [
      for (final cycles in byTicker.values)
        for (final c in cycles)
          if (c.closed) _position(c, saleTaxByTrade)
    ];
    result.sort((a, b) {
      final date = b.closedAt.compareTo(a.closedAt);
      if (date != 0) return date;
      final ticker = a.ticker.compareTo(b.ticker);
      return ticker != 0 ? ticker : a.id.compareTo(b.id);
    });
    unassigned.sort((a, b) => b.date.compareTo(a.date));
    return ClosedPositionsArchive._(
        positions: List.unmodifiable(result),
        unassignedPayouts: List.unmodifiable(unassigned),
        unassignedPayoutRub: unassigned.fold(
            0.0,
            (s, i) =>
                s +
                CurrencyService.toRub(i.amountNet, i.currency, date: i.date)),
        excludedTradeCount: excluded);
  }

  static ClosedPosition _position(_Cycle c, Map<String, SaleTaxResult> tax) {
    double quantity = 0, bought = 0, sold = 0;
    double? cleanBought = 0,
        cleanSold = 0,
        accruedPaid = 0,
        accruedReceived = 0,
        fees = 0;
    double? estimatedTax = 0;
    final types = c.trades.map((p) => p.type).toSet();
    final uniformType = types.length == 1;
    double? add(double? sum, double? value, Purchase p) =>
        sum == null || value == null
            ? null
            : sum + CurrencyService.toRub(value, p.currency, date: p.date);
    for (final p in c.trades) {
      final bond = p.type == AssetType.bond;
      final clean = !uniformType
          ? null
          : bond
              ? p.cleanTradeAmount
              : p.quantity * p.pricePerUnit;
      final accrued = !uniformType
          ? null
          : bond
              ? (p.hasKnownAccruedInterest ? p.accruedInterest : null)
              : 0.0;
      final commission = uniformType ? p.brokerCommission : null;
      fees = add(fees, commission, p);
      final cash =
          CurrencyService.toRub(p.settlementAmount, p.currency, date: p.date);
      if (p.isSell) {
        sold += cash;
        cleanSold = add(cleanSold, clean, p);
        accruedReceived = add(accruedReceived, accrued, p);
        final t = tax[p.id];
        // An IIS liability can be deferred/exempt; no actual amount was
        // withdrawn, and an early-close estimate isn't this cycle's tax.
        estimatedTax = estimatedTax == null || t == null || t.deferred
            ? null
            : estimatedTax + t.dueRub;
      } else {
        quantity += p.quantity;
        bought += cash;
        cleanBought = add(cleanBought, clean, p);
        accruedPaid = add(accruedPaid, accrued, p);
      }
    }
    // The existing tax logic is only a simplified estimate. If the cycle has
    // mixed legacy types or unknown components, show no per-cycle estimate.
    if (!uniformType ||
        cleanBought == null ||
        cleanSold == null ||
        accruedPaid == null ||
        accruedReceived == null ||
        fees == null) {
      estimatedTax = null;
    }
    double gross = 0, paidTax = 0, dividend = 0, coupon = 0;
    c.payouts.sort((a, b) => a.date.compareTo(b.date));
    for (final i in c.payouts) {
      gross += CurrencyService.toRub(i.amountGross, i.currency, date: i.date);
      paidTax += CurrencyService.toRub(i.taxPaid, i.currency, date: i.date);
      final net = CurrencyService.toRub(i.amountNet, i.currency, date: i.date);
      if (i.type == IncomeType.coupon) {
        coupon += net;
      } else {
        dividend += net;
      }
    }
    final first = c.trades.first;
    return ClosedPosition._(
        ticker: c.ticker,
        name: first.name.trim().isEmpty ? c.ticker : first.name,
        type: uniformType ? first.type : AssetType.other,
        trades: List.unmodifiable(c.trades),
        payouts: List.unmodifiable(c.payouts),
        quantity: quantity,
        openedAt: c.openedAt,
        closedAt: c.closedAt!,
        boughtRub: bought,
        soldRub: sold,
        cleanBoughtRub: cleanBought,
        cleanSoldRub: cleanSold,
        accruedPaidRub: accruedPaid,
        accruedReceivedRub: accruedReceived,
        commissionsRub: fees,
        grossPayoutRub: gross,
        payoutTaxRub: paidTax,
        netCouponRub: coupon,
        netDividendRub: dividend,
        estimatedSaleTaxRub: estimatedTax);
  }
}
