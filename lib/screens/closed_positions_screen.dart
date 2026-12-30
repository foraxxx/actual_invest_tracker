import 'package:flutter/material.dart';
import '../design/fields.dart';
import '../design/format.dart';
import '../design/motion.dart';
import '../design/surfaces.dart';
import '../design/tokens.dart';
import '../models/purchase.dart';
import '../models/income.dart';
import '../services/closed_positions_service.dart';
import '../services/currency_service.dart';
import '../widgets/ticker_avatar.dart';

String _typeName(AssetType t) => switch (t) {
      AssetType.stock => 'Акция',
      AssetType.bond => 'Облигация',
      AssetType.etf => 'Фонд',
      AssetType.currency => 'Валюта',
      AssetType.other => 'Другое',
    };
String _positions(int n) =>
    '$n ${Fmt.plural(n, 'позиция', 'позиции', 'позиций')}';
String _days(int n) => '$n ${Fmt.plural(n, 'день', 'дня', 'дней')}';

/// The entry card is separate from transaction filters: older cycles remain
/// accessible even with the current-year filter on the Deals page.
class ClosedPositionsEntry extends StatelessWidget {
  final int count;
  final VoidCallback onTap;
  const ClosedPositionsEntry(
      {super.key, required this.count, required this.onTap});

  @override
  Widget build(BuildContext context) => AppCard(
        onTap: onTap,
        padding: const EdgeInsets.all(12),
        border: Border.all(color: context.accent.withOpacity(.4)),
        color: context.accent.withOpacity(context.isDark ? .12 : .08),
        child: Row(children: [
          Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                  color: context.accent.withOpacity(.14),
                  borderRadius: AppRadius.all(AppRadius.sm)),
              child: Icon(Icons.inventory_2_outlined,
                  color: context.accent, size: 23)),
          const SizedBox(width: 12),
          Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                const Text('Архив закрытых позиций',
                    style:
                        TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
                const SizedBox(height: 3),
                Text(
                    count == 0
                        ? 'История завершённых инвестиций'
                        : _positions(count),
                    style: TextStyle(color: context.accent, fontSize: 12)),
              ])),
          const SizedBox(width: 8),
          Icon(Icons.chevron_right_rounded, color: context.accent),
        ]),
      );
}

enum _ArchiveSort { closeDate, profit, duration }

class ClosedPositionsScreen extends StatefulWidget {
  final ClosedPositionsArchive archive;
  final String portfolioName;
  const ClosedPositionsScreen(
      {super.key, required this.archive, required this.portfolioName});

  @override
  State<ClosedPositionsScreen> createState() => _ClosedPositionsScreenState();
}

class _ClosedPositionsScreenState extends State<ClosedPositionsScreen> {
  final _query = TextEditingController();
  AssetType? _type;
  int? _year;
  _ArchiveSort _sort = _ArchiveSort.closeDate;

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  List<ClosedPosition> get _filtered {
    final q = _query.text.trim().toLowerCase();
    final list = widget.archive.positions
        .where((p) =>
            (_type == null || p.type == _type) &&
            (_year == null || p.closedAt.year == _year) &&
            (q.isEmpty ||
                p.ticker.toLowerCase().contains(q) ||
                p.name.toLowerCase().contains(q)))
        .toList();
    // Preserve the deterministic archive order for ties.
    if (_sort != _ArchiveSort.closeDate) {
      list.sort((a, b) {
        final primary = _sort == _ArchiveSort.profit
            ? b.resultRub.compareTo(a.resultRub)
            : b.holdingDays.compareTo(a.holdingDays);
        if (primary != 0) return primary;
        final date = b.closedAt.compareTo(a.closedAt);
        return date != 0 ? date : a.id.compareTo(b.id);
      });
    }
    return list;
  }

  @override
  Widget build(BuildContext context) {
    final yearList = widget.archive.positions
        .map((p) => p.closedAt.year)
        .toSet()
        .toList()
      ..sort((a, b) => b.compareTo(a));
    final list = _filtered;
    return Scaffold(
      appBar: _archiveBar(context, 'Закрытые позиции'),
      body: SafeArea(
          top: false,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
            children: [
              Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(widget.portfolioName,
                        style: TextStyle(color: context.dim, fontSize: 13)),
                    _yearMenu(yearList),
                  ]),
              const SizedBox(height: 10),
              _summary(list),
              const SizedBox(height: 10),
              AppSearchField(
                  controller: _query,
                  hint: 'Поиск закрытых бумаг',
                  onChanged: (_) => setState(() {})),
              const SizedBox(height: 8),
              Wrap(spacing: 8, runSpacing: 5, children: [
                _chip(null, 'Все'),
                _chip(AssetType.stock, 'Акции'),
                _chip(AssetType.bond, 'Облигации'),
                if (widget.archive.positions
                    .any((p) => p.type == AssetType.etf))
                  _chip(AssetType.etf, 'Фонды'),
                if (widget.archive.positions
                    .any((p) => p.type == AssetType.currency))
                  _chip(AssetType.currency, 'Валюты'),
                if (widget.archive.positions
                    .any((p) => p.type == AssetType.other))
                  _chip(AssetType.other, 'Другое'),
              ]),
              _sortMenu(),
              if (list.isEmpty)
                EmptyState(
                    icon: Icons.inventory_2_outlined,
                    title: widget.archive.positions.isEmpty
                        ? 'Закрытых позиций пока нет'
                        : 'Ничего не найдено',
                    subtitle: widget.archive.positions.isEmpty
                        ? 'Когда продадите все бумаги позиции, завершённый цикл появится здесь.'
                        : 'Измените поиск или фильтры.'),
              for (final p in list) ...[
                _positionCard(p),
                const SizedBox(height: 9),
              ],
              if (widget.archive.unassignedPayouts.isNotEmpty) ...[
                const SizedBox(height: 4),
                AppCard(
                    onTap: () => Navigator.of(context).push(AppPageRoute(
                        builder: (_) => _OperationsScreen(
                            title: 'Нераспределённые выплаты',
                            trades: const [],
                            payouts: widget.archive.unassignedPayouts))),
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text('Выплаты вне расчёта',
                              style: TextStyle(
                                  fontWeight: FontWeight.w700, fontSize: 15)),
                          const SizedBox(height: 5),
                          _Money(widget.archive.unassignedPayoutRub,
                              signed: false),
                          const SizedBox(height: 5),
                          Text(
                              '${widget.archive.unassignedPayouts.length} ${Fmt.plural(widget.archive.unassignedPayouts.length, 'выплата', 'выплаты', 'выплат')} · по всему архиву',
                              style:
                                  TextStyle(color: context.dim, fontSize: 12)),
                          const SizedBox(height: 4),
                          Text(
                              'Даты получения вне единственного цикла владения. Не прибавлены к его результату.',
                              style:
                                  TextStyle(color: context.dim, fontSize: 12))
                        ])),
              ],
              if (widget.archive.excludedTradeCount > 0) ...[
                const SizedBox(height: 10),
                _Info(
                    'Не включено сделок: ${widget.archive.excludedTradeCount}. Нет полного исходного объёма покупки или данные сделки некорректны.'),
              ],
              const SizedBox(height: 10),
              const _Info(
                  'Выплаты отнесены по датам получения, а не датам фиксации права. Суммы в рублях по курсам приложения на даты операций.'),
            ],
          )),
    );
  }

  Widget _yearMenu(List<int> years) => PopupMenuButton<int>(
        tooltip: 'Год закрытия',
        initialValue: _year ?? 0,
        onSelected: (v) => setState(() => _year = v == 0 ? null : v),
        itemBuilder: (_) => [
          const PopupMenuItem(value: 0, child: Text('Все годы')),
          for (final year in years)
            PopupMenuItem(value: year, child: Text('$year'))
        ],
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          decoration: BoxDecoration(
              color: context.isDark
                  ? AppColors.darkSurfaceHigh
                  : AppColors.lightSurfaceHigh,
              borderRadius: AppRadius.all(AppRadius.sm)),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Text(_year?.toString() ?? 'Все годы',
                style: const TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(width: 5),
            const Icon(Icons.expand_more_rounded, size: 18),
          ]),
        ),
      );

  Widget _chip(AssetType? type, String label) => ChoiceChip(
        label: Text(label),
        selected: _type == type,
        onSelected: (_) => setState(() => _type = type),
        showCheckmark: false,
      );

  Widget _sortMenu() => Align(
      alignment: Alignment.centerLeft,
      child: PopupMenuButton<_ArchiveSort>(
        tooltip: 'Сортировка позиций',
        initialValue: _sort,
        onSelected: (v) => setState(() => _sort = v),
        itemBuilder: (_) => const [
          PopupMenuItem(
              value: _ArchiveSort.closeDate, child: Text('По дате закрытия')),
          PopupMenuItem(
              value: _ArchiveSort.profit, child: Text('По результату')),
          PopupMenuItem(
              value: _ArchiveSort.duration, child: Text('По сроку владения')),
        ],
        child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Row(children: [
              Expanded(
                  child: Text(
                      switch (_sort) {
                        _ArchiveSort.closeDate => 'По дате закрытия',
                        _ArchiveSort.profit => 'По результату',
                        _ArchiveSort.duration => 'По сроку владения',
                      },
                      style: TextStyle(color: context.dim))),
              Icon(Icons.expand_more_rounded, color: context.dim)
            ])),
      ));

  Widget _summary(List<ClosedPosition> list) {
    final total = list.fold(0.0, (s, p) => s + p.resultRub);
    final net = list.fold(0.0, (s, p) => s + p.payoutNetRub);
    double? sumKnown(double? Function(ClosedPosition) get) {
      var s = 0.0;
      for (final p in list) {
        final v = get(p);
        if (v == null) return null;
        s += v;
      }
      return s;
    }

    final price = sumKnown((p) => p.cleanResultRub);
    final accrued = sumKnown((p) => p.accruedBalanceRub);
    final fees = sumKnown((p) => p.commissionsRub);
    final residual = total - net - (price ?? 0) - (accrued ?? 0) + (fees ?? 0);
    return AppCard(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      _dim(context, 'Чистый результат'),
      const SizedBox(height: 5),
      Wrap(
          spacing: 7,
          runSpacing: 6,
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            _Money(total, size: 30, weight: FontWeight.w800),
            _dim(context, _positions(list.length)),
          ]),
      const SizedBox(height: 3),
      _dim(context, 'По записанным сделкам и выплатам', size: 11),
      const Divider(height: 21),
      _twoStats(context, 'Изменение цены', price, 'Выплаты (нетто)', net),
      const SizedBox(height: 11),
      _metricLine(context, 'НКД', accrued, size: 12),
      const SizedBox(height: 4),
      _metricLine(context, 'Комиссии', fees == null ? null : -fees, size: 12),
      if (list.any((p) => !p.breakdownComplete)) ...[
        const SizedBox(height: 4),
        _metricLine(context, 'Неразделённая часть*', residual, size: 12),
        _dim(context,
            '* Денежный результат сделок, не показанный отдельными строками.',
            size: 11),
      ],
    ]));
  }

  Widget _positionCard(ClosedPosition p) => AppCard(
        onTap: () => Navigator.of(context).push(AppPageRoute(
            builder: (_) => ClosedPositionDetailScreen(position: p))),
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            TickerAvatar(ticker: p.ticker, size: 38, glow: false),
            const SizedBox(width: 10),
            Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                  Text(p.name,
                      style: const TextStyle(
                          fontSize: 15, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 3),
                  _dim(context, '${_typeName(p.type)} · ${p.ticker}'),
                ])),
            const SizedBox(width: 8),
            Icon(Icons.chevron_right_rounded, color: context.dim),
          ]),
          const SizedBox(height: 6),
          Align(
              alignment: Alignment.centerRight,
              child: _Money(p.resultRub, size: 18, weight: FontWeight.w800)),
          const Divider(height: 17),
          _twoStats(context, 'Изм. цены', p.cleanResultRub, 'Выплаты (нетто)',
              p.payoutNetRub),
          const SizedBox(height: 8),
          _dim(context,
              'Закрыта ${Fmt.date(p.closedAt)} · ${_days(p.holdingDays)}'),
        ]),
      );
}

class ClosedPositionDetailScreen extends StatelessWidget {
  final ClosedPosition position;
  const ClosedPositionDetailScreen({super.key, required this.position});

  @override
  Widget build(BuildContext context) {
    final p = position;
    return Scaffold(
      appBar: _archiveBar(context, 'Закрытая позиция'),
      body: SafeArea(
          top: false,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
            children: [
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                TickerAvatar(ticker: p.ticker, size: 44, glow: false),
                const SizedBox(width: 12),
                Expanded(
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                      Text(p.name,
                          style: const TextStyle(
                              fontSize: 19, fontWeight: FontWeight.w800)),
                      const SizedBox(height: 4),
                      _dim(context, '${p.ticker} · ${_typeName(p.type)}'),
                      const SizedBox(height: 4),
                      const Text('Закрыта',
                          style: TextStyle(
                              color: AppColors.positive,
                              fontWeight: FontWeight.w600,
                              fontSize: 12)),
                    ])),
              ]),
              const SizedBox(height: 13),
              AppCard(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                    _dim(context, 'Чистый результат'),
                    const SizedBox(height: 6),
                    _Money(p.resultRub, size: 30, weight: FontWeight.w800),
                    const SizedBox(height: 5),
                    _dim(context, 'По записанным сделкам и выплатам', size: 11),
                    const SizedBox(height: 4),
                    _dim(context,
                        '${Fmt.qty(p.quantity)} из ${Fmt.qty(p.quantity)} продано'),
                  ])),
              const SizedBox(height: 10),
              AppCard(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                    Wrap(
                        spacing: 8,
                        runSpacing: 3,
                        alignment: WrapAlignment.spaceBetween,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          _dim(context, 'Период владения'),
                          Text(_days(p.holdingDays),
                              style: const TextStyle(
                                  fontWeight: FontWeight.w700, fontSize: 17))
                        ]),
                    const SizedBox(height: 16),
                    Row(children: [
                      Icon(Icons.circle, size: 10, color: context.accent),
                      Expanded(
                          child: Container(
                              height: 2,
                              color: context.accent.withOpacity(.55))),
                      Icon(Icons.circle, size: 10, color: context.accent)
                    ]),
                    const SizedBox(height: 10),
                    LayoutBuilder(builder: (context, constraints) {
                      final stacked = constraints.maxWidth < 220 ||
                          MediaQuery.textScalerOf(context).scale(14) > 20;
                      final a =
                          _dateLabel(context, p.openedAt, 'Первая покупка');
                      final b = _dateLabel(
                          context, p.closedAt, 'Полная продажа',
                          right: !stacked);
                      return stacked
                          ? Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [a, const SizedBox(height: 9), b])
                          : Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                  Expanded(child: a),
                                  const SizedBox(width: 8),
                                  Expanded(child: b)
                                ]);
                    }),
                  ])),
              const SizedBox(height: 10),
              AppCard(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                    const Text('Из чего сложился итог',
                        style: TextStyle(
                            fontWeight: FontWeight.w700, fontSize: 17)),
                    const SizedBox(height: 12),
                    _detailRow(
                        context, 'Изменение чистой цены', p.cleanResultRub,
                        pair: p.cleanBoughtRub == null || p.cleanSoldRub == null
                            ? null
                            : (p.cleanBoughtRub!, p.cleanSoldRub!),
                        pairLabel: 'покупки → продажи'),
                    if (p.type == AssetType.bond ||
                        p.accruedBalanceRub == null) ...[
                      const Divider(height: 19),
                      _detailRow(context, 'Сальдо НКД', p.accruedBalanceRub,
                          pair: p.accruedPaidRub == null ||
                                  p.accruedReceivedRub == null
                              ? null
                              : (p.accruedPaidRub!, p.accruedReceivedRub!),
                          pairLabel: 'уплачено → получено'),
                    ],
                    const Divider(height: 19),
                    _detailRow(
                        context,
                        p.type == AssetType.bond
                            ? 'Купоны после налога'
                            : p.type == AssetType.stock
                                ? 'Дивиденды после налога'
                                : 'Выплаты после налога',
                        p.payoutNetRub,
                        pair: (p.grossPayoutRub, p.payoutTaxRub),
                        pairLabel: 'начислено → удержано по записям'),
                    if (p.netCouponRub != 0 && p.netDividendRub != 0) ...[
                      const SizedBox(height: 4),
                      _metricLine(context, 'Купоны', p.netCouponRub, size: 12),
                      const SizedBox(height: 4),
                      _metricLine(context, 'Дивиденды', p.netDividendRub,
                          size: 12),
                    ],
                    const Divider(height: 19),
                    _detailRow(context, 'Комиссии',
                        p.commissionsRub == null ? null : -p.commissionsRub!),
                    if (!p.breakdownComplete) ...[
                      const Divider(height: 19),
                      _detailRow(context, 'Неразделённая часть',
                          p.unseparatedTradeRub),
                      _dim(context,
                          'В старых сделках нет полной разбивки цены, НКД и расходов. Общий денежный поток сохранён.',
                          size: 11),
                    ],
                    const Divider(height: 19),
                    _detailRow(
                        context,
                        'Налог с продажи (расч.)',
                        p.estimatedSaleTaxRub == null
                            ? null
                            : -p.estimatedSaleTaxRub!),
                    _dim(context,
                        'Расчётная сумма не является удержанным налогом.',
                        size: 11),
                    const Divider(height: 20),
                    _metricLine(context, 'Итог по записям', p.resultRub,
                        size: 19, weight: FontWeight.w800),
                    if (p.resultAfterEstimatedTaxRub != null &&
                        p.estimatedSaleTaxRub != 0) ...[
                      const SizedBox(height: 8),
                      _metricLine(context, 'После расчётного налога',
                          p.resultAfterEstimatedTaxRub,
                          size: 13),
                    ],
                  ])),
              const SizedBox(height: 10),
              AppCard(
                  onTap: () => Navigator.of(context).push(AppPageRoute(
                      builder: (_) => _OperationsScreen(
                          title: 'Сделки и выплаты',
                          trades: p.trades,
                          payouts: p.payouts))),
                  child: Row(children: [
                    Icon(Icons.receipt_long_rounded, color: context.accent),
                    const SizedBox(width: 10),
                    Expanded(
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                          const Text('Сделки и выплаты',
                              style: TextStyle(
                                  fontWeight: FontWeight.w700, fontSize: 15)),
                          const SizedBox(height: 3),
                          _dim(context,
                              '${p.trades.length} ${Fmt.deals(p.trades.length)} · ${p.payouts.length} ${Fmt.plural(p.payouts.length, 'выплата', 'выплаты', 'выплат')}'),
                        ])),
                    Icon(Icons.chevron_right_rounded, color: context.dim),
                  ])),
              const SizedBox(height: 13),
              const _Info(
                  'Учтены известные расходы и налоги из записей. Выплаты по датам получения; если НКД неизвестен, отображается «Нет данных». Курсы на даты операций могут быть резервными, если история недоступна.'),
            ],
          )),
    );
  }

  Widget _dateLabel(BuildContext context, DateTime date, String label,
          {bool right = false}) =>
      Column(
          crossAxisAlignment:
              right ? CrossAxisAlignment.end : CrossAxisAlignment.start,
          children: [
            Text(Fmt.date(date),
                style: const TextStyle(fontWeight: FontWeight.w700)),
            const SizedBox(height: 3),
            Text(label,
                textAlign: right ? TextAlign.right : TextAlign.left,
                style: TextStyle(color: context.dim, fontSize: 12))
          ]);
}

class _OperationsScreen extends StatelessWidget {
  final String title;
  final List<Purchase> trades;
  final List<Income> payouts;
  const _OperationsScreen(
      {required this.title, required this.trades, required this.payouts});

  @override
  Widget build(BuildContext context) {
    final entries =
        <({DateTime date, String title, String detail, double rub})>[
      for (final p in trades)
        (
          date: p.date,
          title: '${p.isSell ? 'Продажа' : 'Покупка'} · ${p.ticker}',
          detail: '${Fmt.qty(p.quantity)} шт · ${Fmt.date(p.date)}',
          rub: CurrencyService.toRub(p.cashFlow, p.currency, date: p.date)
        ),
      for (final i in payouts)
        (
          date: i.date,
          title:
              '${i.type == IncomeType.coupon ? 'Купон' : 'Дивиденды'} · ${i.ticker}',
          detail: '${Fmt.date(i.date)} · после записанного налога',
          rub: CurrencyService.toRub(i.amountNet, i.currency, date: i.date)
        ),
    ]..sort((a, b) => b.date.compareTo(a.date));
    return Scaffold(
        appBar: _archiveBar(context, title),
        body: SafeArea(
            top: false,
            child: ListView(padding: const EdgeInsets.all(16), children: [
              for (final e in entries) ...[
                AppCard(
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                      Text(e.title,
                          style: const TextStyle(fontWeight: FontWeight.w700)),
                      const SizedBox(height: 4),
                      _dim(context, e.detail),
                      const SizedBox(height: 6),
                      Align(
                          alignment: Alignment.centerRight,
                          child: _Money(e.rub)),
                    ])),
                const SizedBox(height: 9),
              ],
            ])));
  }
}

AppBar _archiveBar(BuildContext context, String title) => AppBar(
      title: Text(title,
          maxLines: 2,
          style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 19)),
      titleSpacing: 0,
      toolbarHeight: MediaQuery.textScalerOf(context).scale(19) > 27 ? 92 : 56,
    );

Widget _dim(BuildContext context, String text, {double size = 12}) =>
    Text(text, style: TextStyle(color: context.dim, fontSize: size));

class _Money extends StatelessWidget {
  final double? value;
  final bool signed;
  final double size;
  final FontWeight weight;
  const _Money(this.value,
      {this.signed = true, this.size = 15, this.weight = FontWeight.w700});
  @override
  Widget build(BuildContext context) {
    final v = value;
    if (v == null) {
      return Text('Нет данных',
          style: TextStyle(
              fontSize: size.clamp(11, 14).toDouble(), color: context.dim));
    }
    final formatted =
        signed && v.abs() >= .005 ? Fmt.signedMoney(v) : Fmt.money(v);
    return HiddenAmount.forText(formatted,
        fontSize: size,
        active: true,
        child: Text(formatted,
            textAlign: TextAlign.right,
            style: TextStyle(
                fontSize: size,
                fontWeight: weight,
                color: signed ? AppColors.pnl(v) : null)));
  }
}

Widget _metricLine(BuildContext context, String label, double? value,
        {double size = 14, FontWeight weight = FontWeight.w600}) =>
    LayoutBuilder(builder: (context, constraints) {
      final labelText =
          Text(label, style: TextStyle(fontSize: size, fontWeight: weight));
      final amount = _Money(value, size: size, weight: weight);
      if (MediaQuery.textScalerOf(context).scale(size) > 24 ||
          constraints.maxWidth < 220) {
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          labelText,
          const SizedBox(height: 4),
          Align(alignment: Alignment.centerRight, child: amount)
        ]);
      }
      return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(child: labelText),
        const SizedBox(width: 8),
        Flexible(child: Align(alignment: Alignment.centerRight, child: amount)),
      ]);
    });

Widget _detailRow(BuildContext context, String label, double? value,
        {(double, double)? pair, String? pairLabel}) =>
    Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      _metricLine(context, label, value),
      if (pair != null) ...[
        const SizedBox(height: 3),
        Wrap(
            spacing: 5,
            runSpacing: 3,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _Money(pair.$1,
                  size: 11, signed: false, weight: FontWeight.normal),
              _dim(context, '→', size: 11),
              _Money(pair.$2,
                  size: 11, signed: false, weight: FontWeight.normal),
            ]),
        if (pairLabel != null) _dim(context, pairLabel, size: 11),
      ],
    ]);

Widget _twoStats(
        BuildContext context, String a, double? x, String b, double? y) =>
    LayoutBuilder(builder: (context, constraints) {
      Widget stat(String label, double? value) =>
          Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            _dim(context, label),
            const SizedBox(height: 4),
            _Money(value, size: 15),
          ]);
      if (constraints.maxWidth < 220 ||
          MediaQuery.textScalerOf(context).scale(15) > 22) {
        return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [stat(a, x), const SizedBox(height: 8), stat(b, y)]);
      }
      return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(child: stat(a, x)),
        const SizedBox(width: 12),
        Expanded(child: stat(b, y))
      ]);
    });

class _Info extends StatelessWidget {
  final String text;
  const _Info(this.text);
  @override
  Widget build(BuildContext context) =>
      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(Icons.info_outline_rounded, size: 18, color: context.dim),
        const SizedBox(width: 8),
        Expanded(
            child:
                Text(text, style: TextStyle(fontSize: 12, color: context.dim))),
      ]);
}
