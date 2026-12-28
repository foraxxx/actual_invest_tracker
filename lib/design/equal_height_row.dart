import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Side-by-side peers, sized to the tallest at their actual allocated widths.
/// Unlike IntrinsicHeight, this also accommodates fields and cards containing
/// LayoutBuilder (which cannot report intrinsic dimensions). No fixed height:
/// text scaling, wrapping, selection and live value changes all trigger layout.
///
/// For bounded-width, horizontal rows inside normal vertical layouts. Widths
/// default to equal; intentionally asymmetric form fields can retain flexes.
class EqualHeightRow extends MultiChildRenderObjectWidget {
  final double gap;
  final List<int>? flexes;

  const EqualHeightRow({
    super.key,
    required super.children,
    this.gap = 8,
    this.flexes,
  })  : assert(gap >= 0),
        assert(flexes == null || flexes.length == children.length);

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderEqualHeightRow(
        gap,
        flexes,
        Directionality.of(context),
      );

  @override
  void updateRenderObject(
      BuildContext context, covariant RenderBox renderObject) {
    (renderObject as _RenderEqualHeightRow)
      ..gap = gap
      ..flexes = flexes
      ..textDirection = Directionality.of(context);
  }
}

class _EqualHeightParentData extends ContainerBoxParentData<RenderBox> {}

class _RenderEqualHeightRow extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _EqualHeightParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _EqualHeightParentData> {
  _RenderEqualHeightRow(this._gap, this._flexes, this._textDirection);

  double _gap;
  List<int>? _flexes;
  TextDirection _textDirection;

  set gap(double value) {
    if (_gap == value) return;
    _gap = value;
    markNeedsLayout();
  }

  set flexes(List<int>? value) {
    if (listEquals(_flexes, value)) return;
    _flexes = value;
    markNeedsLayout();
  }

  set textDirection(TextDirection value) {
    if (_textDirection == value) return;
    _textDirection = value;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _EqualHeightParentData) {
      child.parentData = _EqualHeightParentData();
    }
  }

  @override
  void performLayout() {
    assert(
        constraints.hasBoundedWidth, 'EqualHeightRow needs a bounded width.');
    final width = constraints.maxWidth;
    if (childCount == 0) {
      size = constraints.constrain(Size(width, 0));
      return;
    }

    final weights = _flexes ?? List<int>.filled(childCount, 1);
    assert(weights.length == childCount && weights.every((f) => f > 0));
    final weightSum = weights.fold(0, (a, b) => a + b);
    final gap =
        childCount == 1 ? 0.0 : math.min(_gap, width / (childCount - 1));
    final available = width - gap * (childCount - 1);
    final widths = [
      for (final weight in weights) available * weight / weightSum
    ];

    // First determine the required natural height under real width constraints.
    double tallest = 0;
    var child = firstChild;
    var index = 0;
    while (child != null) {
      child.layout(
          BoxConstraints(
            minWidth: widths[index],
            maxWidth: widths[index],
            maxHeight: constraints.maxHeight,
          ),
          parentUsesSize: true);
      tallest = math.max(tallest, child.size.height);
      child = childAfter(child);
      index++;
    }

    // Stretch just the shorter children, retaining their own layout/content.
    size = constraints.constrain(Size(width, tallest));
    double x = _textDirection == TextDirection.ltr ? 0 : width;
    child = firstChild;
    index = 0;
    while (child != null) {
      final w = widths[index];
      if (child.size.height != size.height) {
        child.layout(BoxConstraints.tight(Size(w, size.height)),
            parentUsesSize: true);
      }
      final data = child.parentData! as _EqualHeightParentData;
      if (_textDirection == TextDirection.ltr) {
        data.offset = Offset(x, 0);
        x += w + gap;
      } else {
        x -= w;
        data.offset = Offset(x, 0);
        x -= gap;
      }
      child = childAfter(child);
      index++;
    }
  }

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);
}
