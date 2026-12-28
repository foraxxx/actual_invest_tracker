import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:invest_tracker/services/budget_service.dart';

void main() {
  late Directory hiveDir;
  final now = DateTime.now();
  final y = now.year;
  final m = now.month;
  final nextY = m == 12 ? y + 1 : y;
  final nextM = m == 12 ? 1 : m + 1;
  final prevY = m == 1 ? y - 1 : y;
  final prevM = m == 1 ? 12 : m - 1;

  Future<void> cat(String id) => BudgetService.saveCategory(BudgetCategory(id: id, name: id, emoji: '•'));
  Future<void> item(String id, double amount, [BudgetSource source = BudgetSource.auto]) =>
      BudgetService.setItem(y, m, id, BudgetItem(amount: amount, source: source));

  setUpAll(() async {
    hiveDir = await Directory.systemTemp.createTemp('invest_tracker_budget_test_');
    Hive.init(hiveDir.path);
    await BudgetService.init();
  });

  setUp(() async {
    await BudgetService.replaceAll(const {});
    await BudgetService.ensureStarted();
    for (final id in ['a', 'b', 'c']) {
      await cat(id);
    }
    await BudgetService.saveMonth(
      year: y,
      month: m,
      income: [70000, 45000],
      dayOverride: [null, null],
      living: 30000,
      extras: const [],
    );
  });

  test('стандартные категории создаются при первом входе', () async {
    await BudgetService.replaceAll(const {});
    await BudgetService.ensureStarted();
    expect(BudgetService.categories.map((c) => c.name), contains('Инвестиции'));
    expect(BudgetService.categories, hasLength(12));
  });

  test('день выплаты: число и последний день', () {
    expect(const PayDay.day(15).inMonth(2026, 2), 15);
    expect(const PayDay.lastDay().inMonth(2026, 2), 28);
    expect(const PayDay.lastDay().inMonth(2028, 2), 29);
    expect(const PayDay.day(31).inMonth(2026, 11), 30);
  });

  test('сначала пополам и закреплённые, потом авто туда, где свободнее', () async {
    await item('a', 25000);
    await item('b', 3000);
    await item('c', 4500, BudgetSource.half);
    final v = BudgetService.view(y, m);
    // Свободно 40 000 и 15 000. «Пополам» 2 300 + 2 200 → 37 700 и 12 800.
    expect(v.lineFor('c')!.plan, [2300, 2200]);
    expect(v.lineFor('a')!.plan, [25000, 0]);
    expect(v.lineFor('b')!.plan, [0, 3000]);
    expect(v.rest(0), 12700);
    expect(v.rest(1), 9800);
  });

  test('авто делит трату, только если целиком не помещается', () async {
    await item('a', 30000);
    await item('b', 20000);
    final v = BudgetService.view(y, m);
    expect(v.lineFor('a')!.plan, [30000, 0]);
    expect(v.lineFor('b')!.plan, [5000, 15000]);
  });

  test('с аванса — целиком, даже если не хватает', () async {
    await item('a', 20000, BudgetSource.advance);
    final v = BudgetService.view(y, m);
    expect(v.lineFor('a')!.plan, [0, 20000]);
    expect(v.rest(1), -5000);
  });

  test('одна трата на категорию: повторная заменяет', () async {
    await item('a', 3000);
    await item('a', 5000);
    final v = BudgetService.view(y, m);
    expect(v.lines.where((l) => l.category.id == 'a'), hasLength(1));
    expect(v.lineFor('a')!.planTotal, 5000);
  });

  test('убрать трату вместе с отметками и вернуть', () async {
    await item('a', 3000);
    await BudgetService.markLeft(y, m, 'a');
    final before = BudgetService.monthData(y, m)!;
    await BudgetService.removeItem(y, m, 'a');
    expect(BudgetService.view(y, m).lineFor('a'), isNull);
    await BudgetService.restoreMonth(before);
    expect(BudgetService.view(y, m).lineFor('a')!.doneTotal, 3000);
  });

  test('после отметки авто не перекладывает трату', () async {
    await item('a', 5000);
    await BudgetService.markLeft(y, m, 'a', payout: 0);
    await BudgetService.saveMonth(
      year: y,
      month: m,
      income: [35000, 45000],
      dayOverride: [null, null],
      living: 30000,
      extras: const [],
    );
    expect(BudgetService.view(y, m).lineFor('a')!.plan, [5000, 0]);
    await BudgetService.clearCell(y, m, 'a', 0);
    // Снятие отметки не стирает снимок, сохранённый перед изменением дохода.
    expect(BudgetService.view(y, m).lineFor('a')!.plan, [5000, 0]);
    // Явно выбрали «Авто» после снятия отметки — можно пересчитать эту строку.
    await BudgetService.setItem(y, m, 'a', const BudgetItem(amount: 5000), reallocateAuto: true);
    expect(BudgetService.view(y, m).lineFor('a')!.plan, [0, 5000]);
  });

  test('ручная пара сохраняет копейки, сумму, отметки и повторное редактирование', () async {
    await BudgetService.setItem(y, m, 'a', BudgetItem.manual(1234.567, 789.12));
    var line = BudgetService.view(y, m).lineFor('a')!;
    expect(line.source, BudgetSource.manual);
    expect(line.basePlan, [1234.57, 789.12]);
    expect(line.plan, line.basePlan);
    expect(line.item!.amount, 2023.69);
    expect(BudgetItem.manual(1.005, 0).amount, 1.01);
    final entryId = await BudgetService.addEntry(y, m, 'a', 0, 500, date: DateTime(y, m, 2));
    await BudgetService.setItem(y, m, 'a', BudgetItem.manual(2200.15, 450.25));
    line = BudgetService.view(y, m).lineFor('a')!;
    expect(line.plan, [2200.15, 450.25]);
    expect(line.item!.amount, 2650.4);
    expect(line.done, [500, 0]);
    expect(BudgetService.monthData(y, m)!.entries.single.id, entryId);
    expect(BudgetService.monthData(y, m)!.entries.single.date, DateTime(y, m, 2));

    // Реальное повторное открытие Hive, а не только расчёт в памяти.
    await Hive.close();
    Hive.init(hiveDir.path);
    await BudgetService.init();
    line = BudgetService.view(y, m).lineFor('a')!;
    expect(line.plan, [2200.15, 450.25]);
    expect(line.done, [500, 0]);
    expect(line.item!.manualSplit, [2200.15, 450.25]);
    expect(line.item!.toJson()['p'], [2200.15, 450.25]);
  });

  test('ручной ноль допустим в каждой ячейке и не превращается в авто', () async {
    await BudgetService.setItem(y, m, 'a', BudgetItem.manual(0, 150.25));
    expect(BudgetService.view(y, m).lineFor('a')!.plan, [0, 150.25]);
    await BudgetService.setItem(y, m, 'a', BudgetItem.manual(200.05, 0));
    expect(BudgetService.view(y, m).lineFor('a')!.plan, [200.05, 0]);
    await BudgetService.setItem(y, m, 'a', BudgetItem.manual(0, 0));
    final line = BudgetService.view(y, m).lineFor('a')!;
    expect(line.plan, [0, 0]);
    expect(line.source, BudgetSource.manual);
    expect(line.item!.amount, 0);
    expect(() => BudgetItem.manual(-1, 0), throwsArgumentError);
    expect(() => BudgetItem.manual(double.nan, 0), throwsArgumentError);
    expect(() => BudgetItem.manual(0, double.infinity), throwsArgumentError);
    expect(() => BudgetItem.manual(1e17, 0), throwsArgumentError);
    final fallback = BudgetItem.fromJson({'a': 123, 's': 'manual', 'p': ['bad', 1]})!;
    expect(fallback.amount,123);
    expect(fallback.source,BudgetSource.auto);
  });

  test('рост зарплаты, аванса и премий сохраняет старое авто и увеличивает только остаток', () async {
    await item('a', 30000);
    await item('b', 20000);
    final original = BudgetService.view(y, m);
    expect(original.lineFor('a')!.plan, [30000, 0]);
    expect(original.lineFor('b')!.plan, [5000, 15000]);
    Future<void> money(List<double> income, {List<BudgetExtra> extras = const []}) =>
      BudgetService.saveMonth(year: y, month: m, income: income,
          dayOverride: [null, null], living: 30000, extras: extras);
    await money([120000, 45000]);
    var v = BudgetService.view(y, m);
    expect(v.lineFor('a')!.plan, original.lineFor('a')!.plan);
    expect(v.lineFor('b')!.plan, original.lineFor('b')!.plan);
    expect(v.rest(0), original.rest(0) + 50000);
    expect(v.rest(1), original.rest(1));
    expect(v.data.autoPlan['b'], [5000, 15000]);
    expect(v.data.locked, isEmpty);
    await money([120000, 75000], extras: const [
      BudgetExtra(id: 'e0', name: 'Премия', day: 15, amount: 10000, payout: 0),
      BudgetExtra(id: 'e1', name: 'Возврат', day: 28, amount: 2000, payout: 1),
    ]);
    v = BudgetService.view(y, m);
    expect(v.lineFor('a')!.plan, [30000, 0]);
    expect(v.lineFor('b')!.plan, [5000, 15000]);
    expect(v.rest(0), original.rest(0) + 60000);
    expect(v.rest(1), original.rest(1) + 32000);
    final dump = BudgetService.exportAll();
    await BudgetService.replaceAll(dump);
    expect(BudgetService.view(y, m).lineFor('b')!.plan, [5000, 15000]);
    await Hive.close();
    Hive.init(hiveDir.path);
    await BudgetService.init();
    expect(BudgetService.view(y, m).lineFor('b')!.plan, [5000, 15000]);
    expect(BudgetService.view(y, m).data.autoPlan['a'], [30000, 0]);
    await item('c', 7000);
    v = BudgetService.view(y, m);
    expect(v.lineFor('a')!.plan, [30000, 0]);
    expect(v.lineFor('b')!.plan, [5000, 15000]);
    expect(v.lineFor('c')!.planTotal, 7000);
  });

  test('явное авто пересчитывает только выбранную неотмеченную строку', () async {
    await item('a', 30000);
    await item('b', 20000);
    final entry = await BudgetService.addEntry(y, m, 'a', 0, 1000);
    await BudgetService.saveMonth(year: y, month: m, income: [150000, 45000],
        dayOverride: [null, null], living: 30000, extras: []);
    await BudgetService.setItem(y, m, 'b', const BudgetItem(amount: 20000), reallocateAuto: true);
    final v = BudgetService.view(y, m);
    expect(v.lineFor('a')!.plan, [30000, 0]);
    expect(v.lineFor('a')!.done, [1000, 0]);
    expect(v.lineFor('b')!.plan, [20000, 0]);
    expect(v.data.entries.single.id, entry);
    expect(v.data.locked['a'], [30000, 0]);
  });

  test('старый v2 бюджет с переносами сохраняет базу отдельно от видимых ячеек', () async {
    final raw = BudgetService.exportAll();
    raw['m:${BudgetService.monthKey(y, m)}'] = jsonEncode({
      'v': 2, 'y': y, 'm': m, 'fl': true, 'i': [70000,45000],
      'l': 30000, 'it': {
        'a': {'a':30000,'s':'auto'},
        'b': {'a':10000,'s':'auto'},
      },
      'c': {'a':[2000,1000]}, 'mv': {'a':[500,250]},
      'e': [
        {'id':'old-entry','c':'b','p':1,'a':500,'d':DateTime(y,m,1).toIso8601String()},
      ],
      'k': {'b':[0,10000]},
    });
    await BudgetService.replaceAll(raw);
    final before = BudgetService.view(y, m);
    final a = before.lineFor('a')!;
    final b = before.lineFor('b')!;
    expect(a.plan, [a.basePlan[0] + 1500, a.basePlan[1] + 750]);
    expect(before.data.autoPlan, isEmpty);
    await BudgetService.saveMonth(year: y, month: m, income: [70000, 145000],
        dayOverride: [null,null], living: 30000, extras: []);
    final after = BudgetService.view(y, m);
    expect(after.lineFor('a')!.basePlan, a.basePlan);
    expect(after.lineFor('a')!.plan, a.plan);
    expect(after.lineFor('b')!.plan, b.plan);
    expect(after.lineFor('b')!.done, [0,500]);
    expect(after.data.carryIn, before.data.carryIn);
    expect(after.data.moved, before.data.moved);
    expect(after.data.locked, before.data.locked);
    expect(after.data.autoPlan['a'], a.basePlan);
    expect(after.data.entries.single.id, 'old-entry');
    // Ручное редактирование базовой суммы не переписывает переносы.
    await BudgetService.setItem(y, m, 'a', BudgetItem.manual(12000, 8000));
    final edited = BudgetService.view(y, m);
    expect(edited.lineFor('a')!.basePlan, [12000, 8000]);
    expect(edited.lineFor('a')!.plan, [13500, 8750]);
    expect(edited.data.carryIn, before.data.carryIn);
    expect(edited.data.moved, before.data.moved);
  });

  test('ручной план и сохранённое авто дополняются остатком без перемещения прежних ячеек', () async {
    await BudgetService.setItem(y, m, 'a', BudgetItem.manual(1000,2000));
    await BudgetService.addToItem(y, m, 'a', 500);
    expect(BudgetService.view(y,m).lineFor('a')!.plan, [1500,2000]);
    await item('b', 10000);
    await BudgetService.saveMonth(year: y, month: m, income: [70000, 145000],
        dayOverride: [null,null], living: 30000, extras: []);
    final before = BudgetService.view(y,m).lineFor('b')!.plan;
    await BudgetService.addToItem(y,m,'b',500);
    final after = BudgetService.view(y,m).lineFor('b')!;
    expect(after.plan, [before[0], before[1]+500]);
    expect(after.planTotal, 10500);
    expect(after.source, BudgetSource.auto);
    expect(BudgetService.view(y,m).lineFor('a')!.plan, [1500,2000]);
    await BudgetService.copyMonth((y,m),(nextY,nextM));
    expect(BudgetService.view(nextY,nextM).lineFor('a')!.plan,[1500,2000]);
  });

  test('передача в следующий месяц сохраняет прежний авто-план и его отметки', () async {
    await item('a', 5000, BudgetSource.half);
    await BudgetService.saveMonth(year: nextY, month: nextM, income: [70000,45000],
        dayOverride: [null,null], living: 30000, extras: []);
    await BudgetService.setItem(nextY,nextM,'b',const BudgetItem(amount: 30000));
    await BudgetService.setItem(nextY,nextM,'c',const BudgetItem(amount: 20000));
    final before = BudgetService.view(nextY,nextM);
    await BudgetService.moveToNext(y,m,'a');
    var next = BudgetService.view(nextY,nextM);
    expect(next.lineFor('b')!.basePlan,before.lineFor('b')!.basePlan);
    expect(next.lineFor('c')!.basePlan,before.lineFor('c')!.basePlan);
    expect(next.lineFor('a')!.carryTotal,5000);
    await BudgetService.undoMove(y,m,'a');
    next = BudgetService.view(nextY,nextM);
    expect(next.lineFor('b')!.plan,before.lineFor('b')!.plan);
    expect(next.lineFor('c')!.plan,before.lineFor('c')!.plan);
    expect(next.lineFor('a'),isNull);
  });

  test('перенос на следующий месяц не заполняет его', () async {
    await item('a', 5000, BudgetSource.half);
    await BudgetService.markLeft(y, m, 'a', payout: 0);
    await BudgetService.moveToNext(y, m, 'a');
    expect(BudgetService.view(y, m).lineFor('a')!.planTotal, 2500);
    final next = BudgetService.view(nextY, nextM);
    expect(next.filled, isFalse);
    expect(next.lineFor('a')!.carryTotal, 2500);
    await BudgetService.undoMove(y, m, 'a');
    expect(BudgetService.view(y, m).lineFor('a')!.planTotal, 5000);
    expect(BudgetService.monthData(nextY, nextM), isNull);
  });

  test('будущий месяц пустой, копирование переносит доходы и траты без отметок', () async {
    await item('a', 4000);
    await BudgetService.markLeft(y, m, 'a');
    expect(BudgetService.view(nextY, nextM).filled, isFalse);
    await BudgetService.copyMonth((y, m), (nextY, nextM));
    final next = BudgetService.view(nextY, nextM);
    expect(next.filled, isTrue);
    expect(next.data.income, [70000, 45000]);
    expect(next.lineFor('a')!.planTotal, 4000);
    expect(next.doneTotal, 0);
  });

  test('сброс месяца делает его пустым', () async {
    await item('a', 4000);
    await BudgetService.markLeft(y, m, 'a');
    await BudgetService.resetMonth(y, m);
    final v = BudgetService.view(y, m);
    expect(v.filled, isFalse);
    expect(v.lines, isEmpty);
    expect(v.data.income, [0, 0]);
  });

  test('отложить всё с выплаты', () async {
    await item('a', 3000, BudgetSource.half);
    await item('b', 2000, BudgetSource.salary);
    final ids = await BudgetService.markAllPayout(y, m, 0);
    expect(ids, hasLength(2));
    final v = BudgetService.view(y, m);
    expect(v.doneFor(0), 3500);
    expect(v.doneFor(1), 0);
  });

  test('нераспределённое добавляется к трате', () async {
    await item('a', 1000);
    await BudgetService.addToItem(y, m, 'a', 2000);
    await BudgetService.addToItem(y, m, 'b', 500);
    final v = BudgetService.view(y, m);
    expect(v.lineFor('a')!.planTotal, 3000);
    expect(v.lineFor('b')!.planTotal, 500);
  });

  test('старый формат переводится в траты месяца', () async {
    final dump = <String, String>{
      'cats': jsonEncode([
        {'id': 'x', 'n': 'Отпуск', 'e': '•', 'm': 'monthly', 'a': 5000, 's': 'half'},
        {'id': 'z', 'n': 'Зал', 'e': '•', 'm': 'monthly', 'a': 0, 's': 'auto'},
      ]),
      'm:${BudgetService.monthKey(y, m)}': jsonEncode({
        'y': y,
        'm': m,
        'i': [70000, 45000],
        'l': 30000,
        'a': {'z': 3000},
        'e': [],
      }),
      'm:${BudgetService.monthKey(prevY, prevM)}': jsonEncode({
        'y': prevY,
        'm': prevM,
        'i': [70000, 45000],
        'l': 30000,
        'f': {
          'x': [1000, 1500],
        },
        'e': [],
      }),
    };
    await BudgetService.replaceAll(dump);
    final cur = BudgetService.view(y, m);
    expect(cur.filled, isTrue);
    expect(cur.lineFor('x')!.source, BudgetSource.half);
    expect(cur.lineFor('x')!.planTotal, 5000);
    expect(cur.lineFor('z')!.planTotal, 3000);
    final prev = BudgetService.view(prevY, prevM);
    expect(prev.lineFor('x')!.plan, [1000, 1500]);
    expect(BudgetService.category('x')!.name, 'Отпуск');
  });
}
