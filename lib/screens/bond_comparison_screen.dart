import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../design/equal_height_row.dart';
import '../design/format.dart';
import '../design/tokens.dart';
import '../services/bond_comparison_service.dart';
import '../services/moex_service.dart';
import '../services/moex_sync_service.dart';
import '../services/online_price_service.dart';
import '../services/online_settings_service.dart';
import '../services/payout_forecast_service.dart';

/// The comparison reads the same market snapshot and bond schedule cache as
/// the rest of the app. Keeping the read seam explicit also permits an offline
/// preview/test without running the network or changing portfolio settings.
class BondComparisonSources {
  final ValueListenable<Map<String, MoexQuote>> quotes;
  final Listenable onlineUpdates;
  final bool Function() onlineEnabled;
  final List<MoexPayout> Function(String ticker) cachedSchedule;
  final Future<List<MoexPayout>> Function(String ticker, bool force)
      loadSchedule;
  final OnlinePrice? Function(String ticker) cachedPrice;
  final DateTime Function() now;

  const BondComparisonSources({
    required this.quotes,
    required this.onlineUpdates,
    required this.onlineEnabled,
    required this.cachedSchedule,
    required this.loadSchedule,
    required this.cachedPrice,
    required this.now,
  });

  factory BondComparisonSources.market() => BondComparisonSources(
        quotes: MoexSyncService.marketSnapshot,
        onlineUpdates: OnlineSettingsService.version,
        onlineEnabled: () => OnlineSettingsService.enabled,
        cachedSchedule: PayoutForecastService.cachedBondComparisonSchedule,
        loadSchedule: (ticker, force) =>
            PayoutForecastService.bondComparisonSchedule(ticker, force: force),
        cachedPrice: OnlinePriceService.get,
        now: DateTime.now,
      );
}

/// Compare the selected two or three issues. Neither selection nor displaying
/// the schedule writes a trade, changes the portfolio or modifies favorites.
class BondComparisonScreen extends StatefulWidget {
  final List<MoexQuote> quotes;
  final BondComparisonSources? sources;
  final ValueChanged<List<String>>? onSelectionChanged;

  const BondComparisonScreen({
    super.key,
    required this.quotes,
    this.sources,
    this.onSelectionChanged,
  }) : assert(quotes.length >= 2 && quotes.length <= 3);

  @override
  State<BondComparisonScreen> createState() => _BondComparisonScreenState();
}

class _ScheduleState {
  List<MoexPayout> rows;
  bool loading = false;
  bool error = false;

  _ScheduleState(this.rows);
}

class _Cell {
  final List<String> lines;
  final bool subdued;
  final String? tooltip;

  const _Cell(this.lines, {this.tooltip}) : subdued = false;
  const _Cell.missing([this.tooltip])
      : lines = const ['н/д'],
        subdued = true;
  const _Cell.loading()
      : lines = const ['…'],
        subdued = true,
        tooltip = 'Загрузка графика выплат';

  factory _Cell.value(String value, {String? tooltip}) =>
      _Cell([value], tooltip: tooltip);
}

class _RowData {
  final String id;
  final String title;
  final List<_Cell> cells;
  final double fontSize;
  final bool featured;

  const _RowData(this.id, this.title, this.cells,
      {this.fontSize = 15.5, this.featured = false});
}

class _BondComparisonScreenState extends State<BondComparisonScreen> {
  late final BondComparisonSources _sources;
  late final List<MoexQuote> _selected;
  final _schedules = <String, _ScheduleState>{};
  final _horizontal = ScrollController();
  late bool _wasOnline;

  static String _key(String ticker) => ticker.trim().toUpperCase();

  @override
  void initState() {
    super.initState();
    _sources = widget.sources ?? BondComparisonSources.market();
    _selected = widget.quotes.toList();
    _wasOnline = _sources.onlineEnabled();
    for (final q in _selected) {
      _schedules[_key(q.ticker)] =
          _ScheduleState(_sources.cachedSchedule(_key(q.ticker)));
    }
    _sources.quotes.addListener(_quotesChanged);
    _sources.onlineUpdates.addListener(_onlineChanged);
    if (_wasOnline) unawaited(_refreshAll());
  }

  void _quotesChanged() {
    if (!mounted) return;
    // Don't borrow metadata from another issue and don't lose a selection
    // when the snapshot is temporarily empty during a refresh.
    final latest = _sources.quotes.value;
    setState(() {
      for (var i = 0; i < _selected.length; i++) {
        final q = latest[_key(_selected[i].ticker)];
        if (q != null &&
            q.isBond &&
            !q.fetchedAt.isBefore(_selected[i].fetchedAt)) {
          _selected[i] = q;
        }
      }
    });
  }

  void _onlineChanged() {
    if (!mounted) return;
    final online = _sources.onlineEnabled();
    if (online == _wasOnline) return;
    setState(() => _wasOnline = online);
    if (online) unawaited(_refreshAll());
  }

  Future<void> _refreshAll({bool force = false}) async {
    if (!_sources.onlineEnabled()) return;
    await Future.wait([
      for (final ticker in _selected.map((q) => _key(q.ticker)).toList())
        _refresh(ticker, force),
    ]);
  }

  Future<void> _refresh(String ticker, bool force) async {
    final state = _schedules[ticker];
    if (!mounted ||
        state == null ||
        state.loading ||
        !_sources.onlineEnabled()) {
      return;
    }
    setState(() {
      state.loading = true;
      state.error = false;
    });
    try {
      final rows = await _sources.loadSchedule(ticker, force);
      if (!mounted || !identical(_schedules[ticker], state)) return;
      setState(() {
        // A freshly returned incomplete/empty schedule is NOT an exact total.
        // Keep its unknowns rather than silently replacing them with old coupons.
        state.rows = rows;
        state.loading = false;
      });
    } catch (_) {
      if (!mounted || !identical(_schedules[ticker], state)) return;
      setState(() {
        state.loading = false;
        state.error = true;
        // A transport failure may leave the last confirmed schedule visible.
        // The footer explicitly identifies it as cached/unrefreshed.
      });
    }
  }

  void _remove(MoexQuote quote) {
    final ticker = _key(quote.ticker);
    setState(() {
      _selected.removeWhere((q) => _key(q.ticker) == ticker);
      _schedules.remove(ticker);
    });
    widget.onSelectionChanged
        ?.call(_selected.map((q) => _key(q.ticker)).toList());
    // With only one issue it no longer makes sense to display a comparison.
    // Return directly to selection, retaining the remaining checked issue.
    if (_selected.length < 2) Navigator.of(context).pop();
  }

  @override
  void dispose() {
    _sources.quotes.removeListener(_quotesChanged);
    _sources.onlineUpdates.removeListener(_onlineChanged);
    _horizontal.dispose();
    super.dispose();
  }

  static String _percent(double value) => '${Fmt.group(value, decimals: 1)}%';

  // Keep the payout's actual denomination and enough precision for sub-ruble
  // or foreign amounts. The price row follows the existing whole-ruble bond
  // display; coupon and nominal amounts are never converted here.
  static String _amount(double value, String currency) {
    final decimals =
        value == value.roundToDouble() ? 0 : (value.abs() < 1 ? 5 : 2);
    return Fmt.money(value, decimals: decimals, currency: currency);
  }

  _Cell _couponCell(BondComparisonData d, _ScheduleState state) {
    final next = d.nextCoupon;
    if (next != null &&
        !next.conflict &&
        next.amount != null &&
        next.currency != null) {
      return _Cell.value(_amount(next.amount!, next.currency!),
          tooltip: 'Ближайшая выплата ${Fmt.date(next.date)} по графику');
    }
    if (state.loading && state.rows.isEmpty) return const _Cell.loading();
    return _Cell.missing(next == null
        ? d.completenessReason ?? 'Ближайшая выплата не подтверждена'
        : 'Сумма или валюта ближайшего купона неизвестна');
  }

  _Cell _totalCell(BondComparisonData d, _ScheduleState state) {
    final totals = d.futureCouponTotals;
    if (totals != null) {
      if (totals.isEmpty) {
        return _Cell.value('0', tooltip: 'После погашения будущих купонов нет');
      }
      final currencies = totals.keys.toList()..sort();
      return _Cell([
        for (final cur in currencies) _amount(totals[cur]!, cur),
      ],
          tooltip:
              'Только оставшиеся купоны по графику, без погашения номинала. Валюты не складываются между собой.');
    }
    if (state.loading && state.rows.isEmpty) return const _Cell.loading();
    return _Cell.missing(
        d.completenessReason ?? 'График купонов неполный или не загружен');
  }

  _Cell _priceCell(BondComparisonData d) {
    final value = d.priceRub;
    if (value == null) {
      return const _Cell.missing('Нет подтверждённой или расчётной цены с НКД');
    }
    final when = d.priceFetchedAt;
    final info = [
      if (d.priceEstimated) 'Расчётный НКД' else 'Цена с НКД',
      if (d.priceFromCache) 'последняя сохранённая котировка',
      if (when != null) Fmt.dateTime(when, withTime: true),
    ].join(' · ');
    return _Cell.value(
        '${d.priceEstimated ? '≈ ' : ''}${Fmt.price(value, isBond: true, currency: '₽')}',
        tooltip: info);
  }

  List<_RowData> _rows() {
    final data = [
      for (final q in _selected)
        BondComparisonService.compare(q, _schedules[_key(q.ticker)]!.rows,
            cachedPrice: _sources.cachedPrice(_key(q.ticker)),
            now: _sources.now()),
    ];
    final states = [for (final q in _selected) _schedules[_key(q.ticker)]!];
    return [
      _RowData(
          'yield',
          'Доходность к погашению',
          [
            for (final q in _selected)
              q.yieldPct == null || !q.yieldPct!.isFinite
                  ? const _Cell.missing(
                      'Доходность к погашению не предоставлена биржей')
                  : _Cell.value(_percent(q.yieldPct!),
                      tooltip: 'Годовых, в валюте номинала'),
          ],
          fontSize: 21,
          featured: true),
      _RowData(
          'maturity',
          'Дата погашения',
          [
            for (final d in data)
              d.maturity == null
                  ? const _Cell.missing()
                  : _Cell.value(Fmt.date(d.maturity!)),
          ],
          fontSize: 15),
      _RowData('nominal', 'Номинал', [
        for (final d in data)
          d.nominal == null || d.nominalCurrency == null
              ? const _Cell.missing(
                  'Нет данных о номинале в его исходной валюте')
              : _Cell.value(_amount(d.nominal!, d.nominalCurrency!)),
      ]),
      _RowData('price', 'Текущая цена за 1 шт. (с НКД)',
          [for (final d in data) _priceCell(d)],
          fontSize: 16),
      _RowData(
          'rate',
          'Купон (годовая ставка)',
          [
            for (final q in _selected)
              q.couponPercent == null ||
                      !q.couponPercent!.isFinite ||
                      q.couponPercent! <= 0
                  ? const _Cell.missing('Ставка купона не определена биржей')
                  : _Cell.value(_percent(q.couponPercent!)),
          ],
          fontSize: 17),
      _RowData('coupon', 'Размер купона', [
        for (var i = 0; i < data.length; i++) _couponCell(data[i], states[i]),
      ]),
      _RowData(
          'total',
          'Сумма купонов до погашения',
          [
            for (var i = 0; i < data.length; i++)
              _totalCell(data[i], states[i]),
          ],
          fontSize: 17,
          featured: true),
    ];
  }

  TextStyle _valueStyle(BuildContext context, _RowData row, _Cell cell) =>
      TextStyle(
        fontSize: row.fontSize,
        fontWeight: row.featured ? FontWeight.w700 : FontWeight.w600,
        color: cell.subdued ? context.dim : context.colors.onSurface,
        // Use the same family when measuring and painting the text.
        fontFamily:
            Theme.of(context).textTheme.bodyMedium?.fontFamily ?? 'Inter',
      );

  double _tableWidth(
      BuildContext context, double available, List<_RowData> rows, double gap) {
    // Keep every real number legible (including long ruble amounts, dates and
    // mixed currencies). If text scaling or an exceptionally long amount
    // requires more width, the entire comparison scrolls horizontally as one
    // surface: selected issues and metric cells always remain aligned.
    var column = 89.0;
    final scaler = MediaQuery.textScalerOf(context);
    for (final row in rows) {
      for (final cell in row.cells) {
        for (final line in cell.lines) {
          final painter = TextPainter(
            text: TextSpan(text: line, style: _valueStyle(context, row, cell)),
            maxLines: 1,
            textDirection: Directionality.of(context),
            textScaler: scaler,
          )..layout();
          column = math.max(column, painter.width + 10);
          painter.dispose();
        }
      }
    }
    // The top-row index + 48dp remove hit target have to fit in the card.
    column = math.max(column, 76 + scaler.scale(13));
    return math.max(
        available, column * _selected.length + gap * (_selected.length - 1));
  }

  Widget _issueCard(MoexQuote q, int i) {
    final color = [AppColors.info, AppColors.violet, AppColors.cyan][i];
    final title = q.shortName.trim().isEmpty ? q.ticker : q.shortName.trim();
    return Container(
      key: ValueKey('comparison-issue-${_key(q.ticker)}'),
      decoration: BoxDecoration(
        borderRadius: AppRadius.all(AppRadius.sm),
        color: context.isDark ? AppColors.darkSurface : AppColors.lightSurface,
      ),
      padding: const EdgeInsets.fromLTRB(9, 4, 6, 12),
      child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(children: [
              Container(
                width: 23,
                height: 23,
                decoration: BoxDecoration(
                    color: color.withOpacity(.18), shape: BoxShape.circle),
                alignment: Alignment.center,
                child: Text('${i + 1}',
                    style: TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 12,
                        color: color)),
              ),
              const Spacer(),
              IconButton(
                key: ValueKey('comparison-remove-${_key(q.ticker)}'),
                tooltip: 'Убрать ${q.ticker} из сравнения',
                icon: const Icon(Icons.close_rounded, size: 19),
                color: context.dim,
                padding: EdgeInsets.zero,
                visualDensity: VisualDensity.standard,
                onPressed: () => _remove(q),
              ),
            ]),
            Tooltip(
              message: '$title · ${q.ticker}',
              child: Text(title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 15, fontWeight: FontWeight.w600)),
            ),
            const SizedBox(height: 4),
            Text(q.ticker,
                style: TextStyle(fontSize: 11.5, color: context.dim)),
          ]),
    );
  }

  Widget _cell(_RowData row, _Cell cell, int i) {
    final value = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final line in cell.lines)
          Text(line,
              textAlign: TextAlign.center,
              style: _valueStyle(context, row, cell))
      ],
    );
    final content = cell.tooltip == null
        ? value
        : Tooltip(message: cell.tooltip!, child: value);
    return Expanded(
        child: Padding(
      key: ValueKey('comparison-cell-${row.id}-${_key(_selected[i].ticker)}'),
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Semantics(
          label: '${_selected[i].ticker}. ${row.title}', child: content),
    ));
  }

  Widget _metricRow(_RowData row, double gap, bool last) => DecoratedBox(
        key: ValueKey('comparison-metric-${row.id}'),
        decoration: BoxDecoration(
          color: row.featured
              ? context.accent.withOpacity(context.isDark ? .065 : .08)
              : null,
          border:
              last ? null : Border(bottom: BorderSide(color: context.hairline)),
        ),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: row.featured ? 73 : 66),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 13),
                      child: Text(row.title,
                          style: TextStyle(
                              fontSize: 12.8,
                              fontWeight: FontWeight.w600,
                              color: context.dim))),
                  const SizedBox(height: 9),
                  Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    for (var i = 0; i < row.cells.length; i++) ...[
                      if (i > 0) SizedBox(width: gap),
                      _cell(row, row.cells[i], i),
                    ],
                  ]),
                ]),
          ),
        ),
      );

  Widget _status() {
    final loading = _schedules.values.any((s) => s.loading);
    final failed = _schedules.values.any((s) => s.error);
    final empty = _schedules.values.any((s) => s.rows.isEmpty);
    final online = _sources.onlineEnabled();
    if (!online) {
      return Text(
          'Загрузка с биржи выключена. Показаны доступные сохранённые данные.',
          key: const ValueKey('comparison-offline'),
          style: TextStyle(color: context.dim, fontSize: 12));
    }
    if (loading) {
      return Text('Загружаем графики купонов…',
          key: const ValueKey('comparison-loading'),
          style: TextStyle(color: context.dim, fontSize: 12));
    }
    if (failed || empty) {
      return Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 6,
          children: [
            Text(
                failed
                    ? 'Не удалось обновить графики. Показаны имеющиеся данные.'
                    : 'График купонов не получен.',
                key: const ValueKey('comparison-schedule-unavailable'),
                style: TextStyle(color: context.dim, fontSize: 12)),
            TextButton(
                key: const ValueKey('comparison-retry'),
                onPressed: () => unawaited(_refreshAll(force: true)),
                child: const Text('Повторить')),
          ]);
    }
    return const SizedBox.shrink();
  }

  @override
  Widget build(BuildContext context) {
    // This guard only covers the brief interval while the route pops back to
    // selection after removing one of two selected issues.
    if (_selected.length < 2) return const Scaffold();
    final rows = _rows();
    final gap = _selected.length == 2 ? 8.0 : 6.0;
    final scale = MediaQuery.textScalerOf(context).scale(18);
    final toolbarHeight = math.max(56.0, math.min(100.0, scale * 2 + 12));
    return Scaffold(
      appBar: AppBar(
        toolbarHeight: toolbarHeight,
        title: const Text('Сравнение облигаций',
            maxLines: 2,
            style: TextStyle(
                fontFamily: 'Inter',
                fontSize: 18,
                fontWeight: FontWeight.w600)),
        actions: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Center(
                child: Text('${_selected.length}/3',
                    style: TextStyle(
                        color: context.dim, fontWeight: FontWeight.w600))),
          )
        ],
      ),
      bottomNavigationBar: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: OutlinedButton.icon(
            key: const ValueKey('comparison-change-selection'),
            style: OutlinedButton.styleFrom(
              foregroundColor: context.accent,
              backgroundColor: context.accent.withOpacity(.10),
              side: BorderSide(color: context.accent.withOpacity(.5)),
              minimumSize: const Size.fromHeight(48),
            ),
            onPressed: () => Navigator.of(context).pop(),
            icon: const Icon(Icons.bar_chart_rounded, size: 19),
            label: const Text('Изменить выбор',
                textAlign: TextAlign.center,
                style: TextStyle(fontFamily: 'Inter')),
          ),
        ),
      ),
      body: LayoutBuilder(builder: (context, constraints) {
        final available = math.max(1.0, constraints.maxWidth - 32);
        final width = _tableWidth(context, available, rows, gap);
        final scroll = width > available + .5;
        return ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
          children: [
            Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                runSpacing: 4,
                children: [
                  Text('Выбранные бумаги',
                      style: TextStyle(
                          color: context.dim,
                          fontSize: 13,
                          fontWeight: FontWeight.w600)),
                  Text('На 1 облигацию',
                      style: TextStyle(color: context.dim, fontSize: 12)),
                ]),
            if (scroll) ...[
              const SizedBox(height: 4),
              Text('Прокрутите сравнение вправо',
                  key: const ValueKey('comparison-horizontal-hint'),
                  style: TextStyle(color: context.dim, fontSize: 12)),
            ],
            const SizedBox(height: 10),
            Scrollbar(
              controller: _horizontal,
              thumbVisibility: scroll,
              notificationPredicate: (n) => n.metrics.axis == Axis.horizontal,
              child: SingleChildScrollView(
                key: const ValueKey('comparison-horizontal-scroll'),
                controller: _horizontal,
                scrollDirection: Axis.horizontal,
                child: SizedBox(
                    width: width,
                    child: Column(children: [
                      EqualHeightRow(gap: gap, children: [
                        for (var i = 0; i < _selected.length; i++)
                          _issueCard(_selected[i], i)
                      ]),
                      const SizedBox(height: 12),
                      ClipRRect(
                        borderRadius: AppRadius.all(AppRadius.md),
                        child: ColoredBox(
                          color: context.isDark
                              ? AppColors.darkSurface
                              : AppColors.lightSurface,
                          child: Column(children: [
                            for (var i = 0; i < rows.length; i++)
                              _metricRow(rows[i], gap, i == rows.length - 1),
                          ]),
                        ),
                      ),
                      if (scroll) const SizedBox(height: 9),
                    ])),
              ),
            ),
            const SizedBox(height: 12),
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Icon(Icons.info_outline_rounded, color: context.dim, size: 17),
              const SizedBox(width: 6),
              Expanded(
                  child: Text(
                      'Купоны — в валюте графика, без номинала. Доходность — в валюте номинала.\n≈ — оценка, н/д — нет данных.',
                      style: TextStyle(
                          color: context.dim, fontSize: 11.5, height: 1.35))),
            ]),
            const SizedBox(height: 6),
            if (_selected.any((q) => q.sourceField == 'cache'))
              Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Text(
                      'Котировки из кэша. Время цены можно посмотреть при нажатии.',
                      style: TextStyle(color: context.dim, fontSize: 12))),
            _status(),
          ],
        );
      }),
    );
  }
}
