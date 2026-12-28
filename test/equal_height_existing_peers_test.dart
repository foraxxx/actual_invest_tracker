import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:invest_tracker/design/app_theme.dart';
import 'package:invest_tracker/design/fields.dart';
import 'package:invest_tracker/design/equal_height_row.dart';

Finder outline(Finder field) => find
    .descendant(
        of: field,
        matching: find.byWidgetPredicate(
            (w) => w.runtimeType.toString() == '_BorderContainer'))
    .first;
Widget frame(Widget child, double w, double scale) => MaterialApp(
    theme: AppTheme.build(Colors.blue, Brightness.dark),
    home: Scaffold(
        body: Center(
            child: MediaQuery(
                data: MediaQueryData(textScaler: TextScaler.linear(scale)),
                child: SizedBox(width: w - 40, child: child)))));
void main() {
  testWidgets(
      'existing same-type fields already match, including focus (no redesign)',
      (t) async {
    final a = TextEditingController(text: '1'), b = TextEditingController();
    for (final w in [360.0, 390.0]) {
      for (final scale in [1.0, 1.5, 2.0]) {
        await t.pumpWidget(frame(
            Row(children: [
              Expanded(
                  child: AppTextField(
                      key: const ValueKey('a'),
                      controller: a,
                      label: 'Количество, шт',
                      number: true)),
              const SizedBox(width: 10),
              Expanded(
                  child: AppTextField(
                      key: const ValueKey('b'),
                      controller: b,
                      label: 'Сумма всех бумаг',
                      number: true))
            ]),
            w,
            scale));
        await t.pumpAndSettle();
        final fa = outline(find.byKey(const ValueKey('a'))),
            fb = outline(find.byKey(const ValueKey('b')));
        expect(t.getSize(fa).height, t.getSize(fb).height);
        await t.tap(find.byType(TextField).last);
        await t.pumpAndSettle();
        expect(t.getSize(fa).height, t.getSize(fb).height);
        expect(t.takeException(), isNull);
      }
    }
    await t.pumpWidget(const SizedBox.shrink());
    a.dispose();
    b.dispose();
  });
  testWidgets('matched outlined buttons painted surfaces', (t) async {
    for (final w in [360.0, 390.0]) {
      for (final scale in [1.0, 1.5, 2.0]) {
        await t.pumpWidget(frame(
            EqualHeightRow(children: [
              OutlinedButton.icon(
                  key: const ValueKey('a'),
                  onPressed: () {},
                  icon: const Icon(Icons.edit_outlined, size: 18),
                  label: const Text('Изменить')),
              OutlinedButton.icon(
                  key: const ValueKey('b'),
                  onPressed: () {},
                  icon: const Icon(Icons.delete_outline_rounded, size: 18),
                  label: const Text('Удалить')),
            ]),
            w,
            scale));
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
        final a = find
            .descendant(
                of: find.byKey(const ValueKey('a')),
                matching: find.byType(Material))
            .first;
        final b = find
            .descendant(
                of: find.byKey(const ValueKey('b')),
                matching: find.byType(Material))
            .first;
        expect(t.getSize(a).height, t.getSize(b).height);
      }
    }
  });
}
