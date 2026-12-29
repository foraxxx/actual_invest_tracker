import '../models/purchase.dart';
import '../services/cbr_fx_service.dart';
import '../services/moex_service.dart';
import 'format.dart';

/// Rounding is presentation-only for a price suggested by the app.
/// Preserve the exact underlying price until the user actually edits the field.
class TradePriceInput {
  double? _exact;
  String? _display;
  double? _accruedPerUnit;
  String? _accruedTicker;
  String? _accruedCurrency;
  DateTime? _accruedDay;

  bool get hasAutofill => _exact != null;

  String fill(double price, {required AssetType type, MoexQuote? quote,
    String currency = 'RUB', double rubRate = 1}) {
    _exact = price;
    _clearAccrued();
    final bond = quote?.bondPrice;
    final accrued = bond?.accruedRub;
    // Цена в поле остаётся прежней (с НКД). Запоминаем только ту её
    // составляющую, которую действительно вернула биржа при автоподстановке.
    // Расчётный/отсутствующий НКД и кэш без разбивки не выдаём за точный.
    if (type == AssetType.bond && quote != null && quote.isBond &&
        bond != null && !bond.estimated && accrued != null &&
        accrued.isFinite && accrued >= 0 && rubRate.isFinite && rubRate > 0 &&
        (price * rubRate - quote.price).abs() <= 1e-6 &&
        (quote.price - bond.totalRub).abs() <= 1e-6) {
      _accruedPerUnit = accrued / rubRate;
      _accruedTicker = quote.ticker.trim().toUpperCase();
      _accruedCurrency = currency.trim().toUpperCase();
      _accruedDay = CbrFxService.moscowDay(quote.fetchedAt);
    }
    final displayType = type == AssetType.bond && price.abs() < 1
        ? AssetType.other : type;
    _display = Fmt.priceInput(price, type: displayType);
    // A very small nonzero price must not appear as zero in the field.
    if (price > 0 && double.tryParse(_display!) == 0) _display = price.toString();
    return _display!;
  }

  /// Called only by the actual text editing callback, not by setState or
  /// changes to quantity/commission. Editing back to the rounded text is also
  /// an intentional edit, hence the original value is no longer restored.
  void userEdited() {
    _exact = null;
    _display = null;
    _clearAccrued();
  }

  void _clearAccrued() {
    _accruedPerUnit = null;
    _accruedTicker = null;
    _accruedCurrency = null;
    _accruedDay = null;
  }

  /// НКД всей операции, в той же валюте и точно из той цены, которую
  /// оставили в поле. При смене даты на историческую, бумаги, валюты или
  /// ручном вводе состав цены неизвестен — не вычитаем сегодняшний НКД.
  double? accruedInterestFor(String text, {
    required AssetType type, required String ticker, required String currency,
    required DateTime date, required double quantity,
  }) {
    if (type != AssetType.bond || _exact == null || text != _display ||
        _accruedPerUnit == null || !quantity.isFinite || quantity <= 0 ||
        ticker.trim().toUpperCase() != _accruedTicker ||
        currency.trim().toUpperCase() != _accruedCurrency ||
        CbrFxService.calendarDay(date) != _accruedDay) return null;
    final amount = _accruedPerUnit! * quantity;
    return amount.isFinite && amount >= 0 ? amount : null;
  }

  double? read(String text) {
    if (_exact != null && text == _display) return _exact;
    return double.tryParse(text.replaceAll(' ', '').replaceAll('\u00A0', '').replaceAll(',', '.'));
  }
}
