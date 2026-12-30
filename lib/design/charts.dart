import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'tokens.dart';

// =============================================================================
// СПАРКЛАЙН
// =============================================================================

/// Плавная линия стоимости с градиентной заливкой, неоновым свечением и
/// «прокруткой» пальцем: при ведении по графику подсвечивается конкретная
/// точка, показывается её значение и даётся лёгкая тактильная отдача.
///
/// Написан на CustomPaint вместо готовой библиотеки — так линия рисуется
/// анимированно (прочерчивается слева направо при появлении) и свечение
/// выглядит именно так, как задумано.
/// Отметка на линии графика — например, сделка в этот день.
class SparkMarker {
  /// Номер точки графика, к которой привязана отметка.
  final int index;
  final Color color;

  const SparkMarker({required this.index, required this.color});
}

/// Диапазон, за который показывается график.
enum ChartRange { day, week, month, year, fiveYears, all }

extension ChartRangeX on ChartRange {
  String get label => switch (this) {
        ChartRange.day => 'День',
        ChartRange.week => 'Неделя',
        ChartRange.month => 'Месяц',
        ChartRange.year => 'Год',
        ChartRange.fiveYears => '5 лет',
        ChartRange.all => 'Всё время',
      };

  DateTime get from => switch (this) {
        // Именно сегодняшняя полночь: раньше брались двое суток назад, и на
        // графике «День» оказывались ещё позавчерашние торги.
        ChartRange.day => DateTime(DateTime.now().year, DateTime.now().month, DateTime.now().day),
        ChartRange.week => DateTime.now().subtract(const Duration(days: 7)),
        ChartRange.month => DateTime.now().subtract(const Duration(days: 31)),
        ChartRange.year => DateTime.now().subtract(const Duration(days: 365)),
        ChartRange.fiveYears => DateTime.now().subtract(const Duration(days: 365 * 5)),
        ChartRange.all => DateTime(1990),
      };

  /// Интервал свечи подбирается под диапазон: за день нужны минуты, за пять
  /// лет — недели, иначе точек либо слишком мало, либо десятки тысяч.
  int get interval => switch (this) {
        ChartRange.day => 10,
        ChartRange.week => 60,
        ChartRange.month => 24,
        ChartRange.year => 24,
        ChartRange.fiveYears => 7,
        ChartRange.all => 31,
      };

  /// Для «Дня» биржа может ничего не отдать: выходной или торги ещё не
  /// начались. Тогда имеет смысл показать последнюю прошедшую сессию, а не
  /// пустой экран — за ней и ходим на несколько дней назад.
  DateTime get fallbackFrom => DateTime.now().subtract(const Duration(days: 6));

  /// Длина окна. У «всего времени» окна нет — прокручивать нечего.
  Duration? get span => switch (this) {
        ChartRange.day => const Duration(days: 1),
        ChartRange.week => const Duration(days: 7),
        ChartRange.month => const Duration(days: 31),
        ChartRange.year => const Duration(days: 365),
        ChartRange.fiveYears => const Duration(days: 365 * 5),
        ChartRange.all => null,
      };

  bool get scrollable => span != null;

  int get maxRows => switch (this) {
        ChartRange.day => 1000,
        ChartRange.week => 1000,
        ChartRange.month => 1000,
        ChartRange.year => 2000,
        ChartRange.fiveYears => 2000,
        ChartRange.all => 2000,
      };

  /// Во сколько раз грузим больше выбранного периода — это запас для листания.
  /// Пять окон влево-вправо хватает, чтобы прокрутка не упиралась в край на
  /// первом же движении.
  int get bufferFactor => scrollable ? 5 : 1;

  /// Левая граница загрузки с запасом.
  DateTime get bufferFrom {
    final s = span;
    if (s == null) return from;
    return DateTime.now().subtract(s * bufferFactor);
  }

  /// Левая календарная граница окна, оканчивающегося в [anchor]. В отличие от
  /// деления массива точек на части, выходные и пропуски торгов не меняют период.
  DateTime windowFrom(DateTime anchor) => switch (this) {
        ChartRange.day => anchor.subtract(const Duration(days: 1)),
        ChartRange.week => anchor.subtract(const Duration(days: 7)),
        ChartRange.month => _calendarBack(anchor, months: 1),
        ChartRange.year => _calendarBack(anchor, years: 1),
        ChartRange.fiveYears => _calendarBack(anchor, years: 5),
        ChartRange.all => DateTime(1990),
      };

  static DateTime _calendarBack(DateTime value, {int months = 0, int years = 0}) {
    final targetMonth = value.month - months;
    final normalized = DateTime(value.year - years, targetMonth, 1);
    final lastDay = DateTime(normalized.year, normalized.month + 1, 0).day;
    return DateTime(
      normalized.year,
      normalized.month,
      math.min(value.day, lastDay),
      value.hour,
      value.minute,
      value.second,
    );
  }
}

class ChartWindow {
  final int start;
  final int size;

  const ChartWindow({required this.start, required this.size});
}

/// Находит окно выбранной календарной длины, привязанное к последней котировке.
ChartWindow chartWindowForDates(List<DateTime> dates, ChartRange range) {
  if (dates.isEmpty) return const ChartWindow(start: 0, size: 0);
  if (range == ChartRange.all) return ChartWindow(start: 0, size: dates.length);
  final from = range.windowFrom(dates.last);
  var start = dates.indexWhere((date) => !date.isBefore(from));
  if (start < 0) start = math.max(0, dates.length - 1);
  return ChartWindow(start: start, size: dates.length - start);
}


/// Что сейчас разглядывают на графике: одну точку под пальцем или отрезок
/// между двумя пальцами. Индексы — в полном наборе значений графика.
class ChartInspection {
  final int? index;
  final int? from;
  final int? to;

  const ChartInspection.point(int this.index)
      : from = null,
        to = null;

  const ChartInspection.range(int this.from, int this.to) : index = null;

  bool get isRange => from != null && to != null;

  /// Индексы внутри набора длины [length] — набор мог смениться, пока палец
  /// лежал на графике.
  bool fits(int length) => isRange
      ? from! >= 0 && to! >= 0 && from! < length && to! < length
      : index != null && index! >= 0 && index! < length;

  @override
  bool operator ==(Object other) =>
      other is ChartInspection && other.index == index && other.from == from && other.to == to;

  @override
  int get hashCode => Object.hash(index, from, to);
}

/// Цены в колонке справа — не больше 4 знаков после запятой, одинаково у
/// максимума, минимума и средней.
double _round4(double v) => (v * 10000).roundToDouble() / 10000;

/// Цена для колонки справа: дешёвые бумаги — ровно 4 знака, остальные — как
/// везде в приложении.
String _sideText(double v, String Function(double) format) =>
    v.abs() < 1 ? v.toStringAsFixed(4).replaceAll('.', ',') : format(_round4(v));

/// Разница между двумя точками графика: «+42 310 ₽ · +2.30%».
String chartDiffLabel(double from, double to, String Function(double) priceLabel) {
  final diff = to - from;
  final pct = from == 0 ? 0.0 : diff / from.abs() * 100;
  final sign = diff >= 0 ? '+' : '';
  return '$sign${priceLabel(diff)} · $sign${pct.toStringAsFixed(2)}%';
}

class Sparkline extends StatefulWidget {
  final List<double> values;
  final Color color;
  final double height;
  final bool fill;
  final bool interactive;
  final String Function(int index, double value)? tooltipBuilder;

  /// Подпись даты для точки — нужна для замера двумя пальцами.
  final String Function(int index)? dateLabel;

  /// Как показывать цену в окне замера.
  final String Function(double value)? priceLabel;

  /// Отметки на линии — сделки по бумаге.
  final List<SparkMarker> markers;

  /// Что показать при нажатии на отметку сделки. Строки разделяются \n.
  final String Function(int index)? markerLabel;

  /// Сколько точек видно одновременно. null — рисуем весь набор.
  final int? windowSize;

  /// Индекс левой видимой точки. Дробный — за счёт этого линия едет плавно,
  /// а не прыгает от точки к точке.
  final double windowStart;

  /// Пользователь тянет график: сдвиг в точках графика (уже пересчитанный из
  /// пикселей). Экран двигает окно и перерисовывает те же данные — ничего не
  /// загружается, поэтому движение получается непрерывным.
  final void Function(double deltaPoints)? onPan;

  /// Жест закончился — можно, например, догрузить историю.
  final VoidCallback? onPanEnd;

  /// Куда сообщать, что разглядывают на графике. Если задано, поверх графика
  /// ничего не рисуется: значения показывает сам экран — на месте суммы над
  /// графиком. Без него подсказки рисуются тонкой строкой на самом графике.
  final ValueNotifier<ChartInspection?>? inspection;

  /// Опорный уровень — например, средняя цена покупки. Рисуется пунктиром
  /// с подписью [referenceLabel] у правого края. Если уровень вне видимого
  /// диапазона, пунктира нет, а подпись прижимается к краю со стрелкой.
  final double? referenceValue;
  final String? referenceLabel;

  /// Справа от графика — колонка с ценами: максимум и минимум видимого
  /// периода и опорный уровень (средняя цена), каждая плашкой на своей
  /// высоте. Подпись опорного уровня тогда на самом графике не рисуется.
  final bool sideLabels;

  /// Как писать цены в колонке справа. Не задано — как [priceLabel].
  final String Function(double value)? sideLabel;

  const Sparkline({
    super.key,
    required this.values,
    required this.color,
    this.height = 140,
    this.fill = true,
    this.interactive = true,
    this.tooltipBuilder,
    this.dateLabel,
    this.priceLabel,
    this.markers = const [],
    this.markerLabel,
    this.windowSize,
    this.windowStart = 0,
    this.onPan,
    this.onPanEnd,
    this.inspection,
    this.referenceValue,
    this.referenceLabel,
    this.sideLabels = false,
    this.sideLabel,
  });

  /// Ширина колонки с ценами справа.
  static const sideWidth = 70.0;

  @override
  State<Sparkline> createState() => _SparklineState();
}

class _SparklineState extends State<Sparkline> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: AppDuration.chart);
  int? _touch;

  /// Позиции всех прижатых пальцев. Считаем их сами через Listener: обычные
  /// жесты отдают только один указатель, а для замера нужны оба.
  final Map<int, double> _pointers = {};
  bool _multiTouchGesture = false;
  double _panDuringGesture = 0;
  Timer? _holdTimer;
  int? _primaryPointer;
  double _primaryDownX = 0;
  bool _trackingTouch = false;

  /// Отметка сделки, по которой нажали: её окно висит до следующего нажатия.
  int? _marker;

  /// Границы замера двумя пальцами — индексы точек графика.
  int? _rangeLeft;
  int? _rangeRight;

  bool get _measuring => _rangeLeft != null && _rangeRight != null;

  bool get _canScroll => widget.onPan != null;

  /// Сколько точек видно: либо заданное окно, либо весь набор.
  int get _visible {
    final size = widget.windowSize;
    if (size == null) return widget.values.length;
    return size.clamp(2, widget.values.length);
  }

  /// Ширина одной точки в пикселях.
  double _step(double width) => width / (_visible - 1);

  /// Индекс точки под пальцем — с поправкой на положение окна.
  int _indexAt(double dx, double width) {
    // Палец за краем графика держит крайнюю видимую точку — уйти за левый
    // или правый край нельзя.
    final raw = widget.windowStart + dx.clamp(0.0, width) / _step(width);
    final first = widget.windowStart.ceil().clamp(0, widget.values.length - 1);
    final last = (widget.windowStart + _visible - 1).floor().clamp(first, widget.values.length - 1);
    return raw.round().clamp(first, last);
  }

  void _syncRange(double width) {
    if (_pointers.length < 2) {
      if (_measuring) {
        setState(() {
          _rangeLeft = null;
          _rangeRight = null;
        });
      }
      return;
    }

    final xs = _pointers.values.toList()..sort();
    final left = _indexAt(xs.first, width);
    final right = _indexAt(xs.last, width);
    if (left != _rangeLeft || right != _rangeRight) {
      final started = !_measuring;
      setState(() {
        _rangeLeft = left;
        _rangeRight = right;
        _touch = null;
      });
      if (started) HapticFeedback.selectionClick();
    }
  }

  @override
  void initState() {
    super.initState();
    _c.forward();
  }

  @override
  void didUpdateWidget(covariant Sparkline old) {
    super.didUpdateWidget(old);
    if (old.values.length != widget.values.length) {
      _c.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _holdTimer?.cancel();
    _c.dispose();
    // Экран не должен остаться с «замороженным» замером, если график исчез,
    // пока палец лежал на нём. Сбрасываем после кадра: во время разборки
    // дерева перестраивать соседние виджеты нельзя.
    final notifier = widget.inspection;
    if (notifier != null && notifier.value != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        // Экран мог уйти вместе с графиком и уже освободить уведомитель.
        try {
          notifier.value = null;
        } catch (_) {}
      });
    }
    super.dispose();
  }

  /// Любое изменение касания или замера сразу уходит экрану.
  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    _publish();
  }

  void _publish() {
    final notifier = widget.inspection;
    if (notifier == null) return;
    final ChartInspection? next = _measuring
        ? ChartInspection.range(_rangeLeft!, _rangeRight!)
        : _touch != null
            ? ChartInspection.point(_touch!)
            : null;
    if (notifier.value != next) notifier.value = next;
  }

  void _updateTouch(double dx, double width) {
    final n = widget.values.length;
    if (n < 2) return;
    final idx = _indexAt(dx, width);
    if (idx != _touch) {
      setState(() => _touch = idx);
      HapticFeedback.selectionClick();
    }
  }

  void _startTouchTracking(int pointer, double dx, double width) {
    _holdTimer?.cancel();
    _primaryPointer = pointer;
    _primaryDownX = dx;
    _trackingTouch = false;
    _holdTimer = Timer(const Duration(milliseconds: 300), () {
      if (!mounted || _multiTouchGesture || _pointers.length != 1 || !_pointers.containsKey(pointer)) return;
      _trackingTouch = true;
      _updateTouch(_pointers[pointer]!, width);
    });
  }

  void _moveTouchTracking(int pointer, double dx, double width) {
    if (pointer != _primaryPointer) return;
    if (_trackingTouch) {
      _updateTouch(dx, width);
    } else if ((dx - _primaryDownX).abs() > 10) {
      _holdTimer?.cancel();
    }
  }

  void _stopTouchTracking(int pointer) {
    if (pointer != _primaryPointer) return;
    _holdTimer?.cancel();
    _primaryPointer = null;
    if (_trackingTouch || _touch != null) {
      _trackingTouch = false;
      if (mounted) setState(() => _touch = null);
    }
  }

  /// Отметка сделки рядом с точкой нажатия. Ищем по расстоянию в пикселях, а
  /// не по индексу: на длинном периоде одна точка графика — это несколько
  /// дней, и попасть пальцем ровно в неё нельзя.
  int? _markerNear(double dx, double width) {
    if (widget.markers.isEmpty || widget.values.length < 2) return null;
    final step = _step(width);
    int? best;
    double bestDistance = 22;
    for (final m in widget.markers) {
      if (m.index < 0 || m.index >= widget.values.length) continue;
      final distance = ((m.index - widget.windowStart) * step - dx).abs();
      if (distance < bestDistance) {
        bestDistance = distance;
        best = m.index;
      }
    }
    return best;
  }

  void _handleTap(double dx, double width) {
    final marker = _markerNear(dx, width);
    setState(() {
      _touch = null;
      // Повторное нажатие по той же отметке закрывает окно.
      _marker = (marker != null && marker != _marker) ? marker : null;
    });
    if (marker != null) HapticFeedback.selectionClick();
  }

  /// Подсказка по центру над точкой [x], но не за краями графика.
  Widget _anchored(double x, Widget child, {required bool top}) => Positioned.fill(
        child: IgnorePointer(
          child: CustomSingleChildLayout(
            delegate: _AnchorDelegate(x: x, top: top),
            child: child,
          ),
        ),
      );

  List<Widget> _rangeHints(List<double> values, double w) {
    final from = values[_rangeLeft!];
    final to = values[_rangeRight!];
    final priceLabel = widget.priceLabel ?? ((double v) => v.toStringAsFixed(2));
    final leftX = (_rangeLeft! - widget.windowStart) * _step(w);
    final rightX = (_rangeRight! - widget.windowStart) * _step(w);
    final fromDate = widget.dateLabel?.call(_rangeLeft!) ?? '';
    final toDate = widget.dateLabel?.call(_rangeRight!) ?? '';
    // Пальцы рядом — две подписи налезли бы друг на друга, пишем одну.
    final close = (rightX - leftX).abs() < 110;

    Widget at(double x, Widget child, {required bool top}) => _anchored(x, child, top: top);

    return [
      at(
        (leftX + rightX) / 2,
        _HintPill(
          text: chartDiffLabel(from, to, priceLabel),
          color: AppColors.pnl(to - from),
          strong: true,
        ),
        top: true,
      ),
      if (fromDate.isNotEmpty || toDate.isNotEmpty) ...[
        if (close)
          at((leftX + rightX) / 2, _HintPill(text: '$fromDate — $toDate', color: widget.color), top: false)
        else ...[
          if (fromDate.isNotEmpty) at(leftX, _HintPill(text: fromDate, color: widget.color), top: false),
          if (toDate.isNotEmpty) at(rightX, _HintPill(text: toDate, color: widget.color), top: false),
        ],
      ],
    ];
  }

  @override
  Widget build(BuildContext context) {
    final values = widget.values;
    if (values.length < 2) {
      return SizedBox(
        height: widget.height,
        child: Center(
          child: Text(
            'Мало данных для графика',
            style: TextStyle(fontSize: 12, color: context.dim),
          ),
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        // Средняя выше (1) или ниже (−1) видимого периода — тогда её плашка
        // стоит над или под графиком.
        var outside = 0;
        final refValue = widget.referenceValue;
        final sideFmt = widget.sideLabel ?? widget.priceLabel ?? ((double v) => v.toStringAsFixed(2));
        var side = 0.0;
        if (widget.sideLabels) {
          final first = widget.windowStart.floor().clamp(0, values.length - 1);
          final last = (widget.windowStart + _visible).ceil().clamp(0, values.length - 1);
          var lo = values[first], hi = values[first];
          for (var i = first; i <= last; i++) {
            if (values[i] < lo) lo = values[i];
            if (values[i] > hi) hi = values[i];
          }
          if (refValue != null) outside = refValue > hi ? 1 : (refValue < lo ? -1 : 0);
          // Колонка справа — ровно по ширине самой длинной плашки: график
          // занимает всё остальное место.
          double widthOf(String t) => (TextPainter(
                text: TextSpan(text: t, style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600)),
                textDirection: TextDirection.ltr,
                textScaler: MediaQuery.textScalerOf(context),
              )..layout())
                  .width;
          var widest = math.max(widthOf(_sideText(hi, sideFmt)), widthOf(_sideText(lo, sideFmt)));
          if (refValue != null && outside == 0) widest = math.max(widest, widthOf(_sideText(refValue, sideFmt)));
          side = widest + 12 + 6;
        }
        final w = constraints.maxWidth - side;
        final touchedX =
            _touch == null ? 0.0 : (_touch! - widget.windowStart) * _step(w);

        final chart = Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: widget.interactive
              ? (e) {
                  if (_pointers.isEmpty) {
                    _panDuringGesture = 0;
                    _startTouchTracking(e.pointer, e.localPosition.dx, w);
                  }
                  _pointers[e.pointer] = e.localPosition.dx;
                  if (_pointers.length >= 2) {
                    _holdTimer?.cancel();
                    _trackingTouch = false;
                    if (_touch != null) setState(() => _touch = null);
                    _multiTouchGesture = true;
                    // Если первый палец успел чуть сдвинуть окно до появления
                    // второго, возвращаем график на исходное место.
                    if (_panDuringGesture != 0 && widget.onPan != null) {
                      widget.onPan!(-_panDuringGesture);
                      _panDuringGesture = 0;
                    }
                  }
                  _syncRange(w);
                }
              : null,
          onPointerMove: widget.interactive
              ? (e) {
                  _pointers[e.pointer] = e.localPosition.dx;
                  _moveTouchTracking(e.pointer, e.localPosition.dx, w);
                  _syncRange(w);
                }
              : null,
          onPointerUp: widget.interactive
              ? (e) {
                  _stopTouchTracking(e.pointer);
                  _pointers.remove(e.pointer);
                  _syncRange(w);
                  if (_pointers.isEmpty) {
                    Future.microtask(() => _multiTouchGesture = false);
                  }
                }
              : null,
          onPointerCancel: widget.interactive
              ? (e) {
                  _stopTouchTracking(e.pointer);
                  _pointers.remove(e.pointer);
                  _syncRange(w);
                  if (_pointers.isEmpty) {
                    Future.microtask(() => _multiTouchGesture = false);
                  }
                }
              : null,
          // Пока палец ведёт по графику (удержание или замер двумя пальцами),
          // вертикальное движение забирает график — страница не прокручивается.
          child: RawGestureDetector(
          behavior: HitTestBehavior.opaque,
          gestures: {
            if (widget.interactive)
              _ChartVerticalLock: GestureRecognizerFactoryWithHandlers<_ChartVerticalLock>(
                () => _ChartVerticalLock(() => _trackingTouch || _pointers.length >= 2),
                (r) => r
                  ..active = (() => _trackingTouch || _pointers.length >= 2)
                  ..onUpdate = (_) {},
              ),
          },
          child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          // Перетаскивание листает период — но только если экран это разрешил.
          // Тянем — окно едет вместе с пальцем, точка в точку.
          onHorizontalDragUpdate:
              _canScroll
                  ? (d) {
                      if (_multiTouchGesture || _pointers.length >= 2 || _trackingTouch) return;
                      final delta = -d.delta.dx / _step(w);
                      _panDuringGesture += delta;
                      widget.onPan!(delta);
                    }
                  : null,
          onHorizontalDragEnd: _canScroll
              ? (_) {
                  if (!_multiTouchGesture) widget.onPanEnd?.call();
                }
              : null,
          // Удержание обрабатывает Listener выше и больше не проигрывает
          // горизонтальному drag-жесту при небольшом движении пальца.
          onTapDown: widget.interactive ? (d) => _updateTouch(d.localPosition.dx, w) : null,
          onTapUp: widget.interactive ? (d) => _handleTap(d.localPosition.dx, w) : null,
          onTapCancel: widget.interactive ? () => setState(() => _touch = null) : null,
          child: SizedBox(
            height: outside != 0 ? math.max(40.0, widget.height - 24) : widget.height,
            width: double.infinity,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                Positioned.fill(
                  // RepaintBoundary даёт линии собственный слой: при листании
                  // перерисовывается только он, а не карточка с заголовком,
                  // вкладками и подписями вокруг.
                  child: RepaintBoundary(
                  child: AnimatedBuilder(
                    animation: _c,
                    builder: (context, _) => CustomPaint(
                      painter: _SparklinePainter(
                        values: values,
                        color: widget.color,
                        progress: Curves.easeOutCubic.transform(_c.value),
                        fill: widget.fill,
                        touchIndex: _touch,
                        markers: widget.markers,
                        windowStart: widget.windowStart,
                        windowSize: _visible,
                        rangeLeft: _rangeLeft,
                        rangeRight: _rangeRight,
                        selectedMarker: _marker,
                        referenceValue: widget.referenceValue,
                        referenceLabel: widget.referenceLabel,
                        sideWidth: side,
                        sideFormat: sideFmt,
                        labelBackground: context.isDark ? AppColors.darkSurfaceTop : Colors.white,
                        labelText: context.isDark ? Colors.white : const Color(0xFF1D2434),
                      ),
                    ),
                  ),
                  ),
                ),
                // Касание одним пальцем: строка с датой и значением у верхнего
                // края, сдвигается вслед за пальцем, но не выходит за график.
                if (_touch != null && !_measuring && widget.inspection == null)
                  _anchored(
                    touchedX,
                    _HintPill(
                      text: (widget.tooltipBuilder?.call(_touch!, values[_touch!]) ??
                              values[_touch!].toStringAsFixed(0))
                          .split('\n')
                          .where((l) => l.trim().isNotEmpty)
                          .join(' · '),
                      color: widget.color,
                    ),
                    top: true,
                  ),
                if (_marker != null && !_measuring && widget.markerLabel != null)
                  Positioned(
                    left: ((_marker! - widget.windowStart) * _step(w) - 80)
                        .clamp(0.0, math.max(0.0, w - 160)),
                    bottom: 8,
                    child: _Tooltip(
                      text: widget.markerLabel!(_marker!),
                      color: widget.markers
                              .firstWhere((m) => m.index == _marker,
                                  orElse: () => SparkMarker(index: _marker!, color: widget.color))
                              .color,
                    ),
                  ),
                // Замер двумя пальцами: итог строкой сверху, даты — внизу,
                // под каждой из линий.
                if (_measuring && widget.inspection == null)
                  ..._rangeHints(values, w),
              ],
            ),
          ),
          ),
          ),
        );
        if (!widget.sideLabels || outside == 0) return chart;
        final ref = widget.referenceValue!;
        final plaque = Align(
          alignment: Alignment.centerRight,
          child: Container(
            margin: const EdgeInsets.only(right: 4),
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(color: AppColors.violet, borderRadius: BorderRadius.circular(6)),
            child: Text(
              '${_sideText(ref, widget.sideLabel ?? widget.priceLabel ?? ((double v) => v.toStringAsFixed(2)))} ${outside > 0 ? '↑' : '↓'}',
              style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: Colors.white),
            ),
          ),
        );
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (outside > 0) ...[plaque, const SizedBox(height: 4)],
            chart,
            if (outside < 0) ...[const SizedBox(height: 4), plaque],
          ],
        );
      },
    );
  }
}


/// Ставит подсказку центром над точкой по горизонтали, прижимая к краям
/// графика, если она туда не помещается.
class _AnchorDelegate extends SingleChildLayoutDelegate {
  final double x;
  final bool top;

  _AnchorDelegate({required this.x, required this.top});

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) => constraints.loosen();

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final maxLeft = math.max(0.0, size.width - childSize.width);
    final left = (x - childSize.width / 2).clamp(0.0, maxLeft).toDouble();
    return Offset(left, top ? 0.0 : size.height - childSize.height);
  }

  @override
  bool shouldRelayout(_AnchorDelegate oldDelegate) => oldDelegate.x != x || oldDelegate.top != top;
}

/// Подсказка на графике в одну строку — небольшая, чтобы закрывать как
/// можно меньше линии.
class _HintPill extends StatelessWidget {
  final String text;
  final Color color;
  final bool strong;

  const _HintPill({required this.text, required this.color, this.strong = false});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: (context.isDark ? AppColors.darkSurfaceTop : Colors.white).withOpacity(0.92),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withOpacity(0.45)),
      ),
      child: Text(
        text,
        maxLines: 1,
        softWrap: false,
        overflow: TextOverflow.visible,
        style: TextStyle(
          fontSize: strong ? 11.5 : 10.5,
          fontWeight: strong ? FontWeight.w700 : FontWeight.w600,
          color: strong ? color : context.dim,
        ),
      ),
    );
  }
}

class _Tooltip extends StatelessWidget {
  final String text;
  final Color color;

  const _Tooltip({required this.text, required this.color});

  @override
  Widget build(BuildContext context) {
    // Каждая строка — отдельный Text без переносов. Раньше это был один Text с
    // \n и ограничением в две строки: длинная дата со временем занимала обе,
    // и значение до экрана не доходило.
    final lines = text.split('\n').where((l) => l.trim().isNotEmpty).toList();

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: context.isDark ? AppColors.darkSurfaceTop : Colors.white,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withOpacity(0.45)),
        boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.25), blurRadius: 14)],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          for (int i = 0; i < lines.length; i++)
            Text(
              lines[i],
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.visible,
              style: TextStyle(
                // Первая строка — когда, остальные — сколько.
                fontSize: i == 0 ? 10.5 : 12.5,
                fontWeight: i == 0 ? FontWeight.w600 : FontWeight.w700,
                color: i == 0 ? context.dim : null,
              ),
            ),
        ],
      ),
    );
  }
}

/// Кривая через все точки (Фритч — Карлсон): не выходит за пределы
/// соседних значений и не «промахивается» мимо точек.
Path _monotonePath(List<Offset> p) {
  final path = Path()..moveTo(p.first.dx, p.first.dy);
  final n = p.length;
  if (n < 3) {
    for (var i = 1; i < n; i++) {
      path.lineTo(p[i].dx, p[i].dy);
    }
    return path;
  }
  final d = List<double>.generate(n - 1, (i) {
    final dx = p[i + 1].dx - p[i].dx;
    return dx.abs() < 1e-9 ? 0 : (p[i + 1].dy - p[i].dy) / dx;
  });
  final m = List<double>.filled(n, 0);
  m[0] = d[0];
  m[n - 1] = d[n - 2];
  for (var i = 1; i < n - 1; i++) {
    m[i] = d[i - 1] * d[i] <= 0 ? 0 : (d[i - 1] + d[i]) / 2;
  }
  for (var i = 0; i < n - 1; i++) {
    if (d[i] == 0) {
      m[i] = 0;
      m[i + 1] = 0;
      continue;
    }
    final a = m[i] / d[i];
    final b = m[i + 1] / d[i];
    final s = a * a + b * b;
    if (s > 9) {
      final t = 3 / math.sqrt(s);
      m[i] = t * a * d[i];
      m[i + 1] = t * b * d[i];
    }
  }
  for (var i = 0; i < n - 1; i++) {
    final h = p[i + 1].dx - p[i].dx;
    path.cubicTo(
      p[i].dx + h / 3,
      p[i].dy + m[i] * h / 3,
      p[i + 1].dx - h / 3,
      p[i + 1].dy - m[i + 1] * h / 3,
      p[i + 1].dx,
      p[i + 1].dy,
    );
  }
  return path;
}

class _SparklinePainter extends CustomPainter {
  final List<double> values;
  final Color color;
  final double progress;
  final bool fill;
  final int? touchIndex;
  final List<SparkMarker> markers;
  final int? rangeLeft;
  final int? rangeRight;
  final int? selectedMarker;
  final double windowStart;
  final int windowSize;
  final double? referenceValue;
  final String? referenceLabel;
  final Color labelBackground;
  final Color labelText;
  final double sideWidth;
  final String Function(double) sideFormat;

  _SparklinePainter({
    required this.values,
    required this.color,
    required this.progress,
    required this.fill,
    this.touchIndex,
    this.markers = const [],
    this.rangeLeft,
    this.rangeRight,
    this.selectedMarker,
    this.windowStart = 0,
    required this.windowSize,
    this.referenceValue,
    this.referenceLabel,
    this.labelBackground = Colors.white,
    this.labelText = Colors.black,
    this.sideWidth = 0,
    required this.sideFormat,
  });

  static const _referenceColor = AppColors.violet;

  @override
  void paint(Canvas canvas, Size full) {
    if (values.length < 2 || full.width <= sideWidth || full.height <= 0) return;
    // Сам график — левее колонки с ценами.
    final size = Size(full.width - sideWidth, full.height);

    // Окно просмотра: рисуем не весь набор, а видимый отрезок. Масштаб по
    // вертикали тоже считается по нему — иначе при листании линия выглядела бы
    // плоской, потому что диапазон брался по всем загруженным данным.
    final visible = windowSize.clamp(2, values.length);
    final firstVisible = windowStart.floor().clamp(0, values.length - 1);
    final lastVisible = (windowStart + visible).ceil().clamp(0, values.length - 1);

    double minV = values[firstVisible];
    double maxV = values[firstVisible];
    for (int i = firstVisible; i <= lastVisible; i++) {
      final v = values[i];
      if (v < minV) minV = v;
      if (v > maxV) maxV = v;
    }
    // Плоская линия (все значения равны) не должна схлопываться в ноль
    // высоты — раздвигаем диапазон искусственно и рисуем её посередине.
    if ((maxV - minV).abs() < 1e-9) {
      minV -= 1;
      maxV += 1;
    }

    const padTop = 14.0;
    const padBottom = 8.0;
    final usable = size.height - padTop - padBottom;

    // Шаг между точками — по видимому окну, а положение точки отсчитывается от
    // его левого края. Соседние точки за краями тоже считаем: линия должна
    // входить в экран и выходить из него, а не обрываться.
    final step = size.width / (visible - 1);
    final points = <Offset>[];
    final indices = <int>[];
    for (int i = math.max(0, firstVisible - 1);
        i <= math.min(values.length - 1, lastVisible + 1);
        i++) {
      final x = (i - windowStart) * step;
      final norm = (values[i] - minV) / (maxV - minV);
      points.add(Offset(x, padTop + (1 - norm) * usable));
      indices.add(i);
    }
    if (points.length < 2) return;

    /// Точка по абсолютному индексу значения. Список точек теперь частичный —
    /// только видимое окно, поэтому обращаться к нему по индексу значения
    /// нельзя.
    Offset? pointAt(int index) {
      final at = indices.indexOf(index);
      if (at >= 0) return points[at];
      if (index < 0 || index >= values.length) return null;
      // Точка за пределами окна — считаем её положение по той же формуле.
      final norm = (values[index] - minV) / (maxV - minV);
      return Offset((index - windowStart) * step, padTop + (1 - norm) * usable);
    }

    // За пределы карточки линия и заливка не выходят.
    canvas.save();
    canvas.clipRect(Rect.fromLTWH(0, 0, size.width, size.height));

    // Сглаживание через квадратичные кривые по серединам отрезков — линия
    // получается мягкой, но не «уезжает» за пределы реальных значений, как
    // это делают кубические сплайны на резких скачках.
    // Монотонная кубическая кривая: плавная, без выбросов за значения и,
    // главное, проходит точно через каждую точку — подсветка под пальцем
    // всегда лежит на линии.
    final line = _monotonePath(points);

    // Частичный путь для анимации «прочерчивания»
    final drawn = Path();
    for (final metric in line.computeMetrics()) {
      drawn.addPath(metric.extractPath(0, metric.length * progress), Offset.zero);
    }

    if (fill) {
      final cutX = size.width * progress;
      final area = Path.from(drawn)
        ..lineTo(cutX, size.height)
        ..lineTo(points.first.dx, size.height)
        ..close();
      final areaPaint = Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [color.withOpacity(0.32), color.withOpacity(0.02)],
        ).createShader(Rect.fromLTWH(0, 0, size.width, size.height));
      canvas.drawPath(area, areaPaint);
    }

    // Максимум и минимум периода — тонкий серый пунктир к их плашкам.
    if (sideWidth > 0) {
      final grey = Paint()
        ..color = labelText.withOpacity(0.35)
        ..strokeWidth = 1;
      for (final y in [padTop, padTop + usable]) {
        for (double x = 0; x < size.width; x += 7) {
          canvas.drawLine(Offset(x, y), Offset(math.min(x + 3, size.width), y), grey);
        }
      }
    }

    // Опорный уровень (средняя цена покупки) — пунктир под линией цены.
    final ref = referenceValue;
    double? refY;
    if (ref != null && ref >= minV && ref <= maxV) {
      refY = padTop + (1 - (ref - minV) / (maxV - minV)) * usable;
      final dash = Paint()
        ..color = _referenceColor.withOpacity(0.85)
        ..strokeWidth = 1.5;
      for (double x = 0; x < size.width; x += 10) {
        canvas.drawLine(Offset(x, refY), Offset(math.min(x + 6, size.width), refY), dash);
      }
    }

    // Свечение под линией
    final glow = Paint()
      ..color = color.withOpacity(0.45)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 6
      ..strokeCap = StrokeCap.round
      ..maskFilter = const ui.MaskFilter.blur(ui.BlurStyle.normal, 8);
    canvas.drawPath(drawn, glow);

    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.6
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.drawPath(drawn, stroke);

    // Точка на конце линии — «где мы сейчас»
    if (progress > 0.98) {
      final last = points.last;
      canvas.drawCircle(last, 8, Paint()..color = color.withOpacity(0.22));
      canvas.drawCircle(last, 4, Paint()..color = color);
      canvas.drawCircle(last, 1.8, Paint()..color = Colors.white);
    }

    // Отметки сделок: рисуем после линии, чтобы они были поверх, но до
    // подсветки пальца — она всегда должна оставаться заметнее всего.
    if (progress > 0.98) {
      for (final m in markers) {
        final p = pointAt(m.index);
        // Отметку вне видимого окна не рисуем.
        if (p == null || p.dx < -12 || p.dx > size.width + 12) continue;
        final selected = m.index == selectedMarker;
        // Вертикальных линий до низа больше нет — они забивали график. Осталась
        // сама точка, а выбранная подсвечивается ореолом.
        if (selected) {
          canvas.drawCircle(p, 11, Paint()..color = m.color.withOpacity(0.22));
        }
        canvas.drawCircle(p, selected ? 6.5 : 5.5, Paint()..color = m.color.withOpacity(0.95));
        canvas.drawCircle(
          p,
          selected ? 6.5 : 5.5,
          Paint()
            ..color = Colors.white.withOpacity(0.9)
            ..style = PaintingStyle.stroke
            ..strokeWidth = selected ? 2 : 1.6,
        );
      }
    }

    // Подпись опорного уровня — у правого края. Пока палец на графике, её
    // нет: на её месте могут быть подсказки касания или замера.
    final label = referenceLabel;
    if (ref != null &&
        sideWidth == 0 &&
        label != null &&
        label.isNotEmpty &&
        progress > 0.98 &&
        touchIndex == null &&
        rangeLeft == null) {
      final above = ref > maxV;
      final below = ref < minV;
      final text = above ? '$label ↑' : below ? '$label ↓' : label;
      final tp = TextPainter(
        text: TextSpan(
          text: text,
          style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: labelText),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final w = tp.width + 16;
      final h = tp.height + 6;
      final left = size.width - w - 2;
      double top;
      if (refY != null) {
        // Над пунктиром, а если там точка сделки или конец линии — под ним.
        Rect at(double y) => Rect.fromLTWH(left, y, w, h);
        bool busy(Rect r) {
          final inflated = r.inflate(6);
          if (inflated.contains(points.last)) return true;
          for (final m in markers) {
            final p = pointAt(m.index);
            if (p != null && inflated.contains(p)) return true;
          }
          return false;
        }
        final up = (refY - h - 4).clamp(0.0, size.height - h).toDouble();
        final down = (refY + 4).clamp(0.0, size.height - h).toDouble();
        top = !busy(at(up)) ? up : (!busy(at(down)) ? down : up);
      } else {
        top = above ? 2 : size.height - h - 2;
      }
      final rect = RRect.fromRectAndRadius(Rect.fromLTWH(left, top, w, h), Radius.circular(h / 2));
      canvas.drawRRect(rect, Paint()..color = labelBackground.withOpacity(0.92));
      canvas.drawRRect(
        rect,
        Paint()
          ..color = _referenceColor
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.3,
      );
      tp.paint(canvas, Offset(left + 8, top + 3));
    }

    // Замер двумя пальцами: затемняем всё вне диапазона и ставим по вертикали
    // на каждой границе — так видно, между какими точками считается разница.
    if (rangeLeft != null && rangeRight != null) {
      final li = rangeLeft!.clamp(0, values.length - 1);
      final ri = rangeRight!.clamp(0, values.length - 1);
      final a = pointAt(li);
      final b = pointAt(ri);
      if (a == null || b == null) {
        canvas.restore();
        return;
      }
      // Замер окрашивается по направлению: цена выросла — зелёным, упала —
      // красным. Так итог заметен ещё до чтения чисел.
      final rangeColor = AppColors.pnl(values[ri] - values[li]);

      canvas.drawRect(
        Rect.fromLTRB(a.dx, 0, b.dx, size.height),
        Paint()..color = rangeColor.withOpacity(0.12),
      );

      for (final p in <Offset>[a, b]) {
        canvas.drawLine(
          Offset(p.dx, 0),
          Offset(p.dx, size.height),
          Paint()
            ..color = rangeColor.withOpacity(0.8)
            ..strokeWidth = 1.4,
        );
        canvas.drawCircle(p, 5, Paint()..color = rangeColor);
        canvas.drawCircle(
          p,
          5,
          Paint()
            ..color = Colors.white.withOpacity(0.9)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.6,
        );
      }
    }

    // Подсветка точки под пальцем
    final touchPoint = touchIndex == null ? null : pointAt(touchIndex!);
    if (touchPoint != null) {
      final guide = Paint()
        ..color = color.withOpacity(0.35)
        ..strokeWidth = 1.2;
      canvas.drawLine(Offset(touchPoint.dx, 0), Offset(touchPoint.dx, size.height), guide);
      canvas.drawCircle(touchPoint, 9, Paint()..color = color.withOpacity(0.25));
      canvas.drawCircle(touchPoint, 5, Paint()..color = color);
      canvas.drawCircle(touchPoint, 2.2, Paint()..color = Colors.white);
    }

    canvas.restore();

    if (sideWidth > 0 && progress > 0.98) {
      _paintSide(canvas, size, minV, maxV, padTop, usable);
    }
  }

  /// Цены справа: максимум, опорный уровень и минимум — плашками на своей
  /// высоте. Плашки не налезают друг на друга и не выходят за график.
  void _paintSide(Canvas canvas, Size chart, double minV, double maxV, double padTop, double usable) {
    double yOf(double v) => padTop + (1 - (v - minV) / (maxV - minV)) * usable;
    final neutralBg = labelText.withOpacity(0.1);
    final items = <(double, String, Color, Color)>[
      // Максимум — зелёным, минимум — красным.
      (yOf(maxV), _sideText(maxV, sideFormat), neutralBg, AppColors.positive),
      (yOf(minV), _sideText(minV, sideFormat), neutralBg, AppColors.negative),
    ];
    final ref = referenceValue;
    // Средняя вне периода рисуется не здесь, а плашкой над или под графиком.
    if (ref != null && ref >= minV && ref <= maxV) {
      items.add((yOf(ref), _sideText(ref, sideFormat), _referenceColor, Colors.white));
    }
    const h = 20.0;
    final tops = <double>[];
    final painted = <(double, TextPainter, Color)>[];
    for (final (y, text, bg, fg) in items) {
      final tp = TextPainter(
        text: TextSpan(text: text, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: fg)),
        textDirection: TextDirection.ltr,
        maxLines: 1,
        ellipsis: '…',
      )..layout(maxWidth: math.max(10, sideWidth - 18));
      var top = (y - h / 2).clamp(0.0, chart.height - h).toDouble();
      // Сдвигаем от уже поставленных плашек.
      for (var guard = 0; guard < 4; guard++) {
        final hit = tops.where((t) => (t - top).abs() < h + 2).toList();
        if (hit.isEmpty) break;
        final t = hit.first;
        top = top >= t ? t + h + 2 : t - h - 2;
        top = top.clamp(0.0, chart.height - h).toDouble();
      }
      tops.add(top);
      painted.add((top, tp, bg));
    }
    for (final (top, tp, bg) in painted) {
      final rect = RRect.fromRectAndRadius(
        Rect.fromLTWH(chart.width + sideWidth - tp.width - 12, top, tp.width + 12, h),
        const Radius.circular(6),
      );
      canvas.drawRRect(rect, Paint()..color = bg);
      tp.paint(canvas, Offset(chart.width + sideWidth - tp.width - 6, top + (h - tp.height) / 2));
    }
  }

  @override
  bool shouldRepaint(covariant _SparklinePainter old) =>
      old.progress != progress ||
      old.touchIndex != touchIndex ||
      old.color != color ||
      old.markers.length != markers.length ||
      old.rangeLeft != rangeLeft ||
      old.rangeRight != rangeRight ||
      old.selectedMarker != selectedMarker ||
      old.windowStart != windowStart ||
      old.windowSize != windowSize ||
      old.referenceValue != referenceValue ||
      old.referenceLabel != referenceLabel ||
      old.labelBackground != labelBackground ||
      old.sideWidth != sideWidth ||
      old.values.length != values.length;
}

// =============================================================================
// КОЛЬЦЕВАЯ ДИАГРАММА
// =============================================================================

/// Пончик с анимированным раскрытием, выделением доли по тапу (и по клику
/// на легенду) и живым центром: пока ничего не выбрано — там общая сумма,
/// при выборе — название доли и её процент.
class DonutChart extends StatefulWidget {
  final Map<String, double> data;
  final double size;
  final String Function(double) valueFormatter;
  final String centerLabel;

  const DonutChart({
    super.key,
    required this.data,
    required this.valueFormatter,
    this.size = 210,
    this.centerLabel = 'Всего',
  });

  @override
  State<DonutChart> createState() => _DonutChartState();
}

class _DonutChartState extends State<DonutChart> with TickerProviderStateMixin {
  late final AnimationController _enter = AnimationController(vsync: this, duration: AppDuration.chart)..forward();
  late final AnimationController _select =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 260), value: 1);
  int _selected = -1;

  @override
  void dispose() {
    _enter.dispose();
    _select.dispose();
    super.dispose();
  }

  void _select_(int i) {
    setState(() => _selected = _selected == i ? -1 : i);
    _select.forward(from: 0);
    HapticFeedback.selectionClick();
  }

  void _handleTap(Offset local) {
    final c = Offset(widget.size / 2, widget.size / 2);
    final v = local - c;
    final dist = v.distance;
    final outer = widget.size / 2;
    if (dist < outer * 0.42 || dist > outer) {
      if (_selected != -1) _select_(_selected);
      return;
    }
    double angle = math.atan2(v.dy, v.dx) + math.pi / 2; // отсчёт от «12 часов»
    if (angle < 0) angle += 2 * math.pi;

    final entries = widget.data.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    final total = entries.fold(0.0, (s, e) => s + e.value);
    if (total <= 0) return;
    double acc = 0;
    for (int i = 0; i < entries.length; i++) {
      final sweep = (entries[i].value / total) * 2 * math.pi;
      if (angle >= acc && angle < acc + sweep) {
        _select_(i);
        return;
      }
      acc += sweep;
    }
  }

  @override
  Widget build(BuildContext context) {
    final entries = widget.data.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    final total = entries.fold(0.0, (s, e) => s + e.value);
    final sel = _selected >= 0 && _selected < entries.length ? entries[_selected] : null;

    return Column(
      children: [
        SizedBox(
          height: widget.size,
          width: widget.size,
          child: GestureDetector(
            onTapDown: (d) => _handleTap(d.localPosition),
            child: Stack(
              alignment: Alignment.center,
              children: [
                AnimatedBuilder(
                  animation: Listenable.merge([_enter, _select]),
                  builder: (context, _) => CustomPaint(
                    size: Size.square(widget.size),
                    painter: _DonutPainter(
                      values: entries.map((e) => e.value).toList(),
                      progress: Curves.easeOutCubic.transform(_enter.value),
                      selected: _selected,
                      selectProgress: Curves.easeOutBack.transform(_select.value.clamp(0.0, 1.0)),
                      trackColor: context.isDark ? Colors.white.withOpacity(0.04) : Colors.black.withOpacity(0.03),
                    ),
                  ),
                ),
                Padding(
                  padding: EdgeInsets.symmetric(horizontal: widget.size * 0.22),
                  child: AnimatedSwitcher(
                    duration: AppDuration.fast,
                    child: Column(
                      key: ValueKey(_selected),
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        // The selected label must fit the actual centre of
                        // the ring, without a lone final letter on a new line.
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            sel?.key ?? widget.centerLabel,
                            key: const ValueKey('donut-center-label'),
                            textAlign: TextAlign.center,
                            maxLines: 1,
                            softWrap: false,
                            style: TextStyle(
                                fontSize: 11.5, fontWeight: FontWeight.w600, color: context.dim),
                          ),
                        ),
                        const SizedBox(height: 3),
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            widget.valueFormatter(sel?.value ?? total),
                            key: const ValueKey('donut-center-value'),
                            textAlign: TextAlign.center,
                            maxLines: 1,
                            softWrap: false,
                            style: const TextStyle(
                                fontSize: 17, fontWeight: FontWeight.w700, letterSpacing: -0.5),
                          ),
                        ),
                        if (sel != null && total > 0)
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                '${(sel.value / total * 100).toStringAsFixed(1)}%',
                                key: const ValueKey('donut-center-percent'),
                                maxLines: 1,
                                softWrap: false,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                  color: AppColors.chartAt(_selected),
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
          ),
        ),
        const SizedBox(height: 16),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          alignment: WrapAlignment.center,
          children: [
            for (int i = 0; i < entries.length; i++)
              GestureDetector(
                key: ValueKey('donut-legend-${entries[i].key}'),
                behavior: HitTestBehavior.opaque,
                onTap: () => _select_(i),
                child: AnimatedContainer(
                  duration: AppDuration.fast,
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: _selected == i
                        ? AppColors.chartAt(i).withOpacity(0.18)
                        : (context.isDark ? Colors.white.withOpacity(0.04) : Colors.black.withOpacity(0.03)),
                    borderRadius: BorderRadius.circular(30),
                    border: Border.all(
                      color: _selected == i ? AppColors.chartAt(i) : Colors.transparent,
                      width: 1.2,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(color: AppColors.chartAt(i), shape: BoxShape.circle),
                      ),
                      const SizedBox(width: 6),
                      // Let a long label use the available width of the
                      // wrap row first. Reserve the percentage at its normal
                      // size; scale down only the name when it still cannot fit.
                      Flexible(
                        fit: FlexFit.loose,
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerLeft,
                          child: Text(
                            entries[i].key,
                            key: ValueKey('donut-legend-label-${entries[i].key}'),
                            maxLines: 1,
                            softWrap: false,
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: _selected == i ? FontWeight.w700 : FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 5),
                      Text(
                        total > 0 ? '${(entries[i].value / total * 100).toStringAsFixed(0)}%' : '0%',
                        key: ValueKey('donut-legend-percent-${entries[i].key}'),
                        maxLines: 1,
                        softWrap: false,
                        style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: context.dim),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }
}

class _DonutPainter extends CustomPainter {
  final List<double> values;
  final double progress;
  final int selected;
  final double selectProgress;
  final Color trackColor;

  _DonutPainter({
    required this.values,
    required this.progress,
    required this.selected,
    required this.selectProgress,
    required this.trackColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final total = values.fold(0.0, (s, v) => s + v);
    if (total <= 0) return;

    final center = Offset(size.width / 2, size.height / 2);
    final outer = size.width / 2;
    final thickness = outer * 0.26;
    final baseRadius = outer - thickness / 2 - 6;

    canvas.drawCircle(
      center,
      baseRadius,
      Paint()
        ..color = trackColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = thickness,
    );

    // Зазор между секторами постоянный в радианах и одинаковый для всех:
    // ровные промежутки читаются как единое кольцо, а разнобой сразу бросается
    // в глаза. Концы дуг прямые (butt) — скруглённые выступали за край дуги на
    // половину её толщины и съедали зазор тем сильнее, чем толще кольцо.
    const gap = 0.045;
    const minSweep = 0.02; // чтобы доля в полпроцента не исчезла совсем
    double start = -math.pi / 2;

    for (int i = 0; i < values.length; i++) {
      final full = (values[i] / total) * 2 * math.pi;
      if (full <= 0) continue;

      final isSel = i == selected;
      final radius = baseRadius + (isSel ? 5 * selectProgress : 0);
      final width = thickness + (isSel ? 6 * selectProgress : 0);
      final color = AppColors.chartAt(i);

      final from = start + gap / 2;
      final sweep = math.max(full - gap, minSweep) * progress;

      if (sweep > 0) {
        // Заливка — линейный градиент по всему кольцу, а не sweep-градиент по
        // сектору: у sweep-градиента отсчёт идёт от трёх часов, и на длинной
        // дуге он давал резкий стык там, где проходил через ноль.
        final shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [AppGradient.lighten(color, 0.12), color],
        ).createShader(Rect.fromCircle(center: center, radius: radius + width / 2));

        if (isSel) {
          canvas.drawArc(
            Rect.fromCircle(center: center, radius: radius),
            from,
            sweep,
            false,
            Paint()
              ..color = color.withOpacity(0.5)
              ..style = PaintingStyle.stroke
              ..strokeWidth = width
              ..maskFilter = const ui.MaskFilter.blur(ui.BlurStyle.normal, 10),
          );
        }

        canvas.drawArc(
          Rect.fromCircle(center: center, radius: radius),
          from,
          sweep,
          false,
          Paint()
            ..shader = shader
            ..style = PaintingStyle.stroke
            ..strokeWidth = width,
        );
      }

      start += full;
    }
  }

  @override
  bool shouldRepaint(covariant _DonutPainter old) =>
      old.progress != progress ||
      old.selected != selected ||
      old.selectProgress != selectProgress ||
      old.values.length != values.length;
}

// =============================================================================
// СТОЛБЧАТАЯ ДИАГРАММА
// =============================================================================

/// Столбцы, вырастающие снизу вверх при появлении. Тап по столбцу
/// подсвечивает его и показывает точное значение над ним.
class BarsChart extends StatefulWidget {
  final List<double> values;
  final List<String> labels;
  final Color color;
  final double height;
  final String Function(double) valueFormatter;

  const BarsChart({
    super.key,
    required this.values,
    required this.labels,
    required this.color,
    required this.valueFormatter,
    this.height = 190,
  });

  @override
  State<BarsChart> createState() => _BarsChartState();
}

class _BarsChartState extends State<BarsChart> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: AppDuration.chart)..forward();
  int _selected = -1;

  @override
  void didUpdateWidget(covariant BarsChart old) {
    super.didUpdateWidget(old);
    if (old.values.length != widget.values.length) _c.forward(from: 0);
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.values.isEmpty) {
      return SizedBox(
        height: widget.height,
        child: Center(child: Text('Нет данных за период', style: TextStyle(fontSize: 12, color: context.dim))),
      );
    }

    final maxV = widget.values.reduce(math.max);

    return LayoutBuilder(
      builder: (context, constraints) {
        // The selected value is measured and rendered above the whole chart.
        // Its width therefore follows the amount, not the selected bar.
        // "12 345 ₽", so Flutter clipped the end of the amount.  Keep a
        const minBarSlot = 54.0;
        final needed = widget.values.length * minBarSlot;
        final width = math.max(constraints.maxWidth, needed).toDouble();
        final selectedText =
            _selected >= 0 ? widget.valueFormatter(widget.values[_selected]) : '';
        final selectedStyle = TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          color: widget.color,
        );
        final textPainter = TextPainter(
          text: TextSpan(text: selectedText, style: selectedStyle),
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
          maxLines: 1,
        )..layout();
        final tooltipWidth = math.min(width, textPainter.width + 20).toDouble();
        final slotWidth = width / widget.values.length;
        final tooltipLeft = (_selected < 0
            ? 0.0
            : (_selected * slotWidth + slotWidth / 2 - tooltipWidth / 2)
                .clamp(0.0, math.max(0.0, width - tooltipWidth)))
            .toDouble();
        final content = SizedBox(
          height: widget.height,
          width: width,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned(
                left: 0,
                right: 0,
                top: 27,
                bottom: 0,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    for (int i = 0; i < widget.values.length; i++)
                      Expanded(
                        child: _Bar(
                          value: widget.values[i],
                          maxValue: maxV <= 0 ? 1 : maxV,
                          label: i < widget.labels.length ? widget.labels[i] : '',
                          color: widget.color,
                          animation: _c,
                          delay: i / (widget.values.length * 1.6),
                          selected: _selected == i,
                          onTap: () {
                            HapticFeedback.selectionClick();
                            setState(() => _selected = _selected == i ? -1 : i);
                          },
                        ),
                      ),
                  ],
                ),
              ),
              if (_selected >= 0)
                Positioned(
                  left: tooltipLeft,
                  top: 0,
                  width: tooltipWidth,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: widget.color.withOpacity(0.16),
                      borderRadius: BorderRadius.circular(7),
                    ),
                    child: Text(
                      selectedText,
                      maxLines: 1,
                      softWrap: false,
                      textAlign: TextAlign.center,
                      style: selectedStyle,
                    ),
                  ),
                ),
            ],
          ),
        );

        if (needed <= constraints.maxWidth) return content;
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          reverse: true, // открываемся сразу на самых свежих месяцах
          physics: const BouncingScrollPhysics(),
          child: content,
        );
      },
    );
  }
}

class _Bar extends StatelessWidget {
  final double value;
  final double maxValue;
  final String label;
  final Color color;
  final Animation<double> animation;
  final double delay;
  final bool selected;
  final VoidCallback onTap;

  const _Bar({
    required this.value,
    required this.maxValue,
    required this.label,
    required this.color,
    required this.animation,
    required this.delay,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: AnimatedBuilder(
        animation: animation,
        builder: (context, _) {
          // Каждый столбец стартует чуть позже предыдущего — получается
          // «волна» роста слева направо.
          final raw = ((animation.value - delay) / (1 - delay)).clamp(0.0, 1.0);
          final t = Curves.easeOutCubic.transform(raw);
          final ratio = (value / maxValue).clamp(0.0, 1.0) * t;

          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: 5),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                Expanded(
                  child: FractionallySizedBox(
                    heightFactor: ratio < 0.02 ? 0.02 : ratio,
                    alignment: Alignment.bottomCenter,
                    child: AnimatedContainer(
                      duration: AppDuration.fast,
                      decoration: BoxDecoration(
                        borderRadius: const BorderRadius.vertical(
                          top: Radius.circular(8),
                          bottom: Radius.circular(3),
                        ),
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: selected
                              ? [AppGradient.lighten(color, 0.14), color]
                              : [color.withOpacity(0.85), color.withOpacity(0.32)],
                        ),
                        boxShadow: selected
                            ? [BoxShadow(color: color.withOpacity(0.45), blurRadius: 14, offset: const Offset(0, 4))]
                            : null,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 7),
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                    color: selected ? color : context.dim,
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

// =============================================================================
// КОЛЬЦО ПРОГРЕССА
// =============================================================================

/// Кольцо выполнения — используется в планах покупок: сколько уже куплено
/// из запланированного.
class ProgressRing extends StatelessWidget {
  final double progress; // 0..1
  final double size;
  final double thickness;
  final Color color;
  final Widget? child;

  const ProgressRing({
    super.key,
    required this.progress,
    required this.color,
    this.size = 54,
    this.thickness = 5,
    this.child,
  });

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(end: progress.clamp(0.0, 1.0)),
      duration: AppDuration.slow,
      curve: Curves.easeOutCubic,
      builder: (context, v, _) => SizedBox(
        width: size,
        height: size,
        child: CustomPaint(
          painter: _RingPainter(
            progress: v,
            color: color,
            thickness: thickness,
            track: context.isDark ? Colors.white.withOpacity(0.08) : Colors.black.withOpacity(0.06),
          ),
          child: Center(child: child),
        ),
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  final double progress;
  final Color color;
  final double thickness;
  final Color track;

  _RingPainter({required this.progress, required this.color, required this.thickness, required this.track});

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = size.width / 2 - thickness / 2;

    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..color = track
        ..style = PaintingStyle.stroke
        ..strokeWidth = thickness,
    );

    if (progress <= 0) return;
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius),
      -math.pi / 2,
      2 * math.pi * progress,
      false,
      Paint()
        ..shader = LinearGradient(
          colors: [color, AppGradient.lighten(color, 0.18)],
        ).createShader(Rect.fromCircle(center: center, radius: radius))
        ..style = PaintingStyle.stroke
        ..strokeWidth = thickness
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(covariant _RingPainter old) => old.progress != progress || old.color != color;
}

/// Горизонтальная полоса-индикатор доли (вес бумаги в портфеле, прогресс плана).
class MiniProgressBar extends StatelessWidget {
  final double value; // 0..1
  final Color color;
  final double height;

  const MiniProgressBar({super.key, required this.value, required this.color, this.height = 5});

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(height),
      child: Stack(
        children: [
          Container(
            height: height,
            color: context.isDark ? Colors.white.withOpacity(0.07) : Colors.black.withOpacity(0.05),
          ),
          TweenAnimationBuilder<double>(
            tween: Tween<double>(end: value.clamp(0.0, 1.0)),
            duration: AppDuration.slow,
            curve: Curves.easeOutCubic,
            builder: (context, v, _) => FractionallySizedBox(
              widthFactor: v,
              child: Container(
                height: height,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(height),
                  gradient: LinearGradient(colors: [color.withOpacity(0.6), color]),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// =============================================================================
// МИНИ-ГРАФИК
// =============================================================================

/// Маленькая линия цены без осей и касаний — для строки бумаги в списке.
/// Цвет — рост или падение за весь показанный отрезок.
class MiniSparkline extends StatelessWidget {
  final List<double> values;
  final double width;
  final double height;

  /// Рисовать ли заливку под линией и насколько бледно всё целиком. Для
  /// варианта «фоном» линия должна быть едва заметной.
  final bool fill;
  final double opacity;

  const MiniSparkline({
    super.key,
    required this.values,
    this.width = 54,
    this.height = 22,
    this.fill = false,
    this.opacity = 1,
  });

  @override
  Widget build(BuildContext context) {
    if (values.length < 2) return SizedBox(width: width, height: height);
    final color = AppColors.pnl(values.last - values.first);
    return SizedBox(
      width: width,
      height: height,
      child: CustomPaint(
        painter: _MiniSparkPainter(values: values, color: color, fill: fill, opacity: opacity),
      ),
    );
  }
}

class _MiniSparkPainter extends CustomPainter {
  final List<double> values;
  final Color color;
  final bool fill;
  final double opacity;

  _MiniSparkPainter({
    required this.values,
    required this.color,
    required this.fill,
    required this.opacity,
  });

  @override
  void paint(Canvas canvas, Size size) {
    var lo = values.first;
    var hi = values.first;
    for (final v in values) {
      if (v < lo) lo = v;
      if (v > hi) hi = v;
    }
    final span = hi - lo;
    // Ровная цена — линия посередине, а не прилипшая к краю.
    double y(double v) => span <= 0
        ? size.height / 2
        : size.height - 2 - (v - lo) / span * (size.height - 4);
    final step = size.width / (values.length - 1);
    final path = Path()..moveTo(0, y(values.first));
    for (int i = 1; i < values.length; i++) {
      path.lineTo(i * step, y(values[i]));
    }
    if (fill) {
      final area = Path.from(path)
        ..lineTo(size.width, size.height)
        ..lineTo(0, size.height)
        ..close();
      canvas.drawPath(area, Paint()..color = color.withOpacity(0.14 * opacity));
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = color.withOpacity(opacity)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..strokeJoin = StrokeJoin.round
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(_MiniSparkPainter old) =>
      !identical(old.values, values) || old.color != color || old.fill != fill || old.opacity != opacity;
}

/// Линия для [MultiLineChart].
class ChartSeries {
  final String label;
  final List<double> values;
  final Color color;
  final bool dashed;
  const ChartSeries({required this.label, required this.values, required this.color, this.dashed = false});
}

/// Несколько линий на одном графике с подсказкой «Г1»: ведёте пальцем —
/// вертикальная линия, точки на линиях и плашка с датой и суммами внутри
/// графика. Справа оставлен запас, чтобы последняя точка (например, срок
/// цели) была внутри и палец до неё дотягивался.
class MultiLineChart extends StatefulWidget {
  final List<ChartSeries> series;
  final String Function(int index) dateOf;
  final String Function(double value) format;
  final double height;

  /// Горизонтальная пунктирная линия-цель и её подпись справа.
  final double? target;
  final String? targetLabel;
  final Color targetColor;

  /// Подписи под графиком слева и справа.
  final String? startLabel;
  final String? endLabel;

  const MultiLineChart({
    super.key,
    required this.series,
    required this.dateOf,
    required this.format,
    this.height = 180,
    this.target,
    this.targetLabel,
    this.targetColor = AppColors.gold,
    this.startLabel,
    this.endLabel,
  });

  @override
  State<MultiLineChart> createState() => _MultiLineChartState();
}

class _MultiLineChartState extends State<MultiLineChart> {
  int? _i;
  static const _left = 6.0, _top = 10.0, _bottom = 22.0;

  /// Запас справа нужен только под подпись цели — без неё график во всю
  /// ширину, как одиночный.
  double get _right => widget.target != null && widget.targetLabel != null ? 54.0 : 6.0;

  int get _n => widget.series.fold(0, (a, s) => math.max(a, s.values.length));

  void _at(double dx, double width) {
    final n = _n;
    if (n < 2) return;
    final w = width - _left - _right;
    final i = ((dx - _left) / w * (n - 1)).round().clamp(0, n - 1);
    if (i != _i) {
      HapticFeedback.selectionClick();
      setState(() => _i = i);
    }
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, c) {
      final width = c.maxWidth;
      final n = _n;
      double lo = double.infinity, hi = -double.infinity;
      for (final s in widget.series) {
        for (final v in s.values) {
          lo = math.min(lo, v);
          hi = math.max(hi, v);
        }
      }
      if (widget.target != null) {
        lo = math.min(lo, widget.target!);
        hi = math.max(hi, widget.target!);
      }
      if (!lo.isFinite) {
        lo = 0;
        hi = 1;
      }
      if (hi - lo < 1) hi = lo + 1;
      final pad = (hi - lo) * 0.06;
      lo -= pad;
      hi += pad;
      final plotW = width - _left - _right;
      final plotH = widget.height - _top - _bottom;
      double x(int i) => _left + (n <= 1 ? 0 : i / (n - 1) * plotW);
      double y(double v) => _top + (1 - (v - lo) / (hi - lo)) * plotH;

      final i = _i;
      Widget? tip;
      if (i != null) {
        final rows = <Widget>[
          Text(widget.dateOf(i), style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: Colors.white)),
          for (final s in widget.series)
            if (i < s.values.length)
              Text('${s.label} ${widget.format(s.values[i])}',
                  style: TextStyle(fontSize: 11, height: 1.3, color: s.color)),
        ];
        const tipW = 156.0;
        final left = (x(i) - tipW / 2).clamp(0.0, math.max(0.0, width - tipW)).toDouble();
        tip = Positioned(
          left: left,
          top: 0,
          width: tipW,
          child: IgnorePointer(
            child: Container(
              padding: const EdgeInsets.fromLTRB(10, 7, 10, 7),
              decoration: BoxDecoration(
                color: const Color(0xF0222A44),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: const Color(0xFF2E3757)),
              ),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: rows),
            ),
          ),
        );
      }

      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (e) => _at(e.localPosition.dx, width),
        onHorizontalDragStart: (e) => _at(e.localPosition.dx, width),
        onHorizontalDragUpdate: (e) => _at(e.localPosition.dx, width),
        onHorizontalDragEnd: (_) => setState(() => _i = null),
        onTapUp: (_) => setState(() => _i = null),
        child: SizedBox(
          height: widget.height,
          width: width,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned.fill(
                child: CustomPaint(
                  painter: _MultiLinePainter(
                    series: widget.series,
                    x: x,
                    y: y,
                    cursor: i,
                    targetY: widget.target == null ? null : y(widget.target!),
                    targetColor: widget.targetColor,
                    endX: x(n - 1),
                    top: _top,
                    bottom: widget.height - _bottom,
                    grid: context.hairline,
                    dot: context.isDark ? const Color(0xFF141A2E) : Colors.white,
                  ),
                ),
              ),
              if (widget.target != null && widget.targetLabel != null)
                Positioned(
                  right: 0,
                  top: y(widget.target!) - 8,
                  child: Text(widget.targetLabel!,
                      style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600, color: widget.targetColor)),
                ),
              if (widget.startLabel != null)
                Positioned(
                  left: _left,
                  bottom: 2,
                  child: Text(widget.startLabel!, style: TextStyle(fontSize: 10.5, color: context.dim)),
                ),
              if (widget.endLabel != null)
                Positioned(
                  left: math.min(x(n - 1) - 40, width - 80),
                  width: 80,
                  bottom: 2,
                  child: Text(widget.endLabel!,
                      textAlign: _right > 10 ? TextAlign.center : TextAlign.right,
                      style: TextStyle(fontSize: 10.5, color: context.dim)),
                ),
              if (tip != null) tip,
            ],
          ),
        ),
      );
    });
  }
}

class _MultiLinePainter extends CustomPainter {
  final List<ChartSeries> series;
  final double Function(int) x;
  final double Function(double) y;
  final int? cursor;
  final double? targetY;
  final Color targetColor;
  final double endX, top, bottom;
  final Color grid, dot;

  _MultiLinePainter({
    required this.series,
    required this.x,
    required this.y,
    required this.cursor,
    required this.targetY,
    required this.targetColor,
    required this.endX,
    required this.top,
    required this.bottom,
    required this.grid,
    required this.dot,
  });

  void _dashed(Canvas canvas, Path path, Paint paint, {double on = 5, double off = 4}) {
    for (final m in path.computeMetrics()) {
      double d = 0;
      while (d < m.length) {
        canvas.drawPath(m.extractPath(d, math.min(d + on, m.length)), paint);
        d += on + off;
      }
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    // Срок — пунктир по вертикали в конце линий.
    _dashed(canvas, Path()..moveTo(endX, top)..lineTo(endX, bottom), Paint()
      ..color = grid
      ..strokeWidth = 1, on: 2, off: 3);
    if (targetY != null) {
      _dashed(canvas, Path()..moveTo(0, targetY!)..lineTo(size.width - 50, targetY!), Paint()
        ..color = targetColor.withOpacity(0.7)
        ..strokeWidth = 1.2, on: 4, off: 4);
    }
    for (final s in series.reversed) {
      if (s.values.length < 2) continue;
      final pts = [for (int i = 0; i < s.values.length; i++) Offset(x(i), y(s.values[i]))];
      final path = _monotonePath(pts);
      final paint = Paint()
        ..color = s.color
        ..style = PaintingStyle.stroke
        ..strokeWidth = s.dashed ? 2 : 2.4
        ..strokeCap = StrokeCap.round;
      if (s.dashed) {
        _dashed(canvas, path, paint);
      } else {
        canvas.drawPath(path, paint);
      }
    }
    final i = cursor;
    if (i != null) {
      canvas.drawLine(Offset(x(i), top - 4), Offset(x(i), bottom),
          Paint()
            ..color = Colors.white.withOpacity(0.45)
            ..strokeWidth = 1);
      for (final s in series) {
        if (i >= s.values.length) continue;
        final o = Offset(x(i), y(s.values[i]));
        canvas.drawCircle(o, 5.5, Paint()..color = dot);
        canvas.drawCircle(o, 4, Paint()..color = s.color);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _MultiLinePainter old) => true;
}

/// Вертикальный жест графика: забирает движение пальца, только пока на
/// графике идёт замер (удержание или два пальца). Иначе уступает прокрутке
/// страницы — листать страницу через график по-прежнему можно.
class _ChartVerticalLock extends OneSequenceGestureRecognizer {
  bool Function() active;
  GestureDragUpdateCallback? onUpdate;
  _ChartVerticalLock(this.active);

  Offset? _start;
  bool _accepted = false;

  @override
  void addAllowedPointer(PointerDownEvent event) {
    startTrackingPointer(event.pointer, event.transform);
    _start ??= event.position;
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event is PointerMoveEvent && !_accepted && _start != null) {
      // Порог меньше, чем у прокрутки страницы, — график решает первым.
      if (active() && (event.position.dy - _start!.dy).abs() > 8) {
        _accepted = true;
        resolve(GestureDisposition.accepted);
      }
    }
    if (event is PointerUpEvent || event is PointerCancelEvent) {
      stopTrackingPointer(event.pointer);
    }
  }

  @override
  void didStopTrackingLastPointer(int pointer) {
    if (!_accepted) resolve(GestureDisposition.rejected);
    _accepted = false;
    _start = null;
  }

  @override
  String get debugDescription => 'chart vertical lock';
}
