import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';
import '../data/securities.dart';
import 'portfolio_service.dart';

/// Пользовательские секторы и привязка ценных бумаг к ним.
/// У одной бумаги может быть только один сектор. Если бумага не привязана
/// вручную, используется сектор из встроенного справочника (если есть),
/// иначе — "Без сектора".
///
/// Хранится отдельно на каждый портфель (см. PortfolioService) — у портфеля
/// по умолчанию бокс без суффикса (старые данные не мигрируют).
class SectorService {
  static const corporateBonds = 'Корпоративные облигации';
  static const _listKey = '_custom_list';

  /// Один канонический сектор для старой сокращённой и полной подписей.
  /// «Облигации», ОФЗ и отрасли эмитентов намеренно не объединяем.
  static String canonicalName(String name) {
    final trimmed = name.trim();
    final alias = trimmed.toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
    if (const {'корп. облигации', 'корп облигации', 'корп.облигации',
      'корпоративные облигации'}.contains(alias)) return corporateBonds;
    return trimmed;
  }

  static List<String> _canonicalList(Iterable<String> names) =>
      {for (final name in names) if (canonicalName(name).isNotEmpty) canonicalName(name)}.toList();

  static Map<String, String> _canonicalMap(Map<String, String> map) =>
      {for (final e in map.entries) e.key: canonicalName(e.value)};

  // Идемпотентная починка именно записей сектора: сделки и их суммы не меняются.
  static Future<void> _normalizeBox(Box<String> box) async {
    final raw = box.get(_listKey);
    if (raw != null) {
      List<String>? original;
      try {
        original = (jsonDecode(raw) as List).cast<String>().toList();
      } catch (_) {
        // Не переписываем повреждённый пользовательский список на догадку.
      }
      if (original != null) {
        final normalized = _canonicalList(original);
        if (!listEquals(original, normalized)) await box.put(_listKey, jsonEncode(normalized));
      }
    }
    final updates = <String, String>{};
    for (final key in box.keys) {
      if (key == _listKey) continue;
      final value = box.get(key);
      if (value != null && canonicalName(value) != value) {
        updates[key as String] = canonicalName(value);
      }
    }
    if (updates.isNotEmpty) await box.putAll(updates);
  }
  static late Box<String> _box; // _custom_list -> JSON-массив имён секторов; TICKER -> имя сектора

  static final ValueNotifier<int> version = ValueNotifier(0);

  static String _boxName(String portfolioId) =>
      portfolioId == PortfolioService.defaultId ? 'sectors' : 'sectors_$portfolioId';

  static Future<void> init() async {
    _box = await Hive.openBox<String>(_boxName(PortfolioService.activeId));
    await _normalizeBox(_box);
    // Отрасли с биржи — последняя загруженная карта. Без неё до первой
    // удачной загрузки (или без интернета) у Россетей, облигаций и других
    // бумаг не из встроенного справочника сектор пропадал.
    try {
      _cache = await Hive.openBox<String>('sector_exchange_cache');
      final raw = _cache?.get('map');
      if (raw != null) {
        _fromExchange = _canonicalMap((jsonDecode(raw) as Map).map((k, v) => MapEntry('$k', '$v')));
      }
    } catch (_) {
      _fromExchange = {};
    }
  }

  static Box<String>? _cache;

  static void _saveCache() {
    try {
      _cache?.put('map', jsonEncode(_fromExchange));
    } catch (_) {}
  }

  /// Вызывается PortfolioService при переключении портфеля.
  static Future<void> reopenBoxFor(String portfolioId) async {
    await _box.close();
    _box = await Hive.openBox<String>(_boxName(portfolioId));
    await _normalizeBox(_box);
    version.value++;
  }

  /// Удаляет с диска бокс секторов указанного портфеля.
  static Future<void> deleteBoxFor(String portfolioId) async {
    await Hive.deleteBoxFromDisk(_boxName(portfolioId));
  }

  static Future<void> _queue = Future.value();

  /// Свои секторы и привязки бумаг любого портфеля — для общего бэкапа.
  static Future<({List<String> custom, Map<String, String> assignments})> readFor(String portfolioId) {
    final next = _queue.then((_) async {
      if (portfolioId == PortfolioService.activeId) {
        return (custom: customSectors, assignments: allAssignments);
      }
      final box = await Hive.openBox<String>(_boxName(portfolioId));
      final result = _readBox(box);
      if (portfolioId != PortfolioService.activeId) await box.close();
      return result;
    });
    _queue = next.then((_) {}, onError: (_) {});
    return next;
  }

  /// Заменяет секторы портфеля — для загрузки общего бэкапа.
  static Future<void> replaceFor(String portfolioId, List<String> custom, Map<String, String> assignments) {
    final next = _queue.then((_) async {
      final isActive = portfolioId == PortfolioService.activeId;
      final box = isActive ? _box : await Hive.openBox<String>(_boxName(portfolioId));
      await box.clear();
      final canonical = _canonicalList(custom);
      if (canonical.isNotEmpty) await box.put(_listKey, jsonEncode(canonical));
      await box.putAll({for (final e in assignments.entries) e.key.toUpperCase(): canonicalName(e.value)});
      if (isActive) {
        version.value++;
      } else if (portfolioId != PortfolioService.activeId) {
        await box.close();
      }
    });
    _queue = next.then((_) {}, onError: (_) {});
    return next;
  }

  static ({List<String> custom, Map<String, String> assignments}) _readBox(Box<String> box) {
    final raw = box.get(_listKey);
    final custom = raw == null ? <String>[] : _canonicalList((jsonDecode(raw) as List).cast<String>());
    final map = <String, String>{};
    for (final key in box.keys) {
      if (key == _listKey) continue;
      final value = box.get(key);
      if (value != null) map[key as String] = canonicalName(value);
    }
    return (custom: custom, assignments: map);
  }

  static List<String> get customSectors {
    final raw = _box.get(_listKey);
    if (raw == null) return [];
    return _canonicalList((jsonDecode(raw) as List).cast<String>());
  }

  static Future<void> addSector(String name) async {
    final trimmed = canonicalName(name);
    if (trimmed.isEmpty) return;
    final list = customSectors;
    if (list.contains(trimmed)) return;
    list.add(trimmed);
    await _box.put(_listKey, jsonEncode(list));
    version.value++;
  }

  static Future<void> removeSector(String name) async {
    final canonical = canonicalName(name);
    final list = customSectors..remove(canonical);
    await _box.put(_listKey, jsonEncode(list));
    // отвязываем все бумаги, у которых был этот сектор
    for (final key in _box.keys.toList()) {
      if (key == _listKey) continue;
      final value = _box.get(key);
      if (value != null && canonicalName(value) == canonical) await _box.delete(key);
    }
    version.value++;
  }

  /// Все секторы, доступные для выбора: пользовательские + встречающиеся
  /// во встроенном справочнике (без дублей)
  static List<String> get allAvailableSectors {
    final set = <String>{...customSectors};
    for (final s in SecuritiesDatabase.all) {
      if (s.sector.isNotEmpty) set.add(canonicalName(s.sector));
    }
    final list = set.toList()..sort();
    return list;
  }

  static Future<void> assignSector(String ticker, String? sector) async {
    final key = ticker.toUpperCase();
    final canonical = sector == null ? '' : canonicalName(sector);
    if (canonical.isEmpty) {
      await _box.delete(key);
    } else {
      await _box.put(key, canonical);
    }
    version.value++;
  }

  /// Итоговый сектор бумаги: ручная привязка > справочник > "Без сектора"
  /// Отрасли, собранные с биржи по составам отраслевых индексов. Живут в
  /// памяти и обновляются раз за сессию: это справочник, а не пользовательские
  /// данные, и хранить его на диске незачем.
  static Map<String, String> _fromExchange = {};

  static void setExchangeSectors(Map<String, String> map) {
    if (map.isEmpty) return;
    // Новая карта дополняет сохранённую: отрасли облигаций, найденные
    // раньше, не стираются.
    _fromExchange = {..._fromExchange, ..._canonicalMap(map)};
    _saveCache();
    version.value++;
  }

  /// Добавляет отрасли новых бумаг, не стирая уже загруженную карту рынка.
  static void mergeExchangeSectors(Map<String, String> map) {
    if (map.isEmpty) return;
    _fromExchange = {..._fromExchange, ..._canonicalMap(map)};
    _saveCache();
    version.value++;
  }

  static int get exchangeSectorCount => _fromExchange.length;

  static String sectorFor(String ticker) {
    final upper = ticker.toUpperCase();
    final manual = _box.get(upper);
    if (manual != null && manual.trim().isNotEmpty) return canonicalName(manual);
    final fromDb = canonicalName(SecuritiesDatabase.byTicker(ticker)?.sector ?? '');
    final fromExchange = _fromExchange[upper];
    // Общая подпись «корпоративные облигации» менее информативна, чем
    // отрасль, унаследованная от найденного на бирже эмитента.
    const genericBondSectors = {
      'Облигации',
      corporateBonds,
    };
    if (fromDb.isNotEmpty && !genericBondSectors.contains(fromDb)) {
      return fromDb;
    }
    if (fromExchange != null && fromExchange.isNotEmpty) return fromExchange;
    if (fromDb.isNotEmpty) return fromDb;
    return 'Без сектора';
  }

  static String? manualSectorFor(String ticker) {
    final value = _box.get(ticker.toUpperCase());
    return value == null ? null : canonicalName(value);
  }

  /// Все ручные привязки тикер -> сектор (для бэкапа)
  static Map<String, String> get allAssignments {
    final map = <String, String>{};
    for (final key in _box.keys) {
      if (key == _listKey) continue;
      final value = _box.get(key);
      if (value != null) map[key as String] = canonicalName(value);
    }
    return map;
  }
}
