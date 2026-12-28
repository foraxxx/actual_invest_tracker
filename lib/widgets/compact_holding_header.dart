import 'dart:math' as math;
import 'package:flutter/material.dart';

/// Общая шапка всех групп бумаг. На обычной ширине типографика
/// штатная, без принудительного уменьшения; узкая ширина адаптируется.
class CompactHoldingHeader extends StatelessWidget {
  final String title;
  final Widget icon;
  final Widget subtitle;
  final Widget amount;
  final Widget? trailing;

  const CompactHoldingHeader({
    super.key,
    required this.title,
    required this.icon,
    required this.subtitle,
    required this.amount,
    this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    final scaler = MediaQuery.textScalerOf(context);
    Widget fit(Widget child, {Alignment alignment = Alignment.centerLeft}) =>
        FittedBox(fit: BoxFit.scaleDown, alignment: alignment, child: child);

    final name = Text(title, maxLines: 1, softWrap: false,
        style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700));
    final arrowWidth = trailing == null ? 0.0 : 24.0;
    return LayoutBuilder(builder: (context, box) {
      final width = box.maxWidth;
      final normal = width >= 260 && scaler.scale(15) <= 19.5;
      final texts = normal
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                name,
                const SizedBox(height: 1),
                subtitle,
              ],
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(height: scaler.scale(15) * 1.2, child: fit(name)),
                const SizedBox(height: 1),
                SizedBox(height: scaler.scale(11.5) * 1.2, child: fit(subtitle)),
              ],
            );
      // At normal phone widths the amount has its original font and hugs
      // the arrow. Limit its width only to protect the title on narrow cards.
      // An exceptionally narrow card uses a second amount line instead.
      if (width < 175) {
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(children: [
              icon,
              const SizedBox(width: 8),
              Expanded(child: texts),
            ]),
            const SizedBox(height: 4),
            Row(mainAxisAlignment: MainAxisAlignment.end, children: [
              Expanded(child: fit(amount, alignment: Alignment.centerRight)),
              if (trailing != null) ...[const SizedBox(width: 2), trailing!],
            ]),
          ],
        );
      }
      final amountLimit = math.max(0.0, (width - 32 - 10 - 8 - arrowWidth) * 0.55);
      return Row(children: [
        icon,
        const SizedBox(width: 10),
        Expanded(child: texts),
        const SizedBox(width: 8),
        ConstrainedBox(
          constraints: BoxConstraints(maxWidth: amountLimit),
          child: fit(amount, alignment: Alignment.centerRight),
        ),
        if (trailing != null) ...[const SizedBox(width: 2), trailing!],
      ]);
    });
  }
}
