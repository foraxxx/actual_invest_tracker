/// Все суммы на одну бумагу. Курс — рублей за единицу валюты.
/// ACCRUEDINT биржи уже в валюте расчётов, COUPONVALUE — в валюте номинала.
class BondPrice {
  final double cleanRub;
  final double? accruedRub;
  final bool estimated;
  const BondPrice(this.cleanRub, this.accruedRub, this.estimated);

  double get totalRub => cleanRub + (accruedRub ?? 0);

  static DateTime _day(DateTime d) => DateTime.utc(d.year, d.month, d.day);

  static BondPrice? calculate({
    required double percent,
    required double face,
    required double? faceRate,
    required double? settlementRate,
    required DateTime settlement,
    double? accrued,
    double? coupon,
    double? annualPercent,
    int? period,
    DateTime? nextCoupon,
  }) {
    if (faceRate == null ||
        !faceRate.isFinite ||
        faceRate <= 0 ||
        !face.isFinite ||
        face <= 0 ||
        !percent.isFinite ||
        percent <= 0) return null;
    final clean = percent * face / 100 * faceRate;
    if (accrued == 0) return BondPrice(clean, 0, false);
    if (accrued != null &&
        accrued.isFinite &&
        accrued > 0 &&
        settlementRate != null &&
        settlementRate.isFinite &&
        settlementRate > 0) {
      return BondPrice(clean, accrued * settlementRate, false);
    }
    if (coupon == 0 || (coupon == null && annualPercent == 0)) {
      return BondPrice(clean, 0, false);
    }
    if (period != null && period > 0 && nextCoupon != null) {
      final left = _day(nextCoupon).difference(_day(settlement)).inDays;
      if (left >= 0 && left <= period) {
        final days = period - left;
        final double? amount = coupon != null && coupon.isFinite && coupon > 0
            ? coupon * days / period
            : annualPercent != null &&
                    annualPercent.isFinite &&
                    annualPercent > 0
                ? face * annualPercent / 100 * days / 365
                : null;
        if (amount != null) return BondPrice(clean, amount * faceRate, true);
      }
    }
    // Не придумываем купон при отсутствии данных о текущем периоде.
    return BondPrice(clean, null, false);
  }
}
