import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../design/charts.dart';
import '../design/skeleton.dart';
import '../services/appearance_service.dart';
import '../design/fields.dart';
import '../design/format.dart';
import '../design/motion.dart';
import '../design/page_tour.dart';
import '../design/surfaces.dart';
import '../design/tokens.dart';
import '../data/securities.dart';
import '../services/analytics_service.dart';
import '../services/currency_service.dart';
import '../services/favorites_service.dart';
import '../services/market_filter_service.dart';
import '../services/moex_service.dart';
import '../services/moex_sync_service.dart';
import '../services/moex_trading_schedule_service.dart';
import '../services/online_price_service.dart';
import '../services/online_settings_service.dart';
import '../services/storage_service.dart';
import '../widgets/ticker_avatar.dart';
import '../widgets/updated_ago.dart';
import 'home_screen.dart';
import 'ticker_detail_screen.dart';
import 'bond_comparison_screen.dart';

/// Расчётные курсы в компактной строке. Источник/дата доступны в
/// настройках и по долгому нажатию; котировки МБ остаются для графика.
class MarketRatesCard extends StatelessWidget {
  const MarketRatesCard({super.key});

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
    child: ValueListenableBuilder<int>(
      valueListenable: CurrencyService.version,
      builder: (context, _, __) => AppCard(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(
          children: [
            for (final c in CurrencyService.trackedCurrencies) ...[
              Expanded(child: Builder(builder: (context) {
                final info = CurrencyService.currentRateInfo(c);
                final value = info.rate.toStringAsFixed(2).replaceAll('.', ',');
                final details = [
                  '$c: $value ₽',
                  info.source,
                  if (info.effectiveDate != null) Fmt.date(info.effectiveDate!),
                  if (info.stale) 'Не обновлён',
                ].join(' · ');
                return Tooltip(
                  message: details,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 3),
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(c, style: TextStyle(fontSize: 11,
                            fontWeight: FontWeight.w700, color: context.dim)),
                          const SizedBox(width: 4),
                          Text(value, style: TextStyle(fontSize: 14.5,
                            fontWeight: FontWeight.w700,
                            color: info.stale ? AppColors.warning : null)),
                        ],
                      ),
                    ),
                  ),
                );
              })),
              if (c != CurrencyService.trackedCurrencies.last)
                Container(width: 1, height: 18, color: context.hairline),
            ],
          ],
        ),
      ),
    ),
  );
}

/// Все бумаги, которые торгуются на Мосбирже, с котировками. Список приходит
/// из того же цикла обновления, что и цены портфеля, поэтому экран не ходит в
/// сеть отдельно — он просто показывает последний снимок рынка.
class MarketScreen extends StatefulWidget {
  final BondComparisonSources? comparisonSources;

  const MarketScreen({super.key, this.comparisonSources});

  @override
  State<MarketScreen> createState() => _MarketScreenState();
}

class _MarketScreenState extends State<MarketScreen> {
  final _searchCtrl = TextEditingController();
  String _query = '';
  MarketFilter _filter = const MarketFilter();

  // Temporary selection is separate from favorites, purchases and the
  // search/filter state. Map insertion order defines the comparison columns.
  bool _comparisonMode = false;
  bool _comparisonOpen = false;
  final Map<String, MoexQuote> _comparisonSelection = {};
  static String _comparisonKey(String ticker) => ticker.trim().toUpperCase();

  void _beginComparison() => setState(() {
    _comparisonMode = true;
    _comparisonSelection.clear();
  });

  void _cancelComparison() => setState(() {
    _comparisonMode = false;
    _comparisonSelection.clear();
  });

  void _toggleComparison(MoexQuote q) {
    if (!_comparisonMode || !q.isBond) return;
    final id = _comparisonKey(q.ticker);
    if (_comparisonSelection.containsKey(id)) {
      setState(() => _comparisonSelection.remove(id));
    } else if (_comparisonSelection.length < 3) {
      setState(() => _comparisonSelection[id] = q);
    }
  }

  Future<void> _openComparison(List<MoexQuote> currentQuotes) async {
    if (_comparisonOpen || _comparisonSelection.length < 2 || _comparisonSelection.length > 3) return;
    FocusScope.of(context).unfocus();
    final latest = {for (final q in currentQuotes) if (q.isBond) _comparisonKey(q.ticker): q};
    final selected = [for (final e in _comparisonSelection.entries) latest[e.key] ?? e.value];
    // Returning (or pressing «Изменить выбор») leaves the user's selections,
    // scroll, search and filter in place. Removing an issue also updates them.
    _comparisonOpen = true;
    try {
      await Navigator.push(context, AppPageRoute(builder: (_) => BondComparisonScreen(
        quotes: selected,
        sources: widget.comparisonSources,
        onSelectionChanged: (ids) {
          if (mounted) setState(() => _comparisonSelection.removeWhere((key, _) => !ids.contains(key)));
        },
      )));
    } finally {
      _comparisonOpen = false;
    }
  }

  Widget _comparisonAction(List<MoexQuote> quotes) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
    child: SizedBox(
      width: double.infinity,
      child: FilledButton.icon(
        key: const ValueKey('market-comparison-open'),
        style: FilledButton.styleFrom(
          minimumSize: const Size.fromHeight(48),
          backgroundColor: context.accent,
          foregroundColor: context.colors.onPrimary,
        ),
        icon: const Icon(Icons.bar_chart_rounded, size: 19),
        label: Text('Сравнить · ${_comparisonSelection.length}', textAlign: TextAlign.center),
        onPressed: _comparisonSelection.length >= 2 ? () => _openComparison(quotes) : null,
      ),
    ),
  );

  /// Что показываем на графике: индекс МосБиржи или курс валюты.
  String _chartKey = 'IMOEX';
  List<MapEntry<DateTime, double>> _chartPoints = const [];
  bool _chartLoading = false;
  bool _loadingOlder = false;
  String? _chartError;
  ChartRange _range = ChartRange.year;

  /// На дневных свечах время всегда полночь — показывать его незачем.
  bool get _intraday => _range == ChartRange.day || _range == ChartRange.week;

  /// Окно просмотра внутри загруженного отрезка. Дробное — за счёт этого
  /// линия едет плавно, а не прыгает от точки к точке. Данные при листании не
  /// перезапрашиваются: график грузится с запасом вокруг выбранного периода.
  ///
  /// Хранится в ValueNotifier, а не в обычном поле: палец на графике двигает
  /// окно десятки раз в секунду, и setState на каждое движение перестраивал
  /// ВЕСЬ экран биржи вместе со списком бумаг. Теперь на смещение
  /// перерисовывается только сам график.
  final ValueNotifier<double> _viewStartN = ValueNotifier<double>(0);
  int _viewSize = 0;

  double get _viewStart => _viewStartN.value;
  set _viewStart(double v) => _viewStartN.value = v;

  void _panChart(double deltaPoints) {
    final maxStart = (_chartPoints.length - _viewSize).toDouble();
    if (maxStart <= 0) return;
    _viewStartN.value = (_viewStartN.value + deltaPoints).clamp(0.0, maxStart).toDouble();
  }

  Future<List<MapEntry<DateTime, double>>> _fetchChartSegment(
    DateTime from, {
    DateTime? till,
  }) async {
    if (_chartKey == 'IMOEX') {
      return MoexService.fetchCandles(
        engine: 'stock', market: 'index', secId: 'IMOEX', from: from, till: till,
        interval: _range.interval, maxRows: _range.maxRows,
      );
    }
    if (!MoexService.resolvedCurrencySecIds.containsKey(_chartKey)) {
      await MoexService.fetchCurrencyRates();
    }
    final secId = MoexService.resolvedCurrencySecIds[_chartKey];
    if (secId == null) return const [];
    return MoexService.fetchCandles(
      engine: 'currency', market: 'selt', secId: secId, from: from, till: till,
      interval: _range.interval, maxRows: _range.maxRows,
    );
  }

  Future<void> _loadOlderChart() async {
    final span = _range.span;
    if (_loadingOlder || span == null || _chartPoints.isEmpty || _viewStart > _viewSize * 0.25) return;
    _loadingOlder = true;
    final first = _chartPoints.first.key;
    try {
      final older = await _fetchChartSegment(
        first.subtract(span * _range.bufferFactor),
        till: first.subtract(const Duration(seconds: 1)),
      );
      if (!mounted || older.isEmpty) return;
      final existing = _chartPoints.map((e) => e.key).toSet();
      final added = older.where((e) => !existing.contains(e.key)).toList();
      if (added.isEmpty) return;
      setState(() {
        _chartPoints = [...added, ..._chartPoints]..sort((a, b) => a.key.compareTo(b.key));
        _viewStart += added.length;
      });
    } catch (_) {
      // Оставляем уже загруженный участок и повторяем при следующем жесте.
    } finally {
      _loadingOlder = false;
    }
  }

  @override
  void initState() {
    super.initState();
    // Исторический график полезен и после закрытия торгов: автоматически
    // показываем последний доступный IMOEX, не заставляя пользователя
    // запускать обновление вручную. Частый таймер котировок при этом спит.
    if (OnlineSettingsService.enabled) _loadChart();
    // Загрузку могли включить уже после открытия экрана — тогда график должен
    // подтянуться сам, без нажатия обновления.
    OnlineSettingsService.version.addListener(_onOnlineChanged);
  }

  void _onOnlineChanged() {
    if (!mounted) return;
    if (OnlineSettingsService.enabled && _chartPoints.isEmpty && !_chartLoading) {
      _loadChart();
    }
  }

  /// Что сейчас разглядывают на графике — для строки под ним.
  final ValueNotifier<ChartInspection?> _chartInspect = ValueNotifier(null);

  @override
  void dispose() {
    OnlineSettingsService.version.removeListener(_onOnlineChanged);
    _searchCtrl.dispose();
    _viewStartN.dispose();
    _chartInspect.dispose();
    super.dispose();
  }

  /// Тикеры бумаг, которые сейчас в портфеле.
  ///
  /// currentHoldings() проходит по всем сделкам целиком, поэтому результат
  /// держится до следующего изменения данных: экран биржи перестраивается
  /// часто (приход котировок, ввод в поиске), а состав портфеля от этого не
  /// меняется.
  Set<String> _ownedCache = const {};
  int _ownedCacheVersion = -1;

  Set<String> _ownedTickers() {
    final version = StorageService.dataVersion.value;
    if (version != _ownedCacheVersion) {
      _ownedCacheVersion = version;
      _ownedCache = AnalyticsService.currentHoldings().keys.toSet();
    }
    return _ownedCache;
  }

  /// История для графика грузится отдельно от котировок и редко: она меняется
  /// раз в день, тянуть её каждые десять секунд смысла нет.
  /// Запасная загрузка для режима «День»: сегодня может быть выходной или
  /// торги ещё не начались.
  Future<List<MapEntry<DateTime, double>>> _loadDayFallback() async {
    try {
      if (_chartKey == 'IMOEX') {
        return await MoexService.fetchCandles(
          engine: 'stock',
          market: 'index',
          secId: 'IMOEX',
          from: ChartRange.day.fallbackFrom,
          interval: ChartRange.day.interval,
          maxRows: ChartRange.day.maxRows,
        );
      }
      final secId = MoexService.resolvedCurrencySecIds[_chartKey];
      if (secId == null) return const [];
      return await MoexService.fetchCandles(
        engine: 'currency',
        market: 'selt',
        secId: secId,
        from: ChartRange.day.fallbackFrom,
        interval: ChartRange.day.interval,
        maxRows: ChartRange.day.maxRows,
      );
    } catch (_) {
      return const [];
    }
  }

  Future<void> _loadChart() async {
    setState(() {
      _chartLoading = true;
      _chartError = null;
    });
    try {
      final List<MapEntry<DateTime, double>> points;
      if (_chartKey == 'IMOEX') {
        points = await _fetchChartSegment(_range.bufferFrom);
      } else {
        // Инструмент валютной пары определяется по ответу биржи; если его ещё
        // не спрашивали, курс подтянет его заодно.
        if (!MoexService.resolvedCurrencySecIds.containsKey(_chartKey)) {
          await MoexService.fetchCurrencyRates();
        }
        points = await _fetchChartSegment(_range.bufferFrom);
      }
      var result = points;
      if (_range == ChartRange.day && result.isEmpty) {
        result = await _loadDayFallback();
      }

      if (!mounted) return;
      setState(() {
        _chartPoints = result;
        _chartError =
            result.isEmpty ? 'Нет данных за выбранный период' : null;
        // Показываем правый край — свежий период, а слева остаётся запас для
        // листания.
        final window = chartWindowForDates(result.map((e) => e.key).toList(), _range);
        _viewSize = window.size;
        _viewStart = window.start.toDouble();
        _chartLoading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _chartError = 'Нет связи с MOEX. Попробуйте позже';
        _chartLoading = false;
      });
    }
  }


  /// Бумага проходит отбор, если удовлетворяет всем включённым условиям.
  /// Пустой фильтр пропускает всё.
  bool _matchesFilter(MoexQuote q, Set<String> owned) {
    if (_filter.kinds.isNotEmpty) {
      // Паи фондов из основного режима — в «Фонды», а не в «Акции».
      final kind = q.isFund ? MarketKind.funds : MarketKindX.fromBoard(q.board);
      if (kind == null || !_filter.kinds.contains(kind)) return false;
    }
    if (_filter.ownedOnly && !owned.contains(q.ticker)) return false;
    if (_filter.favoritesOnly && !FavoritesService.isFavorite(q.ticker)) return false;

    switch (_filter.currency) {
      case CurrencyMode.rubles:
        if (q.isForeignCurrency) return false;
      case CurrencyMode.foreign:
        if (!q.isForeignCurrency) return false;
      case CurrencyMode.any:
        break;
    }

    // Условия по купону касаются только облигаций — акции они не отсекают.
    if (q.isBond) {
      // Сохранённая цена знает выпуск и режим торгов, но не тип его купона.
      // При явном фильтре не выдаём неизвестный купон за плавающий/постоянный.
      if (q.sourceField == 'cache' && _filter.coupon != CouponMode.any) return false;
      switch (_filter.coupon) {
        case CouponMode.fixed:
          if (q.isFloater) return false;
        case CouponMode.floating:
          if (!q.isFloater) return false;
        case CouponMode.any:
          break;
      }
      if (_filter.couponsPerYear.isNotEmpty) {
        final perYear = q.couponsPerYear;
        if (perYear == null || !_filter.couponsPerYear.contains(perYear)) return false;
      }
      final minYield = _filter.minYield;
      if (minYield != null && (q.yieldPct ?? -1) < minYield) return false;
    } else if (_filter.coupon != CouponMode.any ||
        _filter.couponsPerYear.isNotEmpty ||
        _filter.minYield != null) {
      // Спрашивают про купоны — значит, акции не интересуют.
      return false;
    }

    final minTurnover = _filter.minTurnover;
    if (minTurnover != null && q.turnover < minTurnover) return false;
    return true;
  }

  @override
  Widget build(BuildContext context) {
    return PageTour(
      pageId: 'market',
      steps: const [
        PageTourStep(
          anchor: 'rates',
          title: 'Курсы валют',
          text: 'Приходят с валютного рынка Мосбиржи вместе с котировками. По ним же '
              'пересчитываются Ваши валютные сделки.',
        ),
        PageTourStep(
          anchor: 'chart',
          title: 'Графики',
          text: 'Индекс Мосбиржи и курсы валют за день, неделю, месяц, год, пять лет или всё '
              'время. Палец по графику показывает дату и значение.',
        ),
        PageTourStep(
          anchor: 'search',
          title: 'Поиск и фильтры',
          text: 'Найдите бумагу по тикеру или названию, отфильтруйте по типу. Нажатие на строку '
              'открывает карточку — купить можно прямо оттуда, даже если бумаги у Вас нет.',
        ),
      ],
      child: Scaffold(
      body: SafeArea(
        bottom: false,
        child: ValueListenableBuilder<int>(
          valueListenable: OnlineSettingsService.version,
          builder: (context, _, __) {
            if (!OnlineSettingsService.enabled) {
              return EmptyState(
                icon: Icons.cloud_off_rounded,
                title: 'Загрузка с биржи выключена',
                subtitle: 'Включите её в настройках — и здесь появятся все бумаги Мосбиржи с котировками.',
                action: GradientButton(
                  label: 'Открыть настройки',
                  icon: Icons.tune_rounded,
                  expand: false,
                  onPressed: () => HomeScreen.goToSettings(context),
                ),
              );
            }

            return ValueListenableBuilder<Map<String, MoexQuote>>(
              valueListenable: MoexSyncService.marketSnapshot,
              builder: (context, snapshot, __) {
                final quotes = snapshot.isNotEmpty
                    ? snapshot.values.toList()
                    : OnlinePriceService.all.entries
                        .map((e) => MoexQuote(
                              ticker: e.key,
                              shortName: e.value.shortName,
                              price: e.value.price,
                              sourceField: 'cache',
                              board: e.value.board,
                              market: '',
                              fetchedAt: e.value.fetchedAt,
                            ))
                        .toList();

                return _body(quotes);
              },
            );
          },
        ),
      ),
      ),
    );
  }

  /// Сколько элементов списка занимают карточки над перечнем бумаг.
  static const int _headerCount = 4;

  Widget _body(List<MoexQuote> quotes) {
    // Именно текущие позиции: полностью проданная бумага в портфеле больше
    // не числится. Считается через кэш — обход всех сделок на каждую
    // перерисовку экрана биржи заметно тормозил прокрутку.
    final owned = _ownedTickers();
    final q = _query.trim().toUpperCase();

    final list = quotes.where((e) {
      if (_comparisonMode && !e.isBond) return false;
      if (!_matchesFilter(e, owned)) return false;
      if (q.isEmpty) return true;
      return e.ticker.toUpperCase().contains(q) || e.shortName.toUpperCase().contains(q);
    }).toList();

    list.sort(switch (_filter.sort) {
      MarketSort.turnoverDesc => (a, b) => b.turnover.compareTo(a.turnover),
      MarketSort.yieldDesc => (a, b) => (b.yieldPct ?? -1).compareTo(a.yieldPct ?? -1),
      MarketSort.name => (a, b) => a.ticker.compareTo(b.ticker),
      MarketSort.priceDesc => (a, b) => b.price.compareTo(a.price),
      MarketSort.priceAsc => (a, b) => a.price.compareTo(b.price),
    });

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Биржа', style: Theme.of(context).textTheme.headlineMedium),
                    const SizedBox(height: 2),
                    // Когда пришли котировки — относительным временем: «2 мин
                    // назад» читается быстрее, чем часы с секундами.
                    UpdatedAgo(
                      suffix: () => MoexTradingScheduleService.isTradingSession()
                          ? ' · торги идут'
                          : ' · биржа закрыта',
                    ),
                  ],
                ),
              ),
              ValueListenableBuilder<int>(
                valueListenable: OnlineSettingsService.version,
                builder: (context, _, __) =>
                    OnlineSettingsService.lastError == null
                        ? const SizedBox.shrink()
                        : const _BlinkingConnectionIcon(),
              ),
              IconButton(
                icon: const Icon(Icons.refresh_rounded),
                tooltip: 'Обновить сейчас',
                onPressed: () => MoexSyncService.instance.refreshNow(force: true),
              ),
            ],
          ),
        ),
        Expanded(
          // ListView.builder, а не ListView(children: [...]): строк в списке
          // бумаг тысячи, и обычный ListView создаёт их ВСЕ сразу, даже те,
          // что за экраном. Здесь строятся только видимые.
          // Потянуть вниз — обновить котировки и график.
          child: RefreshIndicator(
            onRefresh: _pullToRefresh,
            child: ListView.builder(
            key: const ValueKey('market-security-list'),
            padding: const EdgeInsets.only(bottom: kListBottomPadding),
            physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
            // Четыре шапки сверху, дальше строки бумаг (или заглушка).
            itemCount: _headerCount + (list.isEmpty ? 1 : list.length),
            itemBuilder: (context, index) {
              switch (index) {
                case 0:
                  return TourSpot(id: 'rates', child: _ratesCard());
                case 1:
                  return TourSpot(id: 'chart', child: _chartCard());
                case 2:
                  // Shortcuts open security cards in normal mode. While
                  // selecting, leave the saved favorites intact and hide
                  // shortcuts so no row can accidentally open a trade card.
                  return _comparisonMode ? const SizedBox.shrink() : _favoritesBlock();
                case 3:
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const SizedBox(height: 6),
                      _listHeader(list.length),
                    ],
                  );
              }
              if (list.isEmpty) {
                return EmptyState(
                  icon: quotes.isEmpty ? Icons.cloud_sync_outlined : Icons.search_off_rounded,
                  title: quotes.isEmpty ? 'Жду первую загрузку' : _comparisonMode ? 'Облигации не найдены' : 'Ничего не нашлось',
                  subtitle: quotes.isEmpty
                      ? 'Котировки подтянутся через несколько секунд после запуска.'
                      : 'Попробуйте другой запрос или снимите фильтр.',
                );
              }
              final i = index - _headerCount;
              return Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: _row(list[i], owned.contains(list[i].ticker)),
              );
            },
          ),
          ),
        ),
        if (_comparisonMode) _comparisonAction(quotes),
      ],
    );
  }

  Future<void> _pullToRefresh() async {
    _loadChart();
    await MoexSyncService.instance.refreshNow(fullMarket: true, force: true);
  }

  Widget _ratesCard() => const MarketRatesCard();

  /// Значения графика отдельным списком.
  ///
  /// Пересобирается только когда меняется сам набор точек: во время листания
  /// этот список не меняется, а перестраивать его на каждый кадр означало бы
  /// проход по всем загруженным точкам шестьдесят раз в секунду.
  List<double> _chartValues = const [];
  List<MapEntry<DateTime, double>>? _chartValuesSource;

  List<double> _valuesOf(List<MapEntry<DateTime, double>> points) {
    if (identical(_chartValuesSource, points)) return _chartValues;
    _chartValuesSource = points;
    _chartValues = points.map((e) => e.value).toList();
    return _chartValues;
  }

  Widget _chartCard() {
    // Перерисовка при листании ограничена этой карточкой: окно просмотра
    // живёт в отдельном notifier, а не в состоянии всего экрана.
    return ValueListenableBuilder<double>(
      valueListenable: _viewStartN,
      builder: (context, viewStart, __) => _chartCardBody(viewStart),
    );
  }

  Widget _chartCardBody(double viewStart) {
    final all = _chartPoints;
    final size = _viewSize == 0 ? all.length : _viewSize;
    final int startIndex = viewStart.round().clamp(0, all.isEmpty ? 0 : all.length - 1).toInt();
    final int endIndex = math.min<int>(all.length, startIndex + size);
    // Видимый отрезок нужен для заголовка и подписей по краям, а сама линия
    // получает весь загруженный набор и своё окно.
    final points = all.isEmpty ? all : all.sublist(startIndex, endIndex);
    final values = _valuesOf(all);
    final visibleValues = points.map((e) => e.value).toList();
    final change = visibleValues.length > 1 ? visibleValues.last - visibleValues.first : 0.0;
    final changePct = visibleValues.length > 1 && visibleValues.first != 0
        ? change / visibleValues.first * 100
        : 0.0;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
      child: AppCard(
        padding: const EdgeInsets.fromLTRB(14, 14, 14, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SectionTitle(
              title: _chartKey == 'IMOEX' ? 'Индекс МосБиржи' : '$_chartKey/RUB · Мосбиржа',
              subtitle: points.length > 1
                  ? '${Fmt.date(points.first.key)} — ${Fmt.date(points.last.key)}'
                  : _range.label,
              padding: const EdgeInsets.only(bottom: 10),
              trailing: values.length > 1
                  ? TagChip(
                      text: '${change >= 0 ? "+" : ""}${changePct.toStringAsFixed(1)}%',
                      color: AppColors.pnl(change),
                    )
                  : null,
            ),
            if (_chartKey == 'USD') ...[
              Text('Расчётный USD/RUB, без поставки валюты. Не курс ЦБ.',
                style: TextStyle(fontSize: 11, color: context.dim)),
              const SizedBox(height: 6),
            ],
            PillTabs<String>(
              values: const ['IMOEX', 'USD', 'CNY'],
              selected: _chartKey,
              labelOf: (k) => k == 'IMOEX' ? 'Индекс' : k,
              onChanged: (k) {
                setState(() => _chartKey = k);
                _loadChart();
              },
              padding: EdgeInsets.zero,
            ),
            const SizedBox(height: 8),
            PillTabs<ChartRange>(
              values: ChartRange.values,
              selected: _range,
              labelOf: (r) => r.label,
              onChanged: (r) {
                setState(() => _range = r);
                _loadChart();
              },
              padding: EdgeInsets.zero,
            ),
            const SizedBox(height: 14),
            SizedBox(
              height: 140,
              child: _chartLoading
                  ? const ChartSkeleton(height: 140)
                  : _chartError != null
                      ? Center(
                          child: Text(
                            _chartError!,
                            textAlign: TextAlign.center,
                            style: TextStyle(fontSize: 11.5, color: context.dim),
                          ),
                        )
                      : visibleValues.length < 2
                          ? Center(
                              child: Text('Нет данных', style: TextStyle(fontSize: 12, color: context.dim)),
                            )
                          : Sparkline(
                              values: values,
                              windowSize: _viewSize == 0 ? null : _viewSize,
                              windowStart: viewStart,
                              color: AppColors.pnl(change),
                              height: 140,
                              // Сверху дата и время, снизу значение — один и
                              // тот же вид у всех графиков в приложении.
                              tooltipBuilder: (i, v) =>
                                  '${Fmt.dateTime(all[i].key, withTime: _intraday)}\n${Fmt.price(v)}',
                              dateLabel: (i) => Fmt.dateTime(all[i].key, withTime: _intraday),
                              priceLabel: (v) => Fmt.price(v),
                              onPan: _viewSize < all.length ? _panChart : null,
                              onPanEnd: _loadOlderChart,
                            sideLabels: true,
                              // У индекса — только целые числа.
                              sideLabel: _chartKey == 'IMOEX' ? (v) => Fmt.group(v) : null,
                              inspection: AppearanceService.chartHints == ChartHints.above
                                  ? _chartInspect
                                  : null,
                            ),
            ),
            if (visibleValues.length > 1) ...[
              const SizedBox(height: 10),
              // Над этим графиком нет крупной цены, поэтому разглядываемая
              // точка и итог замера показываются в строке под ним — на месте
              // дат периода и последней цены.
              ValueListenableBuilder<ChartInspection?>(
                valueListenable: _chartInspect,
                builder: (context, inspect, _) {
                  String left = Fmt.date(points.first.key);
                  String center = Fmt.price(visibleValues.last);
                  String right = Fmt.date(points.last.key);
                  Color? centerColor;
                  if (inspect != null && inspect.fits(all.length)) {
                    String dateOf(int i) => Fmt.dateTime(all[i].key, withTime: _intraday);
                    if (inspect.isRange) {
                      final a = all[inspect.from!].value;
                      final b = all[inspect.to!].value;
                      left = dateOf(inspect.from!);
                      right = dateOf(inspect.to!);
                      center = chartDiffLabel(a, b, Fmt.price);
                      centerColor = AppColors.pnl(b - a);
                    } else {
                      left = dateOf(inspect.index!);
                      right = '';
                      center = Fmt.price(all[inspect.index!].value);
                    }
                  }
                  return Row(
                    children: [
                      Text(left, style: TextStyle(fontSize: 10.5, color: context.dim)),
                      const SizedBox(width: 8),
                      Expanded(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            center,
                            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: centerColor),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(right, style: TextStyle(fontSize: 10.5, color: context.dim)),
                    ],
                  );
                },
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// Избранное. Живёт на бирже, а не на главной: отсюда до карточки бумаги
  /// один шаг, и рядом лежит список, из которого бумаги в избранное и
  /// попадают. На главной этот блок отделял сводку портфеля от его состава.
  Widget _favoritesBlock() {
    return ValueListenableBuilder<int>(
      valueListenable: FavoritesService.version,
      builder: (context, _, __) {
        final favs = FavoritesService.all;
        if (favs.isEmpty) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.only(top: 18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Заголовок отступает на те же 16, что и остальные блоки
              // экрана: без этого он прижимался к самому краю, а карточки
              // под ним стояли с отступом — блок выглядел съехавшим.
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 16),
                child: SectionTitle(title: 'Избранное', subtitle: 'Быстрый доступ к бумагам'),
              ),
              SizedBox(
                height: 62,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  physics: const BouncingScrollPhysics(),
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  itemCount: favs.length,
                  separatorBuilder: (_, __) => const SizedBox(width: 8),
                  itemBuilder: (context, i) {
                    final t = favs[i];
                    return Pressable(
                      onTap: () => Navigator.push(
                        context,
                        AppPageRoute(builder: (_) => TickerDetailScreen(ticker: t)),
                      ),
                      child: Container(
                        width: 62,
                        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
                        decoration: BoxDecoration(
                          color: context.isDark ? Colors.white.withOpacity(0.04) : Colors.white,
                          borderRadius: AppRadius.all(AppRadius.md),
                          border: Border.all(color: context.hairline),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            TickerAvatar(ticker: t, size: 26, glow: false),
                            const SizedBox(height: 4),
                            // Длинные тикеры облигаций (RU000A...) не режем
                            // многоточием — шрифт ужимается, но код виден
                            // целиком, иначе двух бумаг не различить.
                            AdaptiveSingleLineText(
                              t.toUpperCase(),
                              textAlign: TextAlign.center,
                              style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _listHeader(int count) {
    final active = _filter.activeCount;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _comparisonHeading(count),
          Row(
            children: [
              Expanded(
                child: TourSpot(
                  id: 'search',
                  child: AppSearchField(
                    controller: _searchCtrl,
                    hint: 'Тикер или название',
                    onChanged: (v) => setState(() => _query = v),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              // Один вход в фильтры вместо двух рядов пилюль: на экране стало
              // тише, а условий можно задать больше.
              Pressable(
                key: const ValueKey('market-filter-button'),
                onTap: _openFilterSheet,
                child: Container(
                  width: 52,
                  height: 52,
                  decoration: BoxDecoration(
                    borderRadius: AppRadius.all(AppRadius.sm),
                    color: active > 0
                        ? context.accent.withOpacity(0.16)
                        : (context.isDark ? Colors.white.withOpacity(0.04) : AppColors.lightSurfaceHigh),
                    border: Border.all(
                      color: active > 0 ? context.accent.withOpacity(0.5) : context.hairline,
                      width: active > 0 ? 1.4 : 1.2,
                    ),
                  ),
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      Icon(
                        Icons.tune_rounded,
                        size: 21,
                        color: active > 0 ? context.accent : context.dim,
                      ),
                      if (active > 0)
                        Positioned(
                          top: 6,
                          right: 6,
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                            decoration: BoxDecoration(
                              color: context.accent,
                              borderRadius: BorderRadius.circular(7),
                            ),
                            child: Text(
                              '$active',
                              style: const TextStyle(
                                fontSize: 9,
                                fontWeight: FontWeight.w700,
                                color: Colors.white,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          if (active > 0) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final kind in _filter.kinds)
                  _activeChip(kind.title, () => setState(() {
                        _filter = _filter.copyWith(kinds: <MarketKind>{..._filter.kinds}..remove(kind));
                      })),
                if (_filter.ownedOnly)
                  _activeChip('В портфеле', () => setState(() {
                        _filter = _filter.copyWith(ownedOnly: false);
                      })),
                if (_filter.favoritesOnly)
                  _activeChip('Избранное', () => setState(() {
                        _filter = _filter.copyWith(favoritesOnly: false);
                      })),
                if (_filter.currency != CurrencyMode.any)
                  _activeChip(_filter.currency.title, () => setState(() {
                        _filter = _filter.copyWith(currency: CurrencyMode.any);
                      })),
                if (_filter.coupon != CouponMode.any)
                  _activeChip('Купон: ${_filter.coupon.title.toLowerCase()}', () => setState(() {
                        _filter = _filter.copyWith(coupon: CouponMode.any);
                      })),
                for (final perYear in _filter.couponsPerYear)
                  _activeChip('$perYear раз в год', () => setState(() {
                        _filter = _filter.copyWith(
                          couponsPerYear: <int>{..._filter.couponsPerYear}..remove(perYear),
                        );
                      })),
                if (_filter.minYield != null)
                  _activeChip('от ${_filter.minYield}%', () => setState(() {
                        _filter = _filter.copyWith(clearYield: true);
                      })),
                if (_filter.minTurnover != null)
                  _activeChip('оборот от ${Fmt.compact(_filter.minTurnover!)}', () => setState(() {
                        _filter = _filter.copyWith(clearTurnover: true);
                      })),
              ],
            ),
          ],
          if (_comparisonMode) ...[
            const SizedBox(height: 10),
            _comparisonBanner(),
          ],
        ],
      ),
    );
  }

  Widget _comparisonHeading(int count) {
    final action = _comparisonMode
        ? TextButton(key: const ValueKey('market-comparison-cancel'), onPressed: _cancelComparison, child: const Text('Отмена'))
        : OutlinedButton.icon(
            key: const ValueKey('market-comparison-start'),
            style: OutlinedButton.styleFrom(
              foregroundColor: context.accent,
              backgroundColor: context.accent.withOpacity(.10),
              side: BorderSide(color: context.accent.withOpacity(.5)),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              minimumSize: const Size(0, 48),
            ),
            onPressed: _beginComparison,
            icon: const Icon(Icons.bar_chart_rounded, size: 19),
            label: const Text('Сравнить'),
          );
    return LayoutBuilder(builder: (context, box) {
      if (box.maxWidth < 260 || MediaQuery.textScalerOf(context).scale(14) > 20) {
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          SectionTitle(title: 'Бумаги', subtitle: '$count в списке', padding: const EdgeInsets.only(bottom: 6)),
          Align(alignment: Alignment.centerRight, child: action),
          const SizedBox(height: 8),
        ]);
      }
      return SectionTitle(title: 'Бумаги', subtitle: '$count в списке', trailing: action);
    });
  }

  Widget _comparisonBanner() => Container(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
    decoration: BoxDecoration(color: context.accent.withOpacity(.10), borderRadius: AppRadius.all(AppRadius.sm)),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Wrap(spacing: 8, alignment: WrapAlignment.spaceBetween, crossAxisAlignment: WrapCrossAlignment.center, children: [
        Text('Выбрано ${_comparisonSelection.length} из 3',
            key: const ValueKey('market-comparison-count'), style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: context.accent)),
        if (_comparisonSelection.isNotEmpty)
          TextButton(key: const ValueKey('market-comparison-clear'), onPressed: () => setState(_comparisonSelection.clear), child: const Text('Сбросить')),
      ]),
      Text('Для сравнения нужно 2–3 облигации. Поиск и фильтры работают.', style: TextStyle(fontSize: 12, color: context.dim)),
    ]),
  );

  /// Включённое условие видно прямо в списке — и снимается одним нажатием.
  Widget _activeChip(String label, VoidCallback onRemove) {
    return Pressable(
      onTap: onRemove,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: context.accent.withOpacity(0.14),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: context.accent.withOpacity(0.35)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              label,
              style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: context.accent),
            ),
            const SizedBox(width: 5),
            Icon(Icons.close_rounded, size: 13, color: context.accent),
          ],
        ),
      ),
    );
  }


  /// Форма фильтров: типы бумаг, признаки, сортировка и сохранённые наборы.
  void _openFilterSheet() {
    // Правим копию: закрыл лист крестиком — ничего не изменилось.
    MarketFilter draft = _filter;
    final yieldCtrl = TextEditingController(text: _filter.minYield?.toString() ?? '');
    final turnoverCtrl = TextEditingController(
      text: _filter.minTurnover == null ? '' : _filter.minTurnover!.round().toString(),
    );

    showAppSheet(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) => SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(20, 14, 20, MediaQuery.of(ctx).viewInsets.bottom + 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SheetHeader(
                title: 'Фильтры',
                subtitle: 'Можно сохранить набор и вызывать его одним нажатием',
                trailing: IconButton(
                  icon: const Icon(Icons.close_rounded),
                  onPressed: () => Navigator.pop(ctx),
                ),
              ),

              ValueListenableBuilder<int>(
                valueListenable: MarketFilterService.version,
                builder: (context, _, __) {
                  final presets = MarketFilterService.presets;
                  if (presets.isEmpty) return const SizedBox.shrink();
                  return Padding(
                    padding: const EdgeInsets.only(top: 18),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Сохранённые',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            color: context.dim,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            for (final entry in presets.entries)
                              Pressable(
                                onTap: () => setSheetState(() => draft = entry.value),
                                child: Container(
                                  padding: const EdgeInsets.fromLTRB(12, 7, 8, 7),
                                  decoration: BoxDecoration(
                                    color: context.isDark
                                        ? Colors.white.withOpacity(0.05)
                                        : AppColors.lightSurfaceHigh,
                                    borderRadius: BorderRadius.circular(20),
                                    border: Border.all(color: context.hairline),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(Icons.bookmark_outline_rounded,
                                          size: 14, color: context.accent),
                                      const SizedBox(width: 6),
                                      Text(entry.key,
                                          style: const TextStyle(
                                              fontSize: 12.5, fontWeight: FontWeight.w700)),
                                      const SizedBox(width: 4),
                                      GestureDetector(
                                        onTap: () => MarketFilterService.remove(entry.key),
                                        child: Icon(Icons.close_rounded,
                                            size: 14, color: context.dim),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ],
                    ),
                  );
                },
              ),

              const SizedBox(height: 20),
              Text(
                'Тип бумаги',
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: context.dim),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final kind in MarketKind.values)
                    _choice(
                      label: kind.title,
                      selected: draft.kinds.contains(kind),
                      onTap: () => setSheetState(() {
                        final kinds = <MarketKind>{...draft.kinds};
                        kinds.contains(kind) ? kinds.remove(kind) : kinds.add(kind);
                        draft = draft.copyWith(kinds: kinds);
                      }),
                    ),
                ],
              ),

              const SizedBox(height: 18),
              AppCheckRow(
                value: draft.ownedOnly,
                title: 'Только в портфеле',
                onChanged: (v) => setSheetState(() => draft = draft.copyWith(ownedOnly: v)),
              ),
              AppCheckRow(
                value: draft.favoritesOnly,
                title: 'Только избранное',
                onChanged: (v) => setSheetState(() => draft = draft.copyWith(favoritesOnly: v)),
              ),

              const SizedBox(height: 18),
              Text(
                'Валюта выпуска',
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: context.dim),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final mode in CurrencyMode.values)
                    _choice(
                      label: mode.title,
                      selected: draft.currency == mode,
                      onTap: () => setSheetState(() => draft = draft.copyWith(currency: mode)),
                    ),
                ],
              ),

              const SizedBox(height: 18),
              Text(
                'Купон облигаций',
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: context.dim),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final mode in CouponMode.values)
                    _choice(
                      label: mode.title,
                      selected: draft.coupon == mode,
                      onTap: () => setSheetState(() => draft = draft.copyWith(coupon: mode)),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final entry in const {12: 'Ежемесячно', 4: 'Ежеквартально', 2: 'Раз в полгода', 1: 'Раз в год'}.entries)
                    _choice(
                      label: entry.value,
                      selected: draft.couponsPerYear.contains(entry.key),
                      onTap: () => setSheetState(() {
                        final set = <int>{...draft.couponsPerYear};
                        set.contains(entry.key) ? set.remove(entry.key) : set.add(entry.key);
                        draft = draft.copyWith(couponsPerYear: set);
                      }),
                    ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                'Условия по купону касаются только облигаций — при них акции из списка уходят.',
                style: TextStyle(fontSize: 10.5, height: 1.35, color: context.dim),
              ),

              const SizedBox(height: 18),
              Text(
                'Доходность и оборот',
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: context.dim),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: AppTextField(
                      controller: yieldCtrl,
                      label: 'Доходность от, %',
                      number: true,
                      onChanged: (v) => setSheetState(() {
                        final parsed = double.tryParse(v.replaceAll(',', '.'));
                        draft = parsed == null
                            ? draft.copyWith(clearYield: true)
                            : draft.copyWith(minYield: parsed);
                      }),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: AppTextField(
                      controller: turnoverCtrl,
                      label: 'Оборот от, ₽',
                      number: true,
                      onChanged: (v) => setSheetState(() {
                        final parsed = double.tryParse(v.replaceAll(',', '.'));
                        draft = parsed == null
                            ? draft.copyWith(clearTurnover: true)
                            : draft.copyWith(minTurnover: parsed);
                      }),
                    ),
                  ),
                ],
              ),

              const SizedBox(height: 18),
              Text(
                'Сортировка',
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: context.dim),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final sort in MarketSort.values)
                    _choice(
                      label: sort.title,
                      selected: draft.sort == sort,
                      onTap: () => setSheetState(() => draft = draft.copyWith(sort: sort)),
                    ),
                ],
              ),

              const SizedBox(height: 22),
              GradientButton(
                label: 'Применить',
                icon: Icons.check_rounded,
                onPressed: () {
                  setState(() => _filter = draft);
                  Navigator.pop(ctx);
                },
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: draft.isEmpty ? null : () => _savePresetDialog(draft),
                      icon: const Icon(Icons.bookmark_add_outlined, size: 17),
                      label: const Text('Сохранить'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => setSheetState(() {
                        draft = const MarketFilter();
                        yieldCtrl.clear();
                        turnoverCtrl.clear();
                      }),
                      icon: const Icon(Icons.restart_alt_rounded, size: 17),
                      label: const Text('Сбросить'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _choice({required String label, required bool selected, required VoidCallback onTap}) {
    return Pressable(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
        decoration: BoxDecoration(
          color: selected
              ? context.accent.withOpacity(0.16)
              : (context.isDark ? Colors.white.withOpacity(0.04) : AppColors.lightSurfaceHigh),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: selected ? context.accent.withOpacity(0.55) : context.hairline,
            width: selected ? 1.4 : 1.2,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
            color: selected ? context.accent : null,
          ),
        ),
      ),
    );
  }

  Future<void> _savePresetDialog(MarketFilter filter) async {
    final ctrl = TextEditingController();
    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Название набора'),
        content: AppTextField(controller: ctrl, label: 'Например, «Мои облигации»', autofocus: true),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Отмена')),
          FilledButton(
            onPressed: () async {
              await MarketFilterService.save(ctrl.text, filter);
              if (ctx.mounted) Navigator.pop(ctx);
            },
            child: const Text('Сохранить'),
          ),
        ],
      ),
    );
  }


  /// During comparison this is a selection row, not a security-card shortcut.
  /// On narrow/large-text screens the price moves below the title and check
  /// target rather than squeezing three unrelated things into one row.
  Widget _comparisonRow(MoexQuote q, bool isOwned) {
    final id = _comparisonKey(q.ticker);
    final selected = _comparisonSelection.containsKey(id);
    final enabled = q.isBond && (selected || _comparisonSelection.length < 3);
    final reference = SecuritiesDatabase.byTicker(q.ticker)?.name.trim() ?? '';
    final title = reference.isNotEmpty ? reference : (q.shortName.isNotEmpty ? q.shortName : q.ticker);
    final price = Fmt.price(q.price, currency: '₽', isBond: true);
    final change = q.prevClose != null && q.prevClose! > 0 ? (q.price / q.prevClose! - 1) * 100 : null;
    final checkbox = Checkbox(
      key: ValueKey('market-comparison-check-$id'),
      value: selected,
      semanticLabel: 'Выбрать $id для сравнения',
      onChanged: enabled ? (_) => _toggleComparison(q) : null,
      activeColor: context.accent,
    );
    Widget name() => Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
      Text(title, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15), maxLines: 2, overflow: TextOverflow.ellipsis),
      const SizedBox(height: 3),
      Text(q.ticker, style: TextStyle(fontSize: 12, color: context.dim)),
      if (isOwned) Text('В портфеле', style: const TextStyle(fontSize: 11, color: AppColors.positive)),
    ]);
    Widget yieldInfo() => Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
      if (q.yieldPct != null && q.yieldPct!.isFinite)
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
          decoration: BoxDecoration(color: AppColors.positive.withOpacity(.08),
              borderRadius: BorderRadius.circular(8), border: Border.all(color: AppColors.positive.withOpacity(.65))),
          child: Text('Доходность ${q.yieldPct!.toStringAsFixed(1)}%',
              style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: AppColors.positive)),
        ),
      if (q.turnover > 0) Padding(
        padding: const EdgeInsets.only(top: 3),
        child: Text('оборот ${Fmt.compact(q.turnover)}', style: TextStyle(fontSize: 10.5, color: context.dim)),
      ),
    ]);
    Widget value() => Column(crossAxisAlignment: CrossAxisAlignment.end, mainAxisSize: MainAxisSize.min, children: [
      Text(price, textAlign: TextAlign.end, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
      if (q.bondPrice != null) Text(q.bondPrice!.accruedRub == null ? 'без НКД' : q.bondPrice!.estimated ? 'с расч. НКД' : 'с НКД',
          textAlign: TextAlign.end, style: TextStyle(fontSize: 10.5, color: context.dim)),
      if (change != null && change.isFinite) Padding(
        padding: const EdgeInsets.only(top: 3),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
          decoration: BoxDecoration(color: AppColors.pnl(change).withOpacity(.13), borderRadius: BorderRadius.circular(7)),
          child: Text('${change >= 0 ? '+' : '−'}${change.abs().toStringAsFixed(1).replaceAll('.', ',')}%',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppColors.pnl(change))),
        ),
      ),
    ]);
    return InkWell(
      key: ValueKey('market-security-$id'),
      onTap: enabled ? () => _toggleComparison(q) : null,
      borderRadius: AppRadius.all(AppRadius.sm),
      child: Container(
        margin: const EdgeInsets.only(bottom: 3),
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 9),
        decoration: BoxDecoration(
          color: selected ? context.accent.withOpacity(.09) : null,
          borderRadius: AppRadius.all(AppRadius.sm),
          border: selected ? Border.all(color: context.accent.withOpacity(.5)) : Border(bottom: BorderSide(color: context.hairline)),
        ),
        child: LayoutBuilder(builder: (context, box) {
          final compact = box.maxWidth < 300 || MediaQuery.textScalerOf(context).scale(15) > 19 || price.length > 12;
          if (compact) {
            return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Row(children: [TickerAvatar(ticker: q.ticker, size: 38, glow: false), const SizedBox(width: 8), Expanded(child: name()), checkbox]),
              const SizedBox(height: 6),
              // On large-text displays give each monetary value a complete
              // line; no clipping or forced microscopic scaling.
              if (MediaQuery.textScalerOf(context).scale(15) > 22)
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [yieldInfo(), const SizedBox(height: 6), Align(alignment: Alignment.centerRight, child: value())])
              else Row(crossAxisAlignment: CrossAxisAlignment.start, children: [Expanded(child: yieldInfo()), const SizedBox(width: 8), Flexible(child: value())]),
            ]);
          }
          return Row(children: [
            TickerAvatar(ticker: q.ticker, size: 38, glow: false), const SizedBox(width: 8),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [name(), const SizedBox(height: 5), yieldInfo()])),
            const SizedBox(width: 6),
            ConstrainedBox(constraints: BoxConstraints(maxWidth: box.maxWidth * .31), child: value()),
            checkbox,
          ]);
        }),
      ),
    );
  }

  Widget _row(MoexQuote q, bool isOwned) {
    if (_comparisonMode) return _comparisonRow(q, isOwned);
    final referenceName = SecuritiesDatabase.byTicker(q.ticker)?.name.trim() ?? '';
    final displayName = referenceName.isNotEmpty ? referenceName : q.shortName;
    // Строка списка без отдельной карточки: бумаги разделены тонкой линией.
    final change = (q.prevClose != null && q.prevClose! > 0) ? (q.price / q.prevClose! - 1) * 100 : null;
    return InkWell(
      onTap: () => Navigator.push(
        context,
        AppPageRoute(builder: (_) => TickerDetailScreen(ticker: q.ticker)),
      ),
      child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 10),
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: context.hairline))),
      child: Row(
        children: [
          TickerAvatar(ticker: q.ticker, size: 38, glow: false),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        displayName.isNotEmpty ? displayName : q.ticker,
                        maxLines: 1,
                        softWrap: false,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15),
                      ),
                    ),
                    if (isOwned) ...[
                      const SizedBox(width: 6),
                      const TagChip(text: 'в портфеле', color: AppColors.positive, fontSize: 9),
                    ],
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  '${q.ticker} · ${q.kindLabel}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12.5, color: context.dim),
                ),
                if (q.yieldPct != null) ...[
                  const SizedBox(height: 6),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: AppColors.positive.withOpacity(.08),
                        border: Border.all(color: AppColors.positive.withOpacity(.65)),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        'Доходность ${q.yieldPct!.toStringAsFixed(1)}%',
                        maxLines: 1,
                        style: const TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w700,
                          color: AppColors.positive,
                        ),
                      ),
                    ),
                  ),
                ],
                if (q.turnover > 0) ...[
                  const SizedBox(height: 3),
                  Text(
                    [
                      if (q.turnover > 0) 'оборот ${Fmt.compact(q.turnover)}',
                    ].join(' · '),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 10, color: context.dim),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 8),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                Fmt.price(q.price, currency: '₽', isBond: q.isBond),
                style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15),
              ),
              if (q.bondPrice != null)
                Text(q.bondPrice!.accruedRub == null ? 'без НКД' :
                    q.bondPrice!.estimated ? 'с расч. НКД' : 'с НКД',
                    style: TextStyle(fontSize: 10, color: context.dim)),
              if (change != null) ...[
                const SizedBox(height: 3),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                  decoration: BoxDecoration(
                    color: AppColors.pnl(change).withOpacity(0.13),
                    borderRadius: BorderRadius.circular(7),
                  ),
                  child: Text(
                    '${change >= 0 ? '+' : '−'}${change.abs().toStringAsFixed(1).replaceAll('.', ',')}%',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppColors.pnl(change)),
                  ),
                ),
              ],
            ],
          ),
          ValueListenableBuilder<int>(
            valueListenable: FavoritesService.version,
            builder: (context, _, __) {
              final fav = FavoritesService.isFavorite(q.ticker);
              return IconButton(
                visualDensity: VisualDensity.compact,
                icon: Icon(
                  fav ? Icons.star_rounded : Icons.star_border_rounded,
                  size: 20,
                  color: fav ? AppColors.gold : context.dim,
                ),
                onPressed: () => FavoritesService.toggle(q.ticker),
              );
            },
          ),
        ],
      ),
      ),
    );
  }
}

class _BlinkingConnectionIcon extends StatefulWidget {
  const _BlinkingConnectionIcon();

  @override
  State<_BlinkingConnectionIcon> createState() =>
      _BlinkingConnectionIconState();
}

class _BlinkingConnectionIconState extends State<_BlinkingConnectionIcon>
    with SingleTickerProviderStateMixin {
  final _tooltipKey = GlobalKey<TooltipState>();

  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 700),
  )..repeat(reverse: true);

  late final Animation<double> _opacity = Tween<double>(
    begin: 0.28,
    end: 1,
  ).animate(CurvedAnimation(parent: _controller, curve: Curves.easeInOut));

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final icon = Tooltip(
      key: _tooltipKey,
      message: 'Проблемы с интернетом',
      triggerMode: TooltipTriggerMode.manual,
      showDuration: const Duration(seconds: 3),
      child: IconButton(
        tooltip: null,
        visualDensity: VisualDensity.compact,
        icon: const Icon(
          Icons.wifi_off_rounded,
          color: AppColors.negative,
          size: 21,
        ),
        onPressed: () => _tooltipKey.currentState?.ensureTooltipVisible(),
      ),
    );
    if (MediaQuery.of(context).disableAnimations) return icon;
    return FadeTransition(opacity: _opacity, child: icon);
  }
}
