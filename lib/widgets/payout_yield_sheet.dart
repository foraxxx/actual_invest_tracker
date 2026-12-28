import 'package:flutter/material.dart';

import '../design/fields.dart';
import '../design/format.dart';
import '../design/surfaces.dart';
import '../design/tokens.dart';
import '../services/payout_calendar_service.dart';
import '../services/payout_yield_service.dart';
import 'ticker_avatar.dart';
import 'year_bars.dart';

/// Процент с запятой: «10,9%».
String yieldPct(double v) => '${Fmt.group(v, decimals: 1)}%';

/// Окно «Доходность выплат»: сколько процентов в год вложенные деньги
/// приносят выплатами — в целом, по годам и по каждой бумаге.
Future<void> showPayoutYieldSheet(BuildContext context) =>
    showAppSheet<void>(context: context, builder: (_) => const _PayoutYieldSheet());

class _PayoutYieldSheet extends StatefulWidget {
  const _PayoutYieldSheet();

  @override
  State<_PayoutYieldSheet> createState() => _PayoutYieldSheetState();
}

class _PayoutYieldSheetState extends State<_PayoutYieldSheet> {
  PayoutKind _kind = PayoutKind.all;
  bool _all = false;

  static const _labels = {
    PayoutKind.all: 'Все',
    PayoutKind.dividends: 'Дивиденды',
    PayoutKind.coupons: 'Купоны',
  };

  void _info() {
    showInfoSheet(
      context,
      parts: const [
        ('К средней цене', 'сколько выплат пришло на счёт за последние 12 месяцев (уже после налога) '
            'на каждый рубль, который вы потратили на эти бумаги.'),
        ('К текущей цене', 'те же выплаты, но к тому, сколько эти бумаги стоят сейчас.'),
        ('За прошлый год', 'выплаты за календарный год к деньгам, вложенным в эти бумаги на его конец.'),
        ('Красным «к текущей»', 'отмечены бумаги, которые сейчас выгоднее, чем были у вас при покупке.'),
      ],
      footer: 'Рост цены сюда не входит — он учтён в общей доходности на главной.',
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = PayoutYieldService.summary(_kind);
    final years = s.byYear.keys.toList()..sort();
    final now = DateTime.now().year;
    final rows = _all ? s.rows : s.rows.take(6).toList();
    final maxYield = s.rows.isEmpty ? 1.0 : s.rows.first.toCost;
    String money(double v) => Fmt.money(v);

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 28),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            SheetHeader(
              title: 'Доходность выплат',
              subtitle: 'Сколько процентов в год приносят ваши деньги',
              trailing: IconButton(icon: const Icon(Icons.info_outline_rounded), onPressed: _info),
            ),
            const SizedBox(height: 8),
            // Главное — сколько денег пришло; проценты — плитками ниже.
            AppCard(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Пришло за 12 месяцев', style: TextStyle(fontSize: 12.5, color: context.dim)),
                  const SizedBox(height: 2),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(
                      s.income <= 0 ? 'Выплат не было' : money(s.income),
                      style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w700, color: AppColors.positive),
                    ),
                  ),
                  const SizedBox(height: 12),
                  PayoutYieldMetrics(summary: s),
                ],
              ),
            ),
            const SizedBox(height: 12),
            SegmentedToggle<PayoutKind>(
              values: PayoutKind.values,
              selected: _kind,
              labelOf: (k) => _labels[k]!,
              onChanged: (k) => setState(() {
                _kind = k;
                _all = false;
              }),
            ),
            if (years.isNotEmpty) ...[
              _caption(context, 'ПО ГОДАМ, ₽'),
              AppCard(
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    YearBars(
                      color: AppColors.positive,
                      format: (v) => Fmt.group(v),
                      bars: [
                        for (int i = 0; i < years.length; i++)
                          YearBar(
                            year: years[i],
                            parts: [BarPart(s.byYear[years[i]]!)],
                            top: _growth(years, i, s.byYear, now),
                            topColor: _growthColor(years, i, s.byYear),
                          ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Пришло на счёт после налога. $now — по сегодня, поэтому без сравнения',
                      style: TextStyle(fontSize: 11, color: context.dim),
                    ),
                  ],
                ),
              ),
            ],
            _caption(context, 'ПО БУМАГАМ — К ЦЕНЕ ПОКУПКИ'),
            AppCard(
              padding: const EdgeInsets.fromLTRB(14, 4, 14, 4),
              child: Column(
                children: [
                  if (s.rows.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      child: Text('Выплат за 12 месяцев пока нет', style: TextStyle(color: context.dim)),
                    ),
                  for (final r in rows)
                    PayoutYieldPositionRow(
                      row: r, maxYield: maxYield, name: PayoutCalendarService.nameOf(r.ticker),
                      avatar: TickerAvatar(ticker: r.ticker, size: 34, glow: false),
                    ),
                  if (!_all && s.rows.length > 6)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton(
                        onPressed: () => setState(() => _all = true),
                        child: Text('Показать все ${s.rows.length} ›'),
                      ),
                    ),
                  if (s.without.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              'Без выплат за 12 месяцев: ${s.without.take(6).join(', ')}'
                              '${s.without.length > 6 ? ' и ещё ${s.without.length - 6}' : ''} — не входят в расчёт',
                              style: TextStyle(fontSize: 11.5, color: context.dim),
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  String? _growth(List<int> years, int i, Map<int, double> by, int now) {
    if (i == 0 || years[i] >= now) return null;
    final prev = by[years[i - 1]] ?? 0;
    if (prev <= 0 || years[i - 1] != years[i] - 1) return null;
    final g = (by[years[i]]! / prev - 1) * 100;
    return '${g >= 0 ? '+' : '−'}${Fmt.group(g.abs(), decimals: 0)}%';
  }

  Color? _growthColor(List<int> years, int i, Map<int, double> by) {
    if (i == 0) return null;
    final prev = by[years[i - 1]] ?? 0;
    return (by[years[i]] ?? 0) >= prev ? AppColors.positive : AppColors.negative;
  }

  Widget _caption(BuildContext context, String t) => Padding(
        padding: const EdgeInsets.only(top: 18, bottom: 8),
        child: Text(t, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, letterSpacing: 0.5, color: context.dim)),
      );

}

/// Three equal cards, with space for two complete label lines in every card.
class PayoutYieldMetrics extends StatelessWidget {
  final PayoutYieldSummary summary;

  const PayoutYieldMetrics({super.key, required this.summary});

  @override
  Widget build(BuildContext context) => Row(
        children: [
          Expanded(child: _mini(context, 'cost', 'К цене\nпокупки',
              summary.toCost == null ? '—' : yieldPct(summary.toCost!),
              color: AppColors.positive)),
          const SizedBox(width: 6),
          Expanded(child: _mini(context, 'value', 'К текущей\nцене',
              summary.toValue == null ? '—' : yieldPct(summary.toValue!))),
          const SizedBox(width: 6),
          Expanded(child: _mini(context, 'year', 'За\n${summary.lastYearNumber}',
              summary.lastYear == null ? '—' : yieldPct(summary.lastYear!))),
        ],
      );

  Widget _mini(BuildContext context, String key, String label, String value, {Color? color}) {
    final scaler = MediaQuery.textScalerOf(context);
    return LayoutBuilder(builder: (context, box) {
      final horizontal = box.maxWidth < 76 ? 5.0 : 9.0;
      return Container(
        key: ValueKey('payout-yield-metric-$key'),
        padding: EdgeInsets.symmetric(horizontal: horizontal, vertical: 9),
        decoration: BoxDecoration(
          color: context.isDark ? Colors.white.withOpacity(0.04) : AppColors.lightSurfaceHigh,
          borderRadius: AppRadius.all(AppRadius.sm),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              height: scaler.scale(11) * 2.4,
              child: FittedBox(
                alignment: Alignment.centerLeft,
                fit: BoxFit.scaleDown,
                child: Text(label, maxLines: 2, softWrap: false,
                    style: TextStyle(fontSize: 11, height: 1.2, color: context.dim)),
              ),
            ),
            const SizedBox(height: 4),
            SizedBox(
              height: scaler.scale(17) * 1.2,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(value, maxLines: 1, softWrap: false,
                    style: TextStyle(fontSize: 17, height: 1.2, fontWeight: FontWeight.w700, color: color)),
              ),
            ),
          ],
        ),
      );
    });
  }
}

/// One position: purchase yield stays on the right, and the two other
/// amounts have their own lines instead of competing for the name's width.
class PayoutYieldPositionRow extends StatelessWidget {
  final PayoutYieldRow row;
  final double maxYield;
  final String name;
  final Widget avatar;

  const PayoutYieldPositionRow({
    super.key, required this.row, required this.maxYield,
    required this.name, required this.avatar,
  });

  @override
  Widget build(BuildContext context) {
    final better = row.toValue > row.toCost + 0.05;
    final detailStyle = TextStyle(fontSize: 11, color: context.dim);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 9),
      child: LayoutBuilder(builder: (context, box) {
        // Preserve the usual alignment with the title. On exceptionally
        // narrow cards use the whole row width for the informational lines.
        final indent = box.maxWidth < 220 ? 0.0 : 45.0;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                avatar,
                const SizedBox(width: 11),
                Expanded(child: Text(name,
                    style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700))),
                const SizedBox(width: 8),
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: box.maxWidth * 0.34),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerRight,
                    child: Text(yieldPct(row.toCost),
                      style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700,
                          color: AppColors.positive)),
                  ),
                ),
              ],
            ),
            Padding(
              padding: EdgeInsets.only(left: indent, top: 3),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('К текущей цене: ${yieldPct(row.toValue)}',
                    style: TextStyle(fontSize: 11, color: better ? AppColors.negative : context.dim)),
                  const SizedBox(height: 3),
                  _amounts(context, detailStyle),
                  const SizedBox(height: 6),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(2),
                    child: LinearProgressIndicator(
                      value: maxYield <= 0 ? 0 : (row.toCost / maxYield).clamp(0.0, 1.0),
                      minHeight: 5,
                      backgroundColor: context.dim.withOpacity(0.15),
                      color: AppColors.positive,
                    ),
                  ),
                ],
              ),
            ),
          ],
        );
      }),
    );
  }

  Widget _amounts(BuildContext context, TextStyle style) {
    final received = 'Получено: ${Fmt.money(row.income)}';
    final invested = 'Вложено: ${Fmt.money(row.cost)}';
    final combined = '$received · $invested';
    return LayoutBuilder(builder: (context, box) {
      final painter = TextPainter(
        text: TextSpan(text: combined, style: DefaultTextStyle.of(context).style.merge(style)),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 1,
      )..layout();
      final fits = painter.width <= box.maxWidth;
      painter.dispose();
      if (fits) return FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft,
          child: Text(combined, style: style, maxLines: 1, softWrap: false));
      Widget line(String text) => FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.centerLeft,
        child: Text(text, style: style, maxLines: 1, softWrap: false),
      );
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min,
        children: [line(received), const SizedBox(height: 2), line(invested)]);
    });
  }
}
