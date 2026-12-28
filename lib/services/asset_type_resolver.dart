import '../data/securities.dart';
import '../models/purchase.dart';
import 'moex_service.dart';

/// Security identity, not trade currency, issuer name or sector, determines
/// asset type. The catalogue also works on the very first offline launch.
class AssetTypeResolver {
  AssetTypeResolver._();

  static String key(String ticker) => ticker.trim().toUpperCase();

  static final _catalogue = <String, AssetType>{
    for (final s in SecuritiesDatabase.all) key(s.ticker): s.type,
  };
  static final _exchange = <String, AssetType>{};
  static int _bondRevision = 0;
  static int get bondRevision => _bondRevision;

  static AssetType? _fromQuote(MoexQuote q) {
    if (q.market == 'bonds' || (q.market.isEmpty && MoexQuote.isBondBoard(q.board))) return AssetType.bond;
    if (q.market != 'shares') return null;
    if (q.isFund) return AssetType.etf;
    if (q.isShare) return AssetType.stock;
    return null;
  }

  /// Keep exact SECIDs seen this session. A new bond triggers one repair pass,
  /// not a rewrite on every price tick.
  static void observe(Iterable<MoexQuote> quotes) {
    for (final q in quotes) {
      final id = key(q.ticker);
      final type = _fromQuote(q);
      if (id.isEmpty || type == null || _exchange[id] == type) continue;
      _exchange[id] = type;
      if (type == AssetType.bond) _bondRevision++;
    }
  }

  /// On an offline restart the price cache still has the exact SECID/BOARDID
  /// from MOEX. No price, sector, currency, or ticker-prefix inference here.
  static void observeCachedBondBoards(Iterable<MapEntry<String, String>> entries) {
    for (final entry in entries) {
      final id = key(entry.key);
      if (id.isEmpty || !MoexQuote.isBondBoard(entry.value) || _exchange.containsKey(id)) continue;
      _exchange[id] = AssetType.bond;
      _bondRevision++;
    }
  }

  static AssetType? resolve(String ticker, {MoexQuote? quote, AssetType? previous}) {
    final id = key(ticker);
    if (id.isEmpty) return null;
    final direct = quote != null && key(quote.ticker) == id ? _fromQuote(quote) : null;
    return direct ?? _exchange[id] ?? _catalogue[id] ?? previous;
  }

  /// Never infer a historical correction from the word "облигация", RUB/USD,
  /// an ISIN prefix, or another user-entered trade.
  static bool needsBondRepair(String ticker, AssetType stored) =>
      stored == AssetType.stock && resolve(ticker) == AssetType.bond;
}
