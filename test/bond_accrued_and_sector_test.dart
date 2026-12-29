import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:invest_tracker/design/app_theme.dart';
import 'package:invest_tracker/design/fields.dart';
import 'package:invest_tracker/design/trade_price_input.dart';
import 'package:invest_tracker/models/income.dart';
import 'package:invest_tracker/models/purchase.dart';
import 'package:invest_tracker/screens/ticker_detail_screen.dart';
import 'package:invest_tracker/services/analytics_service.dart';
import 'package:invest_tracker/services/appearance_service.dart';
import 'package:invest_tracker/services/backup_crypto_service.dart';
import 'package:invest_tracker/services/backup_service.dart';
import 'package:invest_tracker/services/bond_price.dart';
import 'package:invest_tracker/services/broker_import_service.dart';
import 'package:invest_tracker/services/budget_service.dart';
import 'package:invest_tracker/services/currency_service.dart';
import 'package:invest_tracker/services/dividend_history_service.dart';
import 'package:invest_tracker/services/goal_service.dart';
import 'package:invest_tracker/services/favorites_service.dart';
import 'package:invest_tracker/services/logo_service.dart';
import 'package:invest_tracker/services/iis_service.dart';
import 'package:invest_tracker/services/manual_price_service.dart';
import 'package:invest_tracker/services/moex_service.dart';
import 'package:invest_tracker/services/moex_sync_service.dart';
import 'package:invest_tracker/services/online_price_service.dart';
import 'package:invest_tracker/services/online_settings_service.dart';
import 'package:invest_tracker/services/portfolio_service.dart';
import 'package:invest_tracker/services/profit_breakdown_service.dart';
import 'package:invest_tracker/services/sector_service.dart';
import 'package:invest_tracker/services/storage_service.dart';
import 'package:invest_tracker/services/tax_service.dart';
import 'package:invest_tracker/services/theme_service.dart';
import 'package:invest_tracker/services/tour_service.dart';
import 'package:invest_tracker/widgets/trade_edit_sheet.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  final day1 = DateTime(2026, 1, 2);
  final day2 = DateTime(2026, 1, 3);
  final day3 = DateTime(2026, 1, 4);
  const ticker = 'BOND_TEST';

  Purchase bond(String id, double qty, double price, double fee, {
    double? nkd, bool? inPrice, DateTime? date, String currency = 'RUB',
    bool isSell = false, String? note, String t = ticker, String? sector,
  }) => Purchase(id: id, date: date ?? day1, ticker: t, name: t,
      type: AssetType.bond, quantity: qty, pricePerUnit: price, fee: fee,
      accruedInterest: nkd, accruedInPrice: inPrice, currency: currency,
      isSell: isSell, note: note, sector: sector);

  setUpAll(() async {
    dir = await Directory.systemTemp.createTemp('invest_accrued_test');
    Hive.init(dir.path);
    FlutterSecureStorage.setMockInitialValues({});
    StorageService.registerAdapters();
    await PortfolioService.init();
    if (PortfolioService.list.isEmpty) await PortfolioService.create('НКД тест');
    await StorageService.init();
    await SectorService.init();
    await CurrencyService.init();
    await ManualPriceService.init();
    await OnlineSettingsService.init();
    await OnlinePriceService.init();
    await OnlineSettingsService.setEnabled(false);
    await TaxService.init();
    await ThemeService.init();
    await TourService.init();
    await FavoritesService.init();
    await LogoService.init();
    await AppearanceService.init();
    await GoalService.init();
    await IisService.init();
    await BudgetService.init();
    await DividendHistoryService.init();
    await BackupCryptoService.init();
  });

  setUp(() async {
    await StorageService.replaceFinancialData(
      deposits: const [], purchases: const [], incomes: const [], plans: const []);
    await SectorService.replaceFor(PortfolioService.activeId, [], {});
    await ManualPriceService.clear(ticker);
    await ManualPriceService.clear('SBER_TEST');
    await OnlinePriceService.clear();
    await OnlineSettingsService.setEnabled(false);
  });

  tearDownAll(() async {
    await Hive.close();
    await dir.delete(recursive: true);
  });

  test('пример пользователя: чистая средняя 7500, расходы 75350, стоимость 77200, прибыль 3650', () async {
    final a = bond('a', 5, 7500, 200, nkd: 200, inPrice: false);
    final b = bond('b', 3, 7510, 0, nkd: 30, inPrice: true, date: day2);
    final c = bond('c', 2, 7560, 0, nkd: 120, inPrice: true, date: day3);
    for (final p in [a, b, c]) {
      await StorageService.addPurchase(p);
      expect(p.brokerCommission, 0);
    }
    await StorageService.addIncome(Income(id: 'coupon', date: day3,
      ticker: ticker, name: ticker, type: IncomeType.coupon, amountGross: 1800));
    await OnlineSettingsService.setEnabled(true);
    await OnlinePriceService.saveAll({ticker: MoexQuote(
      ticker: ticker, shortName: ticker, price: 7720, bondPrice: const BondPrice(7700, 20, false),
      sourceField: 'LAST', board: 'TQOD', market: 'bonds', fetchedAt: DateTime.now())});
    final h = AnalyticsService.currentHoldings()[ticker]!;
    expect(h.qty, 10);
    expect(h.avgCost, 7500);
    expect(h.allInAvgCost, 7535);
    expect(h.costBasisRub, 75350);
    expect(h.valueRub, 77200);
    expect(h.accruedValueRub, 200);
    expect(h.knownCleanValueRub, 77000);
    expect(AnalyticsService.totalInvested(), 75350);
    expect(AnalyticsService.profitForPeriod(PeriodFilter.all), 3650);
    expect(3650 / h.costBasisRub * 100, closeTo(4.84406, .001));
    final parts = ProfitBreakdownService.forPeriod(PeriodFilter.all);
    expect(parts.feesAndAccrued, 150);
    expect(parts.priceGrowth, 2000);
    expect(parts.total, 3650);
    expect(parts.priceGrowth + parts.coupons - parts.feesAndAccrued - parts.tax, closeTo(parts.total, .001));
  });

  test('при неизменной чистой цене остаточный НКД меняет общий результат, но не рост цен', () async {
    await StorageService.addPurchase(bond('buy', 1, 7500, 0, nkd: 0, inPrice: false));
    await OnlineSettingsService.setEnabled(true);
    MoexQuote quote(double accrued, {bool estimated = false}) => MoexQuote(
      ticker: ticker, shortName: ticker, price: 7500 + accrued,
      bondPrice: BondPrice(7500, accrued, estimated), sourceField: 'LAST', board: 'TQOD',
      market: 'bonds', fetchedAt: DateTime.now());
    await OnlinePriceService.saveAll({ticker: quote(40)});
    final h = AnalyticsService.currentHoldings()[ticker]!;
    expect(h.valueRub, 7540);
    expect(h.knownCleanValueRub, 7500);
    expect(h.accruedValueRub, 40);
    final parts = ProfitBreakdownService.forPeriod(PeriodFilter.all);
    expect(parts.priceGrowth, 0);
    expect(parts.feesAndAccrued, -40);
    expect(parts.total, 40);
    // Кэш сохраняет ту же разбивку после повторного открытия Hive.
    await Hive.box<String>(OnlinePriceService.boxName).close();
    await OnlinePriceService.init();
    expect(OnlinePriceService.get(ticker)!.accruedRubPerUnit, 40);
    // Новый расчётный НКД не объявляется точным и не наследует старый.
    await OnlinePriceService.saveAll({ticker: quote(50, estimated: true)});
    expect(OnlinePriceService.get(ticker)!.accruedRubPerUnit, isNull);
    expect(AnalyticsService.currentHoldings()[ticker]!.accruedValueRub, isNull);
    final old = OnlinePrice.fromJson({'rubWithAccrued': true, 'p': 7540,
      't': DateTime.now().toIso8601String(), 'b': 'TQOD'});
    expect(old!.accruedRubPerUnit, isNull);
  });

  test('начало периода берёт только собственную известную разбивку исторической точки', () async {
    final start = AnalyticsService.periodStart(PeriodFilter.month1)!;
    final before = start.subtract(const Duration(days: 3));
    await StorageService.addPurchase(bond('buy', 1, 7515, 0,
        nkd: 15, inPrice: true, date: before));
    await ManualPriceService.setAt(ticker, before, 7515, accruedPerUnit: 15);
    await OnlineSettingsService.setEnabled(true);
    await OnlinePriceService.saveAll({ticker: MoexQuote(
      ticker: ticker, shortName: ticker, price: 7540,
      bondPrice: const BondPrice(7500, 40, false), sourceField: 'LAST', board: 'TQOD',
      market: 'bonds', fetchedAt: DateTime.now())});
    final opening = AnalyticsService.holdingsAt(date: start)[ticker]!;
    expect(opening.valueRub, 7515);
    expect(opening.accruedValueRub, 15);
    expect(opening.knownCleanValueRub, 7500);
    final change = ProfitBreakdownService.forPeriod(PeriodFilter.month1);
    expect(change.priceGrowth, 0);
    expect(change.feesAndAccrued, -25);
    expect(change.total, 25);
    // Явная ручная цена без разбивки не получает НКД от совпавшей сделки/котировки.
    await ManualPriceService.setAt(ticker, before, 7515);
    final unknown = AnalyticsService.holdingsAt(date: start)[ticker]!;
    expect(unknown.accruedValueRub, isNull);
    expect(unknown.knownCleanValueRub, isNull);
    expect(unknown.valueRub, 7515);
    final still = ProfitBreakdownService.forPeriod(PeriodFilter.month1);
    expect(still.total, 25);
    expect(still.priceGrowth - still.feesAndAccrued, 25);
  });

  test('комиссия и НКД в двух источниках не удваиваются, частичная продажа и повторная покупка', () async {
    final a = bond('a', 2, 1000, 25, nkd: 20, inPrice: false);
    final b = bond('b', 3, 1030, 15, nkd: 90, inPrice: true, date: day2);
    expect(a.cleanTradeAmount, 2000);
    expect(a.brokerCommission, 5);
    expect(a.dirtyPricePerUnit, 1010);
    expect(a.settlementAmount, 2025);
    expect(b.cleanTradeAmount, 3000);
    expect(b.brokerCommission, 15);
    expect(b.settlementAmount, 3105);
    await StorageService.addPurchase(a);
    await StorageService.addPurchase(b);
    final sale = bond('sale', 2, 1100, -30, nkd: 40, inPrice: false, date: day3, isSell: true);
    expect(sale.brokerCommission, 10);
    expect(sale.settlementAmount, 2230);
    expect(sale.dirtyPricePerUnit, 1120);
    await StorageService.addPurchase(sale);
    final h = AnalyticsService.currentHoldings()[ticker]!;
    expect(h.qty, 3);
    expect(h.avgCost, 1000);
    expect(h.allInAvgCost, 1026);
    expect(h.costBasisRub, closeTo(3078, .001));
    expect(h.valueRub, 3360);
    expect(AnalyticsService.totalRealizedPnlRub(), closeTo(178, .001));
    await StorageService.addPurchase(bond('rebuy', 1, 1150, 3, nkd: 10, inPrice: true,
      date: day3.add(const Duration(days: 1))));
    final after = AnalyticsService.currentHoldings()[ticker]!;
    expect(after.qty, 4);
    expect(after.avgCost, 1035);
    expect(after.costBasisRub, closeTo(4231, .001));
  });

  test('валютная облигация: чистая средняя именно в ₽ по курсам покупок', () async {
    await CurrencyService.setRateAt('USD', day1, 80);
    await CurrencyService.setRateAt('USD', day2, 90);
    await StorageService.addPurchase(bond('a', 1, 101, .1,
      nkd: 1, inPrice: true, currency: 'USD'));
    await StorageService.addPurchase(bond('b', 1, 100, 2.2,
      nkd: 2, inPrice: false, currency: 'USD', date: day2));
    final h = AnalyticsService.currentHoldings()[ticker]!;
    expect(h.avgCost, 8500);
    expect(h.allInAvgCost, closeTo(101.65, 1e-8));
    expect(h.costBasisRub, closeTo(101.1 * 80 + 102.2 * 90, 1e-8));
  });

  test('старый импорт уже хранит чистую цену, а неизвестную ручную сделку не корректируем', () async {
    final oldImport = bond('old-import', 2, 7500, 47, note: 'Импорт из отчёта брокера');
    final unknown = bond('unknown', 1, 7540, 5, date: day2);
    expect(oldImport.accruedInterest, isNull);
    expect(oldImport.cleanTradeAmount, 15000);
    expect(oldImport.brokerCommission, isNull);
    expect(unknown.cleanTradeAmount, isNull);
    await StorageService.addPurchase(oldImport);
    await StorageService.addPurchase(unknown);
    final h = AnalyticsService.currentHoldings()[ticker]!;
    expect(h.avgCost, closeTo((15000 + 7545) / 3, .0001));
    expect(h.costBasisRub, 22592);
  });

  test('снимок точного НКД связан с неизменённой автоподстановкой, датой, бумагой и валютой', () {
    final fetched = DateTime.utc(2026, 12, 28, 21, 5);
    final tradeDay = DateTime(2026, 12, 29);
    MoexQuote quote({bool estimated = false}) => MoexQuote(
      ticker: ticker, shortName: ticker, price: 7540, bondPrice: BondPrice(7500, 40, estimated),
      sourceField: 'LAST', board: 'TQOD', market: 'bonds', fetchedAt: fetched);
    final input = TradePriceInput();
    String displayed = input.fill(7540, type: AssetType.bond, quote: quote());
    double? accrued({DateTime? date, String t = ticker, String currency = 'RUB', double q = 3}) =>
        input.accruedInterestFor(displayed, type: AssetType.bond, ticker: t,
            currency: currency, date: date ?? tradeDay, quantity: q);
    expect(accrued(), 120);
    expect(accrued(date: DateTime(2026, 12, 28)), isNull);
    expect(accrued(t: 'OTHER'), isNull);
    expect(accrued(currency: 'USD'), isNull);
    input.userEdited();
    expect(accrued(), isNull);
    displayed = input.fill(7540, type: AssetType.bond, quote: quote(estimated: true));
    expect(accrued(), isNull);
    displayed = input.fill(7540, type: AssetType.bond);
    expect(accrued(), isNull);
    displayed = input.fill(7540 / 80, type: AssetType.bond, quote: quote(), currency: 'USD', rubRate: 80);
    expect(accrued(currency: 'USD'), 1.5);
    expect(input.read(displayed), 7540 / 80);
  });

  test('новый импорт отчёта ВТБ: НКД выделен из суммы, знаки покупки/продажи точные, повтор без дублей', () async {
    const rows = [
      ['Заключенные в отчетном периоде сделки'],
      ['Наименование ценной бумаги','Дата и время заключения','Вид сделки','Количество','Валюта расч','Сумма сделки','НКД по сделке','Комиссия Банка за расч','Комиссия Банка за заключ'],
      ['Сбербанк облигации, RU000A105EX7','2026-01-02 10:00:00','Покупка','2','RUB','15080','80','4','1'],
      ['Сбербанк облигации, RU000A105EX7','2026-01-03 10:00:00','Продажа','1','RUB','7545','45','2','1'],
      ['Завершенные в отчетном периоде сделки'],
    ];
    final xml = '<worksheet><sheetData>${[
      for (int r = 0; r < rows.length; r++)
        '<row r="${r+1}">${[
          for (int c = 0; c < rows[r].length; c++)
            '<c r="${String.fromCharCode(65+c)}${r+1}" t="inlineStr"><is><t>${rows[r][c]}</t></is></c>'
        ].join()}</row>'
    ].join()}</sheetData></worksheet>';
    final bytes = utf8.encode(xml);
    final archive = Archive()..addFile(ArchiveFile('xl/worksheets/sheet1.xml', bytes.length, bytes));
    final result = BrokerImportService.parse(Broker.vtb, Uint8List.fromList(ZipEncoder().encode(archive)!));
    expect(result.trades, hasLength(2));
    expect(result.trades.first.accruedInterest, 80);
    expect(result.trades.first.pricePerUnit, 7500);
    expect(result.trades.first.fee, 85);
    expect(result.trades.last.accruedInterest, 45);
    expect(result.trades.last.pricePerUnit, 7500);
    expect(result.trades.last.fee, -42);
    expect((await BrokerImportService.apply(result)).trades, 2);
    final saved = StorageService.purchases.toList()..sort((a,b) => a.date.compareTo(b.date));
    expect(saved.first.accruedInPrice, false);
    expect(saved.first.brokerCommission, 5);
    expect(saved.first.settlementAmount, 15085);
    expect(saved.last.brokerCommission, 3);
    expect(saved.last.settlementAmount, 7542);
    expect((await BrokerImportService.apply(result)).duplicates, 2);
    expect(StorageService.purchases, hasLength(2));
    expect(AnalyticsService.currentHoldings()['RU000A105EX7']!.avgCost, 7500);
  });

  test('новый импорт Сбера: отдельный НКД и fee, включая продажу', () async {
    const html = '''
      <html><body>
      <table><tr><td>Наименование</td><td>Код</td><td>ISIN ценной бумаги</td><td>Эмитент</td><td>Вид, Категория, Тип, иная информация</td></tr>
      <tr><td>Тестовая облигация</td><td>RU000A105EX7</td><td>RU000A105EX7</td><td>Сбер</td><td>Облигация</td></tr></table>
      <table><tr><td>Дата заключения</td><td>Время заключения</td><td>Наименование ЦБ</td><td>Код ЦБ</td><td>Валюта</td><td>Вид</td><td>Количество, шт.</td><td>Сумма</td><td>НКД</td><td>Комиссия Брокера</td><td>Комиссия Биржи</td><td>Номер сделки</td></tr>
      <tr><td>02.01.2026</td><td>10:00:00</td><td>Тестовая облигация</td><td>RU000A105EX7</td><td>RUB</td><td>Покупка</td><td>2</td><td>15000</td><td>80</td><td>4</td><td>1</td><td>1</td></tr>
      <tr><td>03.01.2026</td><td>10:00:00</td><td>Тестовая облигация</td><td>RU000A105EX7</td><td>RUB</td><td>Продажа</td><td>1</td><td>7500</td><td>45</td><td>2</td><td>1</td><td>2</td></tr>
      </table></body></html>''';
    final result = BrokerImportService.parse(Broker.sber, Uint8List.fromList(utf8.encode(html)));
    expect(result.trades.map((t) => t.accruedInterest), [80,45]);
    expect((await BrokerImportService.apply(result)).trades, 2);
    final saved = StorageService.purchases.toList()..sort((a,b) => a.date.compareTo(b.date));
    expect(saved.first.settlementAmount, 15085);
    expect(saved.last.settlementAmount, 7542);
    expect(saved.first.brokerCommission, 5);
    expect(saved.last.brokerCommission, 3);
    expect(AnalyticsService.currentHoldings()['RU000A105EX7']!.avgCost, 7500);
  });

  test('Hive, копия и реальный экспорт/импорт бэкапа сохраняют отдельный НКД и денежные поля', () async {
    final a = bond('exact', 2, 7540.12345, 6, nkd: 80, inPrice: true);
    final old = bond('legacy', 1, 7550, 7, date: day2);
    await StorageService.addPurchase(a);
    await StorageService.addPurchase(old);
    expect(a.copy().accruedInterest, 80);
    expect(a.copy().accruedInPrice, true);
    final original = a.settlementAmount;
    await StorageService.reopenBoxesFor(PortfolioService.activeId);
    final restored = StorageService.purchases.firstWhere((p) => p.id == 'exact');
    expect(restored.accruedInterest, 80);
    expect(restored.pricePerUnit, 7540.12345);
    expect(restored.settlementAmount, original);
    await ManualPriceService.setAt(ticker, day1, 7540.12345, accruedPerUnit: 40);
    expect(await BackupService.saveToFolder(dir.path), isNull);
    final file = File('${dir.path}/invest_tracker_autobackup.json');
    final data = jsonDecode(await file.readAsString()) as Map;
    final purchases = (data['portfolios'] as List).first['purchases'] as List;
    expect(purchases.firstWhere((p) => p['id'] == 'exact')['accruedInterest'], 80);
    expect(purchases.firstWhere((p) => p['id'] == 'legacy').containsKey('accruedInterest'), false);
    await BackupService.importFromFilePath(file.path);
    final again = StorageService.purchases.firstWhere((p) => p.id == 'exact');
    expect(again.accruedInterest, 80);
    expect(again.accruedInPrice, true);
    expect(again.settlementAmount, original);
    expect(ManualPriceService.pointAt(ticker, day1)!.accruedPerUnit, 40);
    expect(StorageService.purchases.firstWhere((p) => p.id == 'legacy').accruedInterest, isNull);
  });

  test('сектор: старые присвоения и список автоматически объединяются без потери отраслей', () async {
    final id = PortfolioService.activeId;
    final name = id == PortfolioService.defaultId ? 'sectors' : 'sectors_$id';
    final box = Hive.box<String>(name);
    await box.put('_custom_list', jsonEncode(['Корп. облигации', 'Корпоративные облигации', 'ОФЗ', 'Нефть и газ']));
    await box.put('SIBUR_TEST', 'корп.  облигации');
    await SectorService.reopenBoxFor(id);
    expect(SectorService.manualSectorFor('SIBUR_TEST'), SectorService.corporateBonds);
    expect(Hive.box<String>(name).get('SIBUR_TEST'), SectorService.corporateBonds);
    expect(SectorService.customSectors, [SectorService.corporateBonds, 'ОФЗ', 'Нефть и газ']);
    expect(SectorService.allAvailableSectors.where((s) => s == SectorService.corporateBonds), hasLength(1));
    expect(SectorService.allAvailableSectors, isNot(contains('Корп. облигации')));
    expect(SectorService.sectorFor('RU000A105EX7'), SectorService.corporateBonds);
    SectorService.setExchangeSectors({'AUTO_TEST': 'Корпоративные облигации'});
    await StorageService.addPurchase(bond('manual', 1, 1000, 0, t: 'SIBUR_TEST', sector: 'Корп. облигации'));
    await StorageService.addPurchase(bond('auto', 1, 2000, 0, t: 'AUTO_TEST', sector: 'Корпоративные облигации'));
    expect(AnalyticsService.currentValueBySector(), {SectorService.corporateBonds: 3000});
    expect(AnalyticsService.investedBySector(), {SectorService.corporateBonds: 3000});
    expect(AnalyticsService.filterPurchases(PeriodFilter.all, sector: 'Корп. облигации'), hasLength(2));
    await SectorService.assignSector('SIBUR_TEST', 'Корп. облигации');
    await SectorService.reopenBoxFor(id);
    expect(SectorService.sectorFor('SIBUR_TEST'), SectorService.corporateBonds);
    await SectorService.replaceFor('secondary-test', ['КОРП ОБЛИГАЦИИ','ОФЗ'], {'B': 'Корп. облигации'});
    final secondary = await SectorService.readFor('secondary-test');
    expect(secondary.custom, [SectorService.corporateBonds,'ОФЗ']);
    expect(secondary.assignments, {'B': SectorService.corporateBonds});
  });

  testWidgets('реальная карточка бумаги → Купить: точная грязная цена, отдельный НКД, чистая средняя', (tester) async {
    final today = DateTime.now();
    final quote = MoexQuote(ticker: ticker, shortName: ticker, price: 7540.12345,
      bondPrice: const BondPrice(7500.12345, 40, false), sourceField: 'LAST',
      board: 'TQOD', market: 'bonds', faceValue: 10000, faceUnit: 'RUB',
      tradingCurrency: 'RUB', fetchedAt: DateTime.utc(today.year, today.month, today.day, 12));
    MoexSyncService.marketSnapshot.value = {ticker: quote};
    addTearDown(() => MoexSyncService.marketSnapshot.value = {});
    tester.view.physicalSize = const Size(390, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(theme: AppTheme.build(Colors.blue, Brightness.dark),
      home: const TickerDetailScreen(ticker: ticker)));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Купить').last);
    await tester.pumpAndSettle();
    final price = tester.widget<EditableText>(find.byWidgetPredicate((w) => w is EditableText && w.controller.text == '7540'));
    expect(price.controller.text, '7540');
    final button = find.text('Записать покупку');
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(button);
      await Future<void>.delayed(const Duration(milliseconds: 150));
    });
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final trade = StorageService.purchases.single;
    expect(trade.quantity, 1);
    expect(trade.pricePerUnit, 7540.12345);
    expect(trade.accruedInterest, 40);
    expect(trade.accruedInPrice, true);
    expect(trade.settlementAmount, 7540.12345);
    expect(ManualPriceService.latestPoint(ticker)!.accruedPerUnit, 40);
    final h = AnalyticsService.currentHoldings()[ticker]!;
    expect(h.avgCost, closeTo(7500.12345, 1e-8));
    expect(h.costBasisRub, closeTo(7540.12345, 1e-8));
    expect(h.accruedValueRub, 40);
    expect(h.knownCleanValueRub, closeTo(7500.12345, 1e-8));
    expect(find.text('Средняя цена'), findsOneWidget);
  });

  testWidgets('правка сделки: заметка сохраняет точную цену и НКД; изменение суммы снимает недоказанную разбивку', (tester) async {
    late Purchase trade;
    await tester.runAsync(() async {
      trade = bond('edit', 2, 7540.12345, 6, nkd: 80, inPrice: true);
      await StorageService.addPurchase(trade);
    });
    final original = trade.settlementAmount;
    tester.view.physicalSize = const Size(390, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(theme: AppTheme.build(Colors.blue, Brightness.dark),
      home: Scaffold(body: Builder(builder: (context) => TextButton(
        child: const Text('Править'),
        onPressed: () => showEditTradeSheet(context, trade),
      )))));
    Future<void> open() async {
      await tester.tap(find.text('Править'));
      await tester.pumpAndSettle();
    }
    Finder field(String label) => find.descendant(
      of: find.byWidgetPredicate((w) => w is AppTextField && w.label == label),
      matching: find.byType(TextField));
    Future<void> save() async {
      final button = find.text('Сохранить').last;
      await tester.ensureVisible(button);
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await tester.tap(button);
        await Future<void>.delayed(const Duration(milliseconds: 150));
      });
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }
    await open();
    await tester.ensureVisible(field('Заметка (необязательно)'));
    await tester.enterText(field('Заметка (необязательно)'), 'Проверено');
    await save();
    expect(trade.note, 'Проверено');
    expect(trade.pricePerUnit, 7540.12345);
    expect(trade.settlementAmount, original);
    expect(trade.accruedInterest, 80);
    await open();
    await tester.enterText(field('Сумма всех бумаг'), '15100');
    await save();
    expect(trade.pricePerUnit, 7550);
    expect(trade.accruedInterest, isNull);
    expect(trade.accruedInPrice, isNull);
  });
}
