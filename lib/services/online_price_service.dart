import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'moex_service.dart';

/// Котировка из сети, как она лежит в кэше.
class OnlinePrice {
  final double price;
  final DateTime fetchedAt;
  final String shortName;
  final String board;
  final int lotSize;
  // Необязательные метаданные: старый кэш говорит о цене, но не о валюте.
  final String? bondFaceUnit;
  final String? tradingCurrency;

  /// Закрытие прошлого торгового дня — для изменения «за сегодня».
  final double? prevClose;

  const OnlinePrice({
    required this.price,
    required this.fetchedAt,
    required this.shortName,
    required this.board,
    this.lotSize = 1,
    this.bondFaceUnit,
    this.tradingCurrency,
    this.prevClose,
  });

  Map<String, dynamic> toJson() => {
        'rubWithAccrued': true,
        'p': price,
        't': fetchedAt.toIso8601String(),
        'n': shortName,
        'b': board,
        'l': lotSize,
        if (bondFaceUnit != null) 'faceUnit': bondFaceUnit,
        if (tradingCurrency != null) 'tradingCurrency': tradingCurrency,
        if (prevClose != null) 'c': prevClose,
      };

  static OnlinePrice? fromJson(Map<String, dynamic> j) {
    // Старый кэш облигаций мог содержать USD или CNY под видом рублей.
    if (j['rubWithAccrued'] != true &&
        const {'TQCB', 'TQOB', 'TQOD', 'TQOY'}.contains(j['b'])) return null;
    final p = (j['p'] as num?)?.toDouble();
    final t = DateTime.tryParse('${j['t']}');
    if (p == null || t == null) return null;
    return OnlinePrice(
      price: p,
      fetchedAt: t,
      shortName: '${j['n'] ?? ''}',
      board: '${j['b'] ?? ''}',
      bondFaceUnit: j['faceUnit'] as String?,
      tradingCurrency: j['tradingCurrency'] as String?,
      lotSize: ((j['l'] as num?)?.round() ?? 1).clamp(1, 1000000).toInt(),
      prevClose: (j['c'] as num?)?.toDouble(),
    );
  }
}

/// Кэш котировок, полученных с биржи. Держится ОТДЕЛЬНО от ручных цен
/// (`ManualPriceService`): ручные отметки — это то, что ввёл пользователь, и
/// затирать их сетевыми данными нельзя. На графике цены обе линии рисуются
/// рядом.
class OnlinePriceService {
  static const boxName = 'online_prices';

  static late Box<String> _box;

  static final ValueNotifier<int> version = ValueNotifier(0);

  static Future<void> init() async {
    _box = await Hive.openBox<String>(boxName);
  }

  static OnlinePrice? get(String ticker) {
    final raw = _box.get(ticker.toUpperCase());
    if (raw == null) return null;
    try {
      return OnlinePrice.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  static Map<String, OnlinePrice> get all {
    final result = <String, OnlinePrice>{};
    for (final key in _box.keys) {
      final v = get('$key');
      if (v != null) result['$key'] = v;
    }
    return result;
  }

  /// Сколько прошло с момента загрузки котировки. Нужен, чтобы показывать
  /// «данные устарели», а не выдавать вчерашнюю цену за текущую.
  static Duration? ageOf(String ticker) {
    final p = get(ticker);
    return p == null ? null : DateTime.now().difference(p.fetchedAt);
  }

  /// Сохраняет пачку котировок одним заходом: при обновлении раз в 10 секунд
  /// поштучная запись в Hive заметно нагружала бы диск.
  static Future<void> saveAll(Map<String, MoexQuote> quotes) async {
    if (quotes.isEmpty) return;
    final entries = <String, String>{};
    quotes.forEach((ticker, q) {
      final face = q.market == 'bonds' ? q.faceUnit.trim() : '';
      final currency = q.tradingCurrency?.trim() ?? '';
      // На неполный ответ не меняем уже известные метаданные этой бумаги.
      final old = (q.isBond && face.isEmpty) || currency.isEmpty ? get(ticker) : null;
      entries[ticker.toUpperCase()] = jsonEncode(OnlinePrice(
        price: q.price,
        fetchedAt: q.fetchedAt,
        shortName: q.shortName,
        board: q.board,
        bondFaceUnit: q.isBond ? (face.isNotEmpty ? face : old?.bondFaceUnit) : null,
        tradingCurrency: currency.isNotEmpty ? currency : old?.tradingCurrency,
        lotSize: q.lotSize,
        prevClose: q.prevClose,
      ).toJson());
    });
    await _box.putAll(entries);
    version.value++;
  }

  static Future<void> clear() async {
    await _box.clear();
    version.value++;
  }
}
