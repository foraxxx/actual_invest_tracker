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
  final List<String>? notes;

  const _RowData(this.id, this.title, this.cells,
      {this.fontSize = 15.5, this.featured = false, this.notes});
}

class _BondComparisonScreenState extends State<BondComparisonScreen> {
  late final BondComparisonSources _sources;
  late final List<MoexQuote> _selected;
  final _schedules = <String, _ScheduleState>{};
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
      ], notes: [
        for (var i = 0; i < data.length; i++)
          _frequencyLabel(BondComparisonService.annualCouponFrequency(
              _selected[i], states[i].rows,
              now: _sources.now())),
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

  static String _frequencyLabel(int? frequency) {
    if (frequency == null) return 'Частота н/д';
    final last = frequency % 10;
    final teens = frequency % 100 >= 11 && frequency % 100 <= 14;
    final suffix = !teens && last >= 2 && last <= 4 ? 'раза' : 'раз';
    return '$frequency $suffix в год';
  }

  TextStyle _valueStyle(_RowData row, _Cell cell, {required bool compact}) =>
      TextStyle(
        fontSize: row.fontSize - (compact ? 1.5 : 0),
        fontWeight: row.featured ? FontWeight.w700 : FontWeight.w600,
        color: cell.subdued ? context.dim : context.colors.onSurface,
        fontFamily: 'Inter',
      );

  Color _issueColor(int i) =>
      [AppColors.info, AppColors.violet, AppColors.cyan][i];

  Widget _issueNumber(int i) {
    final color = _issueColor(i);
    // The marker can grow with the text, independently of the 48dp remove hit
    // target. It is also used to identify values in the large-text layout.
    final size =
        math.max(23.0, MediaQuery.textScalerOf(context).scale(12) * 1.6);
    return Container(
      width: size,
      height: size,
      decoration:
          BoxDecoration(color: color.withOpacity(.18), shape: BoxShape.circle),
      alignment: Alignment.center,
      child: Text('${i + 1}',
          style: TextStyle(
              fontWeight: FontWeight.w700,
              fontSize: 12,
              color: color,
              fontFamily: 'Inter')),
    );
  }

  Widget _issueCard(MoexQuote q, int i,
      {required bool compact, required bool stacked}) {
    final title = q.shortName.trim().isEmpty ? q.ticker : q.shortName.trim();
    final remove = SizedBox.square(
      dimension: 48,
      child: IconButton(
        key: ValueKey('comparison-remove-${_key(q.ticker)}'),
        tooltip: 'Убрать ${q.ticker} из сравнения',
        icon: const Icon(Icons.close_rounded, size: 19),
        color: context.dim,
        padding: EdgeInsets.zero,
        onPressed: () => _remove(q),
      ),
    );
    final name = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Tooltip(
          message: '$title · ${q.ticker}',
          child: Text(title,
              maxLines: stacked ? null : 3,
              overflow: stacked ? null : TextOverflow.ellipsis,
              style: TextStyle(
                  fontSize: compact ? 13.5 : 15,
                  fontWeight: FontWeight.w600,
                  fontFamily: 'Inter')),
        ),
        const SizedBox(height: 4),
        // Unlike the title, never truncate the instrument identifier. Long
        // tickers/ISINs may wrap at the exact same column width as the data.
        Text(q.ticker,
            style: TextStyle(
                fontSize: compact ? 10.5 : 11.5,
                color: context.dim,
                fontFamily: 'Inter')),
      ],
    );
    return Container(
      key: ValueKey('comparison-issue-${_key(q.ticker)}'),
      decoration: BoxDecoration(
        borderRadius: AppRadius.all(AppRadius.sm),
        color: context.isDark ? AppColors.darkSurface : AppColors.lightSurface,
      ),
      padding: compact
          ? const EdgeInsets.fromLTRB(6, 0, 3, 10)
          : const EdgeInsets.fromLTRB(9, 4, 6, 12),
      child: stacked
          ? Row(children: [
              _issueNumber(i),
              const SizedBox(width: 8),
              Expanded(child: name),
              remove,
            ])
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(children: [_issueNumber(i), const Spacer(), remove]),
                name,
              ],
            ),
    );
  }

  Widget _cell(_RowData row, _Cell cell, int i,
      {required bool compact, required bool stacked}) {
    final value = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment:
          stacked ? CrossAxisAlignment.end : CrossAxisAlignment.center,
      children: [
        if (row.notes != null) ...[
          SizedBox(
            height: MediaQuery.textScalerOf(context).scale(11) * 1.35,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: stacked ? Alignment.centerRight : Alignment.center,
              child: Text(row.notes![i],
                  key: ValueKey(
                      'comparison-frequency-${_key(_selected[i].ticker)}'),
                  maxLines: 1,
                  softWrap: false,
                  style: TextStyle(
                      fontSize: 11,
                      height: 1.2,
                      color: context.dim,
                      fontWeight: FontWeight.w500,
                      fontFamily: 'Inter')),
            ),
          ),
          const SizedBox(height: 3),
        ],
        for (final line in cell.lines)
          // Fit the WHOLE amount/date (including currency and every digit) at
          // the allotted width. Never wrap or ellipsize monetary values, and
          // only shrink when needed. Mixed-currency totals have one full line
          // per currency, not separate number and currency fragments.
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: stacked ? Alignment.centerRight : Alignment.center,
            child: Text(line,
                maxLines: 1,
                softWrap: false,
                textAlign: stacked ? TextAlign.right : TextAlign.center,
                style: _valueStyle(row, cell, compact: compact)),
          ),
      ],
    );
    // Always retain the entire number in its full-size tooltip on long press,
    // alongside its source/explanation if present.
    final content = Tooltip(
        message: [
          if (row.notes != null) row.notes![i],
          ...cell.lines,
          if (cell.tooltip != null) cell.tooltip!,
        ].join('\n'),
        child: value);
    final padding = compact ? 2.0 : 4.0;
    return Padding(
      key: ValueKey('comparison-cell-${row.id}-${_key(_selected[i].ticker)}'),
      padding: EdgeInsets.symmetric(horizontal: padding),
      child: Semantics(
          label: '${_selected[i].ticker}. ${row.title}', child: content),
    );
  }

  Widget _metricRow(_RowData row, double gap, bool last,
          {required bool compact, required bool stacked}) =>
      DecoratedBox(
        key: ValueKey('comparison-metric-${row.id}'),
        decoration: BoxDecoration(
          color: row.featured
              ? context.accent.withOpacity(context.isDark ? .065 : .08)
              : null,
          border:
              last ? null : Border(bottom: BorderSide(color: context.hairline)),
        ),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: row.featured ? 69 : 62),
          child: Padding(
            padding: EdgeInsets.symmetric(vertical: compact ? 10 : 12),
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Padding(
                      padding:
                          EdgeInsets.symmetric(horizontal: compact ? 10 : 13),
                      child: Text(row.title,
                          style: TextStyle(
                              fontSize: 12.8,
                              fontWeight: FontWeight.w600,
                              color: context.dim))),
                  SizedBox(height: compact ? 7 : 9),
                  if (stacked)
                    // At very large accessibility scales don't force the text
                    // back to a tiny font just to preserve narrow columns.
                    // Every metric remains in the same order, with all issues
                    // identified by the same numbered markers as the header.
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      child: Column(children: [
                        for (var i = 0; i < row.cells.length; i++) ...[
                          if (i > 0) const SizedBox(height: 8),
                          Row(children: [
                            _issueNumber(i),
                            const SizedBox(width: 8),
                            Expanded(
                                child: _cell(row, row.cells[i], i,
                                    compact: false, stacked: true)),
                          ]),
                        ],
                      ]),
                    )
                  else
                    Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          for (var i = 0; i < row.cells.length; i++) ...[
                            if (i > 0) SizedBox(width: gap),
                            Expanded(
                                child: _cell(row, row.cells[i], i,
                                    compact: compact, stacked: false)),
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
      body: SafeArea(
          top: false,
          bottom: false,
          child: LayoutBuilder(builder: (context, constraints) {
            // The viewport is authoritative. Both cards and rows divide the same
            // width into equal columns (including the same gaps); no text can
            // enlarge the comparison beyond it.
            final inset = constraints.maxWidth < 360 ? 10.0 : 12.0;
            final gap = _selected.length == 2 ? 8.0 : 4.0;
            final columnWidth = (constraints.maxWidth -
                    inset * 2 -
                    gap * (_selected.length - 1)) /
                _selected.length;
            final scaler = MediaQuery.textScalerOf(context);
            final stacked = columnWidth < 84 ||
                (scaler.scale(14) > 18.5 && columnWidth < scaler.scale(90));
            final compact = !stacked && columnWidth < 116;
            return ListView(
              padding: EdgeInsets.fromLTRB(inset, 8, inset, 16),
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
                const SizedBox(height: 10),
                if (stacked)
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (var i = 0; i < _selected.length; i++) ...[
                        if (i > 0) const SizedBox(height: 6),
                        _issueCard(_selected[i], i,
                            compact: false, stacked: true),
                      ],
                    ],
                  )
                else
                  EqualHeightRow(gap: gap, children: [
                    for (var i = 0; i < _selected.length; i++)
                      _issueCard(_selected[i], i,
                          compact: compact, stacked: false),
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
                        _metricRow(rows[i], gap, i == rows.length - 1,
                            compact: compact, stacked: stacked),
                    ]),
                  ),
                ),
                const SizedBox(height: 12),
                Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Icon(Icons.info_outline_rounded,
                      color: context.dim, size: 17),
                  const SizedBox(width: 6),
                  Expanded(
                      child: Text(
                          'Купоны — в валюте графика, без номинала. Доходность — в валюте номинала.\n≈ — оценка, н/д — нет данных.',
                          style: TextStyle(
                              color: context.dim,
                              fontSize: 11.5,
                              height: 1.35))),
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
          })),
    );
  }
}
