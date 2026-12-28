import '../models/purchase.dart';
import 'format.dart';

/// Rounding is presentation-only for a price suggested by the app.
/// Preserve the exact underlying price until the user actually edits the field.
class TradePriceInput {
  double? _exact;
  String? _display;

  bool get hasAutofill => _exact != null;

  String fill(double price, {required AssetType type}) {
    _exact = price;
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
  }

  double? read(String text) {
    if (_exact != null && text == _display) return _exact;
    return double.tryParse(text.replaceAll(' ', '').replaceAll('\u00A0', '').replaceAll(',', '.'));
  }
}
