import 'package:hive/hive.dart';

part 'purchase.g.dart';

@HiveType(typeId: 1)
enum AssetType {
  @HiveField(0)
  stock, // акция
  @HiveField(1)
  bond, // облигация
  @HiveField(2)
  etf, // фонд
  @HiveField(3)
  currency, // валюта
  @HiveField(4)
  other,
}

/// Покупка (или продажа, если quantity отрицательное — опционально) актива
@HiveType(typeId: 2)
class Purchase extends HiveObject {
  @HiveField(0)
  String id;

  @HiveField(1)
  DateTime date;

  @HiveField(2)
  String ticker; // например SBER, AAPL, RU000A1023T8

  @HiveField(3)
  String name; // человекочитаемое имя

  @HiveField(4)
  AssetType type;

  @HiveField(5)
  double quantity;

  @HiveField(6)
  double pricePerUnit;

  @HiveField(7)
  double fee; // комиссия/денежная поправка, у импорта также signed НКД

  @HiveField(8)
  String currency;

  @HiveField(9)
  String? note;

  @HiveField(10)
  String? sector; // сектор экономики, для статистики по отраслям

  @HiveField(11)
  bool isSell; // true — это продажа, false — покупка

  /// Если сделка засчитана в план (галка "учитывать в плане" на форме) —
  /// id этого плана. По нему PlanApplyService/StorageService пересчитывают
  /// прогресс плана из фактических сделок, а не из отдельного счётчика —
  /// поэтому удаление или правка сделки не расходится с прогрессом плана.
  @HiveField(12)
  String? planId;

  /// Сколько бумаг из сделки засчитано в план [planId]. null — вся сделка.
  ///
  /// Нужно, когда покупка больше, чем плану осталось добрать: в план идёт
  /// ровно недостающее, а остаток остаётся обычной покупкой без плана.
  /// Раньше план в таком случае становился перевыполненным — 25 из 20.
  ///
  /// Поле необязательное намеренно: у всех прежних сделок оно пустое и
  /// означает «вся сделка», как и было. Переносить данные не нужно, старые
  /// бэкапы читаются без изменений.
  @HiveField(13)
  double? planQuantity;

  /// Достоверный НКД ВСЕЙ операции в валюте сделки, уплаченный при
  /// покупке/полученный при продаже. null = неизвестен, а не ноль.
  /// Старые денежные поля не переписываем: НКД уже находится либо в
  /// pricePerUnit (биржевая автоподстановка), либо в fee (импорт брокера).
  @HiveField(14)
  double? accruedInterest;

  /// true: НКД включён в pricePerUnit; false: цена чистая, НКД в fee
  /// (сумма НКД может быть неизвестна). У старых операций оба поля отсутствуют.
  @HiveField(15)
  bool? accruedInPrice;

  bool get hasKnownAccruedInterest {
    final accrued = accruedInterest;
    final inPrice = accruedInPrice;
    if (type != AssetType.bond || accrued == null || inPrice == null ||
        !accrued.isFinite || accrued < 0) return false;
    return inPrice ? accrued <= quantity * pricePerUnit + 1e-8 : true;
  }

  /// Чистая стоимость бумаг без НКД и комиссии, когда состав операции
  /// известен. Старый импорт помечался специальной заметкой и всегда
  /// записывал уже чистую цену; отдельный размер НКД из неё не выводим.
  /// Для прочих старых сделок способ ввода цены не установлен.
  double? get cleanTradeAmount {
    if (type != AssetType.bond) return null;
    final amount = quantity * pricePerUnit;
    if (accruedInPrice == false) return amount;
    if (hasKnownAccruedInterest) {
      return (amount - accruedInterest!).clamp(0, double.infinity).toDouble();
    }
    if (accruedInterest == null && accruedInPrice == null &&
        note == 'Импорт из отчёта брокера') return amount;
    return null;
  }

  /// Известный НКД на штуку, независимо от места его включения.
  double? get knownAccruedPerUnit => hasKnownAccruedInterest && quantity > 0
      ? accruedInterest! / quantity : null;

  /// Часть НКД, уже находящаяся в записанной цене pricePerUnit. Именно
  /// эту разбивку можно сохранить вместе с точкой такой цены.
  double? get accruedIncludedInPricePerUnit =>
      accruedInPrice == true ? knownAccruedPerUnit : null;

  /// Цена с известным НКД для оценки по последней сделке, если биржа
  /// недоступна. Новый НКД на другую дату не прогнозируем.
  double get dirtyPricePerUnit => hasKnownAccruedInterest && !accruedInPrice! && quantity > 0
      ? pricePerUnit + accruedInterest! / quantity : pricePerUnit;

  /// Отдельная комиссия (без НКД) при доказанном составе операции.
  /// У старого импорта неизвестна раздельная сумма, хотя цена чистая.
  double? get brokerCommission {
    if (!hasKnownAccruedInterest) return type == AssetType.bond ? null : fee;
    return accruedInPrice! ? fee : fee + (isSell ? accruedInterest! : -accruedInterest!);
  }


  /// Сколько бумаг сделки фактически идёт в план: не больше самой сделки,
  /// даже если её потом отредактировали и уменьшили.
  double get quantityInPlan {
    if (planId == null) return 0;
    final q = planQuantity;
    return q == null ? quantity : q.clamp(0, quantity).toDouble();
  }

  Purchase({
    required this.id,
    required this.date,
    required this.ticker,
    required this.name,
    required this.type,
    required this.quantity,
    required this.pricePerUnit,
    this.fee = 0,
    this.currency = 'RUB',
    this.note,
    this.sector,
    this.isSell = false,
    this.planId,
    this.planQuantity,
    this.accruedInterest,
    this.accruedInPrice,
  });

  /// Знаковое количество: продажа уменьшает позицию
  double get signedQuantity => isSell ? -quantity : quantity;

  /// Денежный поток сделки: покупка — расход (отрицательный), продажа — приход (положительный)
  double get cashFlow => isSell ? (quantity * pricePerUnit - fee) : -(quantity * pricePerUnit + fee);

  /// Денежная сумма операции после комиссии.
  ///
  /// Для покупки это полная сумма списания, для продажи — чистая сумма
  /// зачисления. В отличие от старого [total], корректно работает для обеих
  /// сторон сделки.
  double get settlementAmount =>
      isSell ? quantity * pricePerUnit - fee : quantity * pricePerUnit + fee;

  /// Историческое имя оставлено для совместимости с UI. Новые расчёты должны
  /// использовать [settlementAmount].
  double get total => quantity * pricePerUnit + fee;

  /// Отдельная копия — чтобы вернуть удалённую сделку: удалённый объект
  /// Hive повторно не сохранить.
  Purchase copy() => Purchase(
        id: id,
        date: date,
        ticker: ticker,
        name: name,
        type: type,
        quantity: quantity,
        pricePerUnit: pricePerUnit,
        fee: fee,
        currency: currency,
        note: note,
        sector: sector,
        isSell: isSell,
        planId: planId,
        planQuantity: planQuantity,
        accruedInterest: accruedInterest,
        accruedInPrice: accruedInPrice,
      );
}

