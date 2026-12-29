import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../services/home_widget_config.dart';

/// Что показывает виджет — те же расчёты, что делает сам виджет на
/// телефоне по снимку из приложения.
class WidgetViewData {
  final String title;
  final double value;
  final double? dayRub;
  final double? dayPct;
  final double profit;
  final double? profitPct;
  final DateTime updatedAt;
  final bool hidden;
  final List<double> chart;
  final List<Map<String, dynamic>> payouts;
  final Map<String, dynamic>? month;
  final List<Map<String, dynamic>> divs;
  final List<(String, double)> leaders;

  const WidgetViewData({
    required this.title,
    required this.value,
    required this.dayRub,
    required this.dayPct,
    required this.profit,
    required this.profitPct,
    required this.updatedAt,
    required this.hidden,
    required this.chart,
    required this.payouts,
    required this.month,
    required this.divs,
    required this.leaders,
  });

  static double _d(Object? v) => (v as num?)?.toDouble() ?? 0;

  static WidgetViewData? from(Map<String, dynamic>? s) {
    if (s == null) return null;
    double dayRub = 0, dayBase = 0;
    var any = false;
    final leaders = <(String, double)>[];
    for (final p in (s['pos'] as List? ?? const [])) {
      final m = p as Map;
      final q = _d(m['q']), k = _d(m['k']), price = _d(m['p']);
      final prev = (m['c'] as num?)?.toDouble();
      if (prev == null || prev <= 0) continue;
      any = true;
      dayRub += q * (price - prev) * k;
      dayBase += q * prev * k;
      leaders.add(('${m['n'] ?? m['s']}', (price / prev - 1) * 100));
    }
    leaders.sort((a, b) => b.$2.abs().compareTo(a.$2.abs()));
    final value = _d(s['value']);
    final profit = _d(s['profit']);
    final invested = value - profit;
    return WidgetViewData(
      title: '${s['title'] ?? 'Портфель'}',
      value: value,
      dayRub: any ? dayRub : null,
      dayPct: any && dayBase > 0 ? dayRub / dayBase * 100 : null,
      profit: profit,
      profitPct: invested > 1 ? profit / invested * 100 : null,
      updatedAt: DateTime.fromMillisecondsSinceEpoch(
          (s['pricesAt'] as num?)?.toInt() ?? 0),
      hidden: s['hidden'] == true,
      chart: [
        for (final e in (s['chart'] as List? ?? const [])) _d((e as List)[1]),
        value,
      ],
      payouts: [
        for (final e in (s['pay'] as List? ?? const []))
          Map<String, dynamic>.from(e as Map)
      ],
      month: s['month'] is Map
          ? Map<String, dynamic>.from(s['month'] as Map)
          : null,
      divs: [
        for (final e in (s['divs'] as List? ?? const []))
          Map<String, dynamic>.from(e as Map)
      ],
      leaders: leaders.take(3).toList(),
    );
  }
}

const _months = [
  'января',
  'февраля',
  'марта',
  'апреля',
  'мая',
  'июня',
  'июля',
  'августа',
  'сентября',
  'октября',
  'ноября',
  'декабря',
];

String _money(double v) {
  final s = v.abs().round().toString();
  final b = StringBuffer();
  for (int i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) b.write(' ');
    b.write(s[i]);
  }
  return '${v < 0 ? '−' : ''}$b ₽';
}

String _pct(double v) => '${v.abs().toStringAsFixed(2).replaceAll('.', ',')}%';
String _date(int d) => '${d % 100} ${_months[d ~/ 100 % 100 - 1]}';
String _lowerFirst(String s) =>
    s.isEmpty ? s : s[0].toLowerCase() + s.substring(1);

/// Превью виджета в конструкторе. Размеры и отступы соответствуют
/// RemoteViews; данные и настройки общие с виджетом рабочего стола.
class HomeWidgetPreview extends StatelessWidget {
  final WidgetSize size;
  final WidgetSizeConfig cfg;
  final WidgetStyle style;
  final WidgetViewData? data;

  const HomeWidgetPreview({
    super.key,
    required this.size,
    required this.cfg,
    required this.style,
    required this.data,
  });

  Color get _text => Color(0xFF000000 | style.text);
  Color get _dim => Color(0x94000000 | style.text);
  Color get _up => Color(0xFF000000 | style.up);
  Color get _down => Color(0xFF000000 | style.down);
  Color get _accent => Color(0xFF000000 | style.accent);
  double get _radius =>
      switch (style.radius) { 'small' => 12.0, 'large' => 30.0, _ => 22.0 };
  bool get _hasMetrics => cfg.today || cfg.total;
  int get _metricCount => (cfg.today ? 1 : 0) + (cfg.total ? 1 : 0);

  @override
  Widget build(BuildContext context) => SizedBox(
        width: size.previewWidth,
        height: size.previewHeight,
        child: CustomPaint(
          painter: _DashedCell(),
          child: LayoutBuilder(builder: (context, constraints) {
            final w = constraints.maxWidth * cfg.width / 100;
            final maxH =
                constraints.maxHeight * (cfg.fit ? 1 : cfg.height / 100);
            // Нативный shadow занимает по 6dp внутри места виджета, а не
            // увеличивает размер карточки за его пределы.
            final inset = style.shadow == 'none' ? 0.0 : 6.0;
            final compact = size == WidgetSize.s21 &&
                (w - inset * 2 < 150 || maxH - inset * 2 < 82);
            final pad = size.rows == 1
                ? EdgeInsets.symmetric(
                    horizontal: compact ? 5 : 8, vertical: compact ? 3 : 5)
                : const EdgeInsets.all(8);
            final hasBorder = style.border != 'none';
            final borderWidth =
                !hasBorder ? 0.0 : (style.border == 'edge' ? 0.8 : 1.0);
            final idealH =
                _naturalHeight(data, compact) + pad.vertical + inset * 2;
            final h = cfg.fit ? math.min(maxH, idealH) : maxH;
            final shadow = switch (style.shadow) {
              'soft' => [
                  BoxShadow(
                      color: Colors.black.withOpacity(0.45),
                      blurRadius: 10,
                      spreadRadius: 0.5)
                ],
              'strong' => [
                  BoxShadow(
                      color: Colors.black.withOpacity(0.75),
                      blurRadius: 14,
                      spreadRadius: 1.5)
                ],
              _ => const <BoxShadow>[],
            };
            final borderColor = Color(
                style.borderColor | ((style.borderAlpha * 255 ~/ 100) << 24));
            final card = Padding(
              padding: EdgeInsets.all(inset),
              child: Container(
                padding: pad,
                decoration: BoxDecoration(
                  color: Color(style.bg | ((style.bgAlpha * 255 ~/ 100) << 24)),
                  borderRadius: BorderRadius.circular(_radius),
                  boxShadow: shadow,
                ),
                foregroundDecoration: hasBorder
                    ? BoxDecoration(
                        borderRadius: BorderRadius.circular(_radius),
                        border:
                            Border.all(color: borderColor, width: borderWidth),
                        gradient: style.border == 'edge'
                            ? LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                stops: const [0, 0.035, 0.08],
                                colors: [
                                  borderColor.withOpacity(
                                      math.min(1, borderColor.opacity * 2.5)),
                                  borderColor.withOpacity(0),
                                  Colors.transparent
                                ],
                              )
                            : null,
                      )
                    : null,
                child: DefaultTextStyle(
                  style: TextStyle(
                      color: _text,
                      fontFamily: 'Inter',
                      fontSize: 11,
                      height: 1.05),
                  child: data == null
                      ? Center(
                          child: _line('Данные готовятся…',
                              fontSize: 11, color: _dim))
                      : LayoutBuilder(
                          builder: (context, box) => _content(
                              data!, box.maxWidth, box.maxHeight, compact)),
                ),
              ),
            );
            return Align(
              alignment: switch (cfg.align) {
                'top' => Alignment.topCenter,
                'bottom' => Alignment.bottomCenter,
                _ => Alignment.center,
              },
              child: SizedBox(width: w, height: h, child: card),
            );
          }),
        ),
      );

  /// Единый цвет модулей получается из настроек, поэтому не ломает
  /// светлую тему, пользовательские цвета и полностью прозрачный фон.
  Widget _module(Widget child,
          {EdgeInsets padding = const EdgeInsets.all(5), Key? key}) =>
      DecoratedBox(
        key: key,
        decoration: BoxDecoration(
          color: _text.withOpacity(.06 * style.bgAlpha / 100),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Padding(padding: padding, child: child),
      );

  // В одной строке суммы всегда остаются целыми, а не «12 345…».
  // Физическая область на домашнем экране фиксирована в dp; вписываем
  // строку, как нативные autosize TextView, без изменения самих данных.
  Widget _line(String t,
          {double fontSize = 11,
          Color? color,
          bool bold = false,
          double? height,
          Key? key}) =>
      SizedBox(
        key: key,
        height: height ?? fontSize + 2,
        width: double.infinity,
        child: FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(t,
              maxLines: 1,
              softWrap: false,
              style: TextStyle(
                  fontSize: fontSize,
                  height: 1,
                  color: color ?? _text,
                  fontWeight: bold ? FontWeight.w700 : FontWeight.w400)),
        ),
      );

  Widget _label(String t) => Text(t,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
          fontSize: 10.5,
          height: 1.1,
          fontWeight: FontWeight.w700,
          color: _dim));

  Widget _eye(WidgetViewData d, {double iconSize = 14}) => Semantics(
        label: d.hidden ? 'Суммы скрыты' : 'Суммы видны',
        child: Icon(
            d.hidden
                ? Icons.visibility_off_outlined
                : Icons.visibility_outlined,
            key: const ValueKey('widget-preview-eye'),
            color: _dim,
            size: iconSize),
      );

  String _time(DateTime t) {
    final n = DateTime.now();
    if (t.year == n.year && t.month == n.month && t.day == n.day) {
      return '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
    }
    return _date(t.year * 10000 + t.month * 100 + t.day);
  }

  String _todayText(WidgetViewData d, {required bool unified}) {
    final r = d.dayRub;
    if (r == null) return 'Нет цен с биржи';
    final arrow = unified ? (r >= 0 ? '+' : '−') : (r >= 0 ? '▲ ' : '▼ ');
    final pct = d.dayPct == null ? '' : _pct(d.dayPct!);
    if (d.hidden) return pct.isEmpty ? '•••' : '$arrow$pct';
    return '$arrow${_money(r.abs())}${pct.isEmpty ? '' : ' · $pct'}';
  }

  String _totalText(WidgetViewData d) {
    final sign = d.profit >= 0 ? '+' : '−';
    return d.hidden
        ? (d.profitPct == null ? '•••' : '$sign${_pct(d.profitPct!)}')
        : '$sign${_money(d.profit.abs())}';
  }

  Widget _metric(String label, String amount, Color color, double h,
          {double fontSize = 11, String suffix = '', String? semanticsLabel}) =>
      SizedBox(
        height: h,
        width: double.infinity,
        child: FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text.rich(
            TextSpan(children: [
              if (label.isNotEmpty)
                TextSpan(text: '$label ', style: TextStyle(color: _dim)),
              TextSpan(
                  text: amount,
                  style: TextStyle(color: color, fontWeight: FontWeight.w700)),
              if (suffix.isNotEmpty)
                TextSpan(text: suffix, style: TextStyle(color: _dim)),
            ]),
            maxLines: 1,
            softWrap: false,
            semanticsLabel: semanticsLabel,
            style: TextStyle(fontSize: fontSize, height: 1),
          ),
        ),
      );

  double _titleHeight(bool compact) =>
      compact ? 18 : (size.rows == 1 ? 20 : 24);
  double _valueHeight(bool compact) =>
      compact ? 20 : (size.rows == 1 ? 22 : 28);
  double _metricHeight(bool compact) =>
      compact ? 12 : (size.rows == 1 ? 13 : 15);
  double _panelPadding(bool compact) => compact ? 1 : 2;

  double _heroNatural(bool compact, {required bool unified}) =>
      _titleHeight(compact) +
      _valueHeight(compact) +
      _metricCount * _metricHeight(compact) +
      (_hasMetrics && unified ? _panelPadding(compact) * 2 : 0);

  /// Readability floor matches native TextFitter. FittedBox can scale down
  /// larger typography, but it may not silently turn an enabled value
  /// into microscopic text. Title names may ellipsize; sums may not.
  double _textWidth(String text, double fontSize, {bool bold = false}) {
    final p = TextPainter(
      text: TextSpan(
          text: text,
          style: TextStyle(
              fontFamily: 'Inter',
              fontSize: fontSize,
              fontWeight: bold ? FontWeight.w700 : FontWeight.w400)),
      textDirection: TextDirection.ltr,
      textScaler: TextScaler.noScaling,
      maxLines: 1,
    )..layout();
    final width = p.width;
    p.dispose();
    return width;
  }

  String _totalLabel(WidgetViewData d, double metricW) {
    final amountW = _textWidth(_totalText(d), 10, bold: true);
    for (final caption in ['За всё время', 'Всего']) {
      if (_textWidth('$caption ', 10) + amountW <= metricW - 1) return caption;
    }
    return '';
  }

  String _todayLabel(WidgetViewData d, bool unified, double metricW) =>
      unified &&
              d.dayRub != null &&
              _textWidth('День ', 10) +
                      _textWidth(_todayText(d, unified: true), 10,
                          bold: true) <=
                  metricW - 1
          ? 'День'
          : '';

  String _todaySuffix(WidgetViewData d, double width, bool unified) =>
      !unified &&
              d.dayRub != null &&
              (size == WidgetSize.s32 || size == WidgetSize.s42 || d.hidden) &&
              _textWidth(_todayText(d, unified: false), 10, bold: true) +
                      _textWidth(' сегодня', 10) <=
                  width - 1
          ? ' сегодня'
          : '';

  bool _heroFits(WidgetViewData d, double width, double height, bool compact,
      {required bool unified}) {
    if (width < 76 || height + .5 < _heroNatural(compact, unified: unified)) {
      return false;
    }
    final metricW = width - (unified ? 8 : 0);
    if (_textWidth(d.hidden ? '••••••' : _money(d.value), 13, bold: true) >
        width - 1) return false;
    if (cfg.today) {
      final label = _todayLabel(d, unified, metricW);
      if (_textWidth(label.isEmpty ? '' : '$label ', 10) +
              _textWidth(_todayText(d, unified: unified), 10, bold: true) +
              _textWidth(_todaySuffix(d, width, unified), 10) >
          metricW - 1) return false;
    }
    if (cfg.total) {
      final label = _totalLabel(d, metricW);
      if (_textWidth(label.isEmpty ? '' : '$label ', 10) +
              _textWidth(_totalText(d), 10, bold: true) >
          metricW - 1) return false;
    }
    return true;
  }

  Widget _tooSmall() => Center(
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text('Увеличьте\nвиджет',
              textAlign: TextAlign.center,
              style: TextStyle(
                  fontSize: 11, color: _dim, fontWeight: FontWeight.w600)),
        ),
      );

  Widget _hero(WidgetViewData d,
          {required bool unified, required bool compact}) =>
      LayoutBuilder(
        builder: (context, b) {
          if (!_heroFits(d, b.maxWidth, b.maxHeight, compact,
              unified: unified)) {
            return _tooSmall();
          }
          final titleHeight = _titleHeight(compact);
          final valueHeight = _valueHeight(compact);
          final metricHeight = _metricHeight(compact);
          final daily = _todayText(d, unified: unified);
          final metricW = b.maxWidth - (unified ? 8 : 0);
          final total = _totalText(d);
          final lines = Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (cfg.today)
                _metric(
                    _todayLabel(d, unified, metricW),
                    daily,
                    d.dayRub == null ? _dim : (d.dayRub! >= 0 ? _up : _down),
                    metricHeight,
                    fontSize: compact ? 10 : 11.5,
                    suffix: _todaySuffix(d, b.maxWidth, unified),
                    semanticsLabel: 'День: $daily'),
              if (cfg.total)
                _metric(_totalLabel(d, metricW), total,
                    d.profit >= 0 ? _up : _down, metricHeight,
                    fontSize: compact ? 10 : 11,
                    semanticsLabel: 'За всё время: $total'),
            ],
          );
          return Align(
            alignment: Alignment.centerLeft,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  height: titleHeight,
                  child: Row(children: [
                    Expanded(
                        child: LayoutBuilder(
                            builder: (context, titleBox) => FittedBox(
                                  fit: BoxFit.scaleDown,
                                  alignment: Alignment.centerLeft,
                                  child: SizedBox(
                                      width: titleBox.maxWidth,
                                      child: _label(d.title)),
                                ))),
                    if (cfg.time)
                      Padding(
                        padding: const EdgeInsets.only(left: 2),
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                              maxWidth: b.maxWidth * .38,
                              maxHeight: titleHeight),
                          child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(_time(d.updatedAt),
                                  style: TextStyle(fontSize: 10, color: _dim))),
                        ),
                      ),
                    const SizedBox(width: 2),
                    SizedBox(
                        width: 28,
                        child: _eye(d, iconSize: math.min(14.0, titleHeight))),
                  ]),
                ),
                _line(d.hidden ? '••••••' : _money(d.value),
                    key: const ValueKey('widget-preview-value'),
                    fontSize: compact ? 19 : (size.rows == 1 ? 21 : 24),
                    height: valueHeight,
                    bold: true),
                if (_hasMetrics) ...[
                  if (unified)
                    _module(lines,
                        key: const ValueKey('widget-preview-unified-metrics'),
                        padding: EdgeInsets.symmetric(
                            horizontal: 4, vertical: _panelPadding(compact)))
                  else
                    lines,
                ],
              ],
            ),
          );
        },
      );

  Widget _bar(double p) => Container(
        height: 4,
        margin: const EdgeInsets.only(top: 3),
        decoration: BoxDecoration(
            color: _dim.withOpacity(0.2),
            borderRadius: BorderRadius.circular(2)),
        alignment: Alignment.centerLeft,
        child: FractionallySizedBox(
          widthFactor: p.clamp(0.0, 1.0),
          child: Container(
              decoration: BoxDecoration(
                  color: _accent, borderRadius: BorderRadius.circular(2))),
        ),
      );

  /// Выплаты бюджета: текущая (с которой откладываем) и следующая.
  (Map<String, dynamic>?, Map<String, dynamic>?, List<Map<String, dynamic>>)
      _pays(WidgetViewData d) {
    final n = DateTime.now();
    final today = n.year * 10000 + n.month * 100 + n.day;
    final pays = [...d.payouts]
      ..sort((a, b) => (a['d'] as int).compareTo(b['d'] as int));
    Map<String, dynamic>? current;
    for (final p in pays) {
      if ((p['d'] as int) <= today) current = p;
    }
    final upcoming = [
      for (final p in pays)
        if ((p['d'] as int) > today) p
    ];
    return (current, upcoming.isEmpty ? null : upcoming.first, upcoming);
  }

  bool _emptyPay(WidgetViewData d) =>
      d.payouts.every((p) => WidgetViewData._d(p['plan']) <= 0.5);
  String _payTitle(Map<String, dynamic> p) =>
      '${p['n']} ${_date(p['d'] as int)}';

  Widget _budgetLabel(String label, {WidgetViewData? eye}) => Row(children: [
        Expanded(child: _label(label)),
        if (eye != null) ...[const SizedBox(width: 3), _eye(eye)],
      ]);

  Widget _leftBlock(WidgetViewData d, Map<String, dynamic> p,
      {bool showOf = true, double fs = 15, bool eye = false}) {
    final plan = WidgetViewData._d(p['plan']);
    final left = WidgetViewData._d(p['left']);
    if (plan <= 0.5) {
      return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            _budgetLabel(_payTitle(p), eye: eye ? d : null),
            _line('ещё не распределено', color: _dim),
          ]);
    }
    final done = ((plan - left) / plan).clamp(0.0, 1.0);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        _budgetLabel(_payTitle(p), eye: eye ? d : null),
        _line(
            d.hidden
                ? 'отложено ${(done * 100).round()}%'
                : 'осталось ${_money(left)}',
            fontSize: fs,
            bold: true),
        if (showOf && !d.hidden)
          _line('из ${_money(plan)}', color: _dim, fontSize: 10.5),
        _bar(done),
      ],
    );
  }

  Widget _doneBlock(
          WidgetViewData d, Map<String, dynamic> p, Map<String, dynamic>? next,
          {double fs = 15, bool eye = false}) =>
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          _budgetLabel(_payTitle(p), eye: eye ? d : null),
          _line('Всё отложено ✓', fontSize: fs, bold: true, color: _up),
          if (next != null)
            _line(
                'дальше ${_lowerFirst('${next['n']}')} ${_date(next['d'] as int)}',
                color: _dim,
                fontSize: 10.5),
        ],
      );

  Widget _emptyBudget(WidgetViewData d, {bool eye = false}) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          _budgetLabel('Бюджет', eye: eye ? d : null),
          _line('не заполнен', color: _dim)
        ],
      );

  /// Ближайшая выплата бюджета одним блоком.
  Widget _budget(WidgetViewData d,
      {bool withNext = true, double fs = 15, bool eye = false}) {
    final (current, next, _) = _pays(d);
    if (_emptyPay(d)) return _emptyBudget(d, eye: eye);
    if (current != null && WidgetViewData._d(current['plan']) > 0.5) {
      if (WidgetViewData._d(current['left']) > 0.5) {
        return _leftBlock(d, current, fs: fs, eye: eye);
      }
      return _doneBlock(d, current, withNext ? next : null, fs: fs, eye: eye);
    }
    if (next != null) return _leftBlock(d, next, fs: fs, eye: eye);
    return _emptyBudget(d, eye: eye);
  }

  /// У списка и бюджета естественная высота зависит от включённых
  /// полей. FittedBox ограничивает высоту, не укорачивая суммы.
  Widget _natural(Widget child) => LayoutBuilder(builder: (context, b) {
        if (b.maxHeight < 16 || b.maxWidth < 42) return _tooSmall();
        return FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: SizedBox(width: b.maxWidth, child: child),
        );
      });

  Widget _month(Map<String, dynamic> m) {
    final plan = WidgetViewData._d(m['plan']);
    final share =
        (WidgetViewData._d(m['done']) / math.max(1, plan)).clamp(0.0, 1.0);
    return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _line('${m['n']}: отложено ${(share * 100).round()}%',
              fontSize: 10.5, color: _dim),
          _bar(share),
        ]);
  }

  /// Правая колонка 4×2: одинаковые модули выплат, итог месяца отдельно.
  Widget _budgetColumn(WidgetViewData d) {
    final (current, next, upcoming) = _pays(d);
    Map<String, dynamic>? second = next;
    Widget first;
    if (_emptyPay(d)) {
      first = _emptyBudget(d);
      second = null;
    } else if (current != null && WidgetViewData._d(current['plan']) > 0.5) {
      first = WidgetViewData._d(current['left']) > 0.5
          ? _leftBlock(d, current, fs: 13)
          : _doneBlock(d, current, null, fs: 13);
    } else if (next != null) {
      first = _leftBlock(d, next, fs: 13);
      second = upcoming.length > 1 ? upcoming[1] : null;
    } else {
      first = _emptyBudget(d);
      second = null;
    }
    final m = d.month;
    final hasMonth = m != null && WidgetViewData._d(m['plan']) > 0.5;
    // Не используем Spacer в натуральной раскладке. Одна или две
    // одинаковые по высоте карточки получают всё оставшееся место.
    return LayoutBuilder(builder: (context, b) {
      final footer = hasMonth ? 25.0 : 0.0;
      final rows = second == null ? 1 : 2;
      final cellHeight = math.min(54.0,
          (b.maxHeight - footer - (hasMonth ? 4 : 0) - (rows - 1) * 4) / rows);
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SizedBox(
            height: cellHeight,
            child: _module(_natural(first),
                key: const ValueKey('widget-preview-budget-current'))),
        if (second != null) ...[
          const SizedBox(height: 4),
          SizedBox(
              height: cellHeight,
              child: _module(_natural(_leftBlock(d, second, fs: 13)),
                  key: const ValueKey('widget-preview-budget-next'))),
        ],
        if (hasMonth) ...[
          const Spacer(),
          SizedBox(
              height: footer,
              child: _module(_natural(_month(m)),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 4, vertical: 3))),
        ],
      ]);
    });
  }

  Widget _row(String a, String b, {Color? color, String? sub}) => Padding(
        padding: const EdgeInsets.only(top: 3),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(children: [
              Expanded(
                  child: Text(a,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w700))),
              const SizedBox(width: 3),
              Flexible(child: _line(b, color: color, bold: true)),
            ]),
            if (sub != null) _line(sub, color: _dim, fontSize: 10),
          ],
        ),
      );

  Widget _list(WidgetViewData d, WidgetSlot slot, int rows) {
    if (slot == WidgetSlot.payouts) {
      final items = d.divs.take(math.max(1, rows - 1)).toList();
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          _label('Выплаты по бумагам'),
          if (items.isEmpty) _line('пока не объявлены', color: _dim),
          for (final i in items)
            _row('${i['n']}',
                d.hidden ? '•••' : _money(WidgetViewData._d(i['rub'])),
                sub: '${i['k']} ${_date(i['d'] as int)}'),
        ],
      );
    }
    final items = d.leaders.take(rows).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        _label('Сегодня в портфеле'),
        if (items.isEmpty) _line('нет цен с биржи', color: _dim),
        for (final i in items)
          _row(i.$1, '${i.$2 >= 0 ? '▲' : '▼'} ${_pct(i.$2)}',
              color: i.$2 >= 0 ? _up : _down),
      ],
    );
  }

  Widget _chart(WidgetViewData d) => d.chart.length < 2
      ? Center(
          child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text('График появится\nпосле загрузки цен',
                  textAlign: TextAlign.center, style: TextStyle(color: _dim))))
      : CustomPaint(
          painter: _ChartPainter(d.chart, _accent), size: Size.infinite);

  Widget _slot(WidgetViewData d, WidgetSlot slot, {required int rows}) =>
      switch (slot) {
        WidgetSlot.chart => _module(_chart(d)),
        WidgetSlot.chartBudget => Column(children: [
            Expanded(child: _module(_chart(d))),
            if (_budgetLineData(d) != null) ...[
              const SizedBox(height: 4),
              SizedBox(
                  height: 33,
                  child: _module(_natural(_budgetLine(d)),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 5, vertical: 3))),
            ],
          ]),
        WidgetSlot.budget =>
          _module(_natural(_budget(d, fs: rows == 2 ? 14 : 15))),
        WidgetSlot.payouts ||
        WidgetSlot.leaders =>
          _module(_natural(_list(d, slot, rows))),
        WidgetSlot.none => const SizedBox.shrink(),
      };

  Map<String, dynamic>? _budgetLineData(WidgetViewData d) {
    if (_emptyPay(d)) return null;
    final (current, next, _) = _pays(d);
    if (current != null &&
        WidgetViewData._d(current['plan']) > 0.5 &&
        WidgetViewData._d(current['left']) > 0.5) return current;
    return next;
  }

  /// Ближайшая выплата одной строкой — для 3×2.
  Widget _budgetLine(WidgetViewData d) {
    final p = _budgetLineData(d);
    if (p == null) return const SizedBox.shrink();
    final plan = WidgetViewData._d(p['plan']);
    final left = WidgetViewData._d(p['left']);
    final done = plan <= 0 ? 0.0 : ((plan - left) / plan).clamp(0.0, 1.0);
    return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(children: [
            Expanded(child: _label(_payTitle(p))),
            const SizedBox(width: 3),
            Flexible(
                child: _line(
                    d.hidden
                        ? 'отложено ${(done * 100).round()}%'
                        : 'осталось ${_money(left)}',
                    fontSize: 11,
                    bold: true)),
          ]),
          _bar(done),
        ]);
  }

  double _naturalHeight(WidgetViewData? d, bool compact) {
    if (d == null) return 30;
    final hero = _heroNatural(compact, unified: size == WidgetSize.s21);
    final minList =
        size.rows == 1 ? 52.0 : (size == WidgetSize.s42 ? 64.0 : 62.0);
    final slot = switch (cfg.slot) {
      WidgetSlot.none => 0.0,
      WidgetSlot.chart => 60.0,
      WidgetSlot.chartBudget => 90.0,
      WidgetSlot.budget => 62.0,
      WidgetSlot.payouts => math.max(
          minList, 28.0 + math.min(d.divs.length, size.rows == 1 ? 1 : 2) * 25),
      WidgetSlot.leaders => math.max(minList,
          28.0 + math.min(d.leaders.length, size.rows == 1 ? 2 : 3) * 16),
    };
    return switch (size) {
      WidgetSize.s21 => cfg.budgetOnly ? (d.hidden ? 48 : 62) : hero,
      WidgetSize.s31 || WidgetSize.s41 => math.max(hero, slot),
      WidgetSize.s22 || WidgetSize.s32 => hero + (slot > 0 ? 5 + slot : 0),
      WidgetSize.s42 => math.max(hero + (cfg.chart ? 64 : 0),
          cfg.slot == WidgetSlot.budget ? 145 : slot),
    };
  }

  Widget _content(WidgetViewData d, double w, double h, bool compact) {
    if (w < 88 || h < 22) return _tooSmall();
    switch (size) {
      case WidgetSize.s21:
        if (cfg.budgetOnly) {
          if (h < (d.hidden ? 48 : 62) || w < 88) return _tooSmall();
          return _module(_natural(_budget(d, fs: 14, eye: true)),
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2));
        }
        return _hero(d, compact: compact, unified: true);
      case WidgetSize.s31:
      case WidgetSize.s41:
        final hasSlot = cfg.slot != WidgetSlot.none;
        final heroW = hasSlot ? (w - 6) / 2 : w;
        if ((hasSlot && (heroW < 76 || heroW - 8 < 65 || h < 52)) ||
            !_heroFits(d, heroW, h, compact, unified: false)) {
          return _tooSmall();
        }
        return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Expanded(child: _hero(d, compact: compact, unified: false)),
          if (hasSlot) ...[
            const SizedBox(width: 6),
            Expanded(child: _slot(d, cfg.slot, rows: 2)),
          ],
        ]);
      case WidgetSize.s22:
      case WidgetSize.s32:
        if (cfg.slot == WidgetSlot.none) {
          return _hero(d, compact: compact, unified: false);
        }
        final hero = _heroNatural(false, unified: false);
        final needed = switch (cfg.slot) {
          WidgetSlot.chartBudget => 57,
          WidgetSlot.chart => 28,
          WidgetSlot.budget => 56,
          WidgetSlot.payouts || WidgetSlot.leaders => 62,
          WidgetSlot.none => 0,
        };
        if (h - hero - 5 < needed ||
            !_heroFits(d, w, hero, false, unified: false)) return _tooSmall();
        return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                  height: hero,
                  child: _hero(d, compact: false, unified: false)),
              const SizedBox(height: 5),
              Expanded(child: _slot(d, cfg.slot, rows: 3)),
            ]);
      case WidgetSize.s42:
        final hasSlot = cfg.slot != WidgetSlot.none;
        final hero = cfg.chart ? _heroNatural(false, unified: false) : h;
        final heroW = hasSlot ? (w - 6) * .58 : w;
        final sideW = w - 6 - heroW;
        if ((hasSlot &&
                (sideW - 8 < 65 ||
                    h < (cfg.slot == WidgetSlot.budget ? 120 : 64))) ||
            (cfg.chart && h - hero < 28) ||
            !_heroFits(d, heroW, hero, false, unified: false)) {
          return _tooSmall();
        }
        return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Expanded(
              flex: 58,
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(
                        height: hero,
                        child: _hero(d, compact: false, unified: false)),
                    if (cfg.chart) ...[
                      const SizedBox(height: 4),
                      Expanded(child: _module(_chart(d)))
                    ],
                  ])),
          if (hasSlot) ...[
            const SizedBox(width: 6),
            Expanded(
                flex: 42,
                child: cfg.slot == WidgetSlot.budget
                    ? _budgetColumn(d)
                    : _slot(d, cfg.slot, rows: 3)),
          ],
        ]);
    }
  }
}

class _DashedCell extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = Colors.white.withOpacity(0.28)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    final path = Path()
      ..addRRect(RRect.fromRectAndRadius(
          Offset.zero & size, const Radius.circular(24)));
    for (final m in path.computeMetrics()) {
      for (double d = 0; d < m.length; d += 9) {
        canvas.drawPath(m.extractPath(d, math.min(d + 5, m.length)), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_DashedCell oldDelegate) => false;
}

class _ChartPainter extends CustomPainter {
  final List<double> values;
  final Color color;
  _ChartPainter(this.values, this.color);

  @override
  void paint(Canvas canvas, Size size) {
    if (values.length < 2 || size.width <= 0 || size.height <= 0) return;
    final lo = values.reduce(math.min);
    final hi = values.reduce(math.max);
    final span = hi - lo < 1e-6 ? 1.0 : hi - lo;
    const top = 3.0;
    final bottom = size.height - 1.5;
    Offset at(int i) => Offset(
          1.5 + (size.width - 3) * i / (values.length - 1),
          hi - lo < 1e-6
              ? (top + bottom) / 2
              : bottom - (bottom - top) * (values[i] - lo) / span,
        );
    final line = Path()..moveTo(at(0).dx, at(0).dy);
    for (int i = 1; i < values.length; i++) {
      final a = at(i - 1), b = at(i);
      final cx = (a.dx + b.dx) / 2;
      line.cubicTo(cx, a.dy, cx, b.dy, b.dx, b.dy);
    }
    final fill = Path.from(line)
      ..lineTo(at(values.length - 1).dx, size.height)
      ..lineTo(at(0).dx, size.height)
      ..close();
    canvas.drawPath(
      fill,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [color.withOpacity(0.22), color.withOpacity(0)],
        ).createShader(Offset.zero & size),
    );
    canvas.drawPath(
      line,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.8
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(_ChartPainter old) =>
      old.values != values || old.color != color;
}
