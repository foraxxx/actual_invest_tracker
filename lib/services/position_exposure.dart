import '../models/purchase.dart';

/// Только группировка на главной. Тип в сделках и Hive не меняется.
/// Имена прежних разделов совпадают с ключами сворачивания в настройках.
enum HoldingSection {
  stock(AssetType.stock, 'Акции'),
  bond(AssetType.bond, 'Облигации'),
  foreignBond(AssetType.bond, 'Валютные облигации'),
  etf(AssetType.etf, 'Фонды'),
  currency(AssetType.currency, 'Валюта'),
  other(AssetType.other, 'Прочее');

  final AssetType type;
  final String title;
  const HoldingSection(this.type, this.title);
}

class PositionExposure {
  static const unknown = 'Не определена';
  final HoldingSection section;
  final String currency;

  const PositionExposure._(this.section, String? code) : currency = code ?? unknown;

  static String? code(String? raw) {
    final s = raw?.trim().toUpperCase() ?? '';
    if (s == 'SUR' || s == 'RUR') return 'RUB';
    if (s == 'XXX' || s == 'UNK' || !RegExp(r'^[A-Z]{3}$').hasMatch(s)) return null;
    return s;
  }

  /// Базовая валюта валютного актива, а не валюта оплаты за него.
  static String? _baseCurrency(String ticker) {
    final id = ticker.trim().toUpperCase().replaceAll(RegExp(r'[/_\s-]'), '');
    if (id == 'USD000UTSTOM' || id == 'USD000000TOD') return 'USD';
    for (final c in const ['RUB','USD','EUR','CNY','HKD','AED','GBP','CHF','JPY','TRY','KZT','BYN','AMD']) {
      if (id == c) return c;
      for (final suffix in const ['RUB','RUBTOM','RUBTOD','RUR','RURTOM','RURTOD']) {
        if (id == '$c$suffix') return c;
      }
    }
    return null;
  }

  static PositionExposure resolve({
    required AssetType type,
    required String ticker,
    String? faceUnit,
    String? cachedFaceUnit,
    String? quoteCurrency,
    String? cachedQuoteCurrency,
    String? tradeCurrency,
  }) {
    if (type == AssetType.bond) {
      final face = code(faceUnit) ?? code(cachedFaceUnit);
      return PositionExposure._(
        face != null && face != 'RUB' ? HoldingSection.foreignBond : HoldingSection.bond,
        face,
      );
    }
    if (type == AssetType.currency) {
      return PositionExposure._(HoldingSection.currency, _baseCurrency(ticker));
    }
    final quoted = code(quoteCurrency) ?? code(cachedQuoteCurrency);
    final section = HoldingSection.values.firstWhere((s) => s.type == type);
    return PositionExposure._(section, quoted ?? code(tradeCurrency));
  }

  /// Значения уже в рублях: повторное применение валютного курса задвоит оценку.
  static Map<String, double> totals(
    Map<String, double> rubValues,
    Map<String, PositionExposure> exposure,
  ) {
    final sums = <String, double>{};
    for (final entry in rubValues.entries) {
      final key = exposure[entry.key]?.currency ?? unknown;
      sums[key] = (sums[key] ?? 0) + entry.value;
    }
    return sums;
  }
}
