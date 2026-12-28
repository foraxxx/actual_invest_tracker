import 'package:flutter/material.dart';
import 'tokens.dart';

/// The ordinary TextField/DropdownButtonFormField lays out a decoration to
/// its natural height even under a taller tight constraint. These paired
/// variants expand the InputDecorator itself, not just its outer box. Keep
/// input behavior single-line and use the exact same theme, value and focus.
class MatchedTextField extends StatefulWidget {
  final TextEditingController controller;
  final String label;
  final bool number;
  final ValueChanged<String>? onChanged;

  const MatchedTextField({
    super.key,
    required this.controller,
    required this.label,
    this.number = false,
    this.onChanged,
  });

  @override
  State<MatchedTextField> createState() => _MatchedTextFieldState();
}

class _MatchedTextFieldState extends State<MatchedTextField> {
  final _focus = FocusNode();

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
        builder: (context, box) => ListenableBuilder(
          listenable: Listenable.merge([_focus, widget.controller]),
          builder: (context, _) => GestureDetector(
            behavior: HitTestBehavior.translucent,
            onTap: _focus.requestFocus,
            child: InputDecorator(
              expands: box.hasBoundedHeight && box.hasTightHeight,
              isFocused: _focus.hasFocus,
              isEmpty: widget.controller.text.isEmpty,
              textAlignVertical: TextAlignVertical.center,
              decoration: InputDecoration(labelText: widget.label),
              child: TextField(
                controller: widget.controller,
                focusNode: _focus,
                maxLines: 1,
                onChanged: widget.onChanged,
                style:
                    const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                keyboardType: widget.number
                    ? const TextInputType.numberWithOptions(decimal: true)
                    : TextInputType.text,
                textCapitalization: TextCapitalization.sentences,
                decoration: null,
              ),
            ),
          ),
        ),
      );
}

class MatchedDropdown<T> extends StatefulWidget {
  final T? value;
  final String label;
  final List<DropdownMenuItem<T>> items;
  final ValueChanged<T?> onChanged;

  const MatchedDropdown({
    super.key,
    required this.value,
    required this.label,
    required this.items,
    required this.onChanged,
  });

  @override
  State<MatchedDropdown<T>> createState() => _MatchedDropdownState<T>();
}

class _MatchedDropdownState<T> extends State<MatchedDropdown<T>> {
  final _focus = FocusNode();

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
        builder: (context, box) => ListenableBuilder(
          listenable: _focus,
          builder: (context, _) => InputDecorator(
            expands: box.hasBoundedHeight && box.hasTightHeight,
            isFocused: _focus.hasFocus,
            isEmpty: widget.value == null,
            textAlignVertical: TextAlignVertical.center,
            decoration: InputDecoration(labelText: widget.label),
            child: DropdownButtonHideUnderline(
              child: DropdownButton<T>(
                focusNode: _focus,
                value: widget.value,
                isExpanded: true,
                isDense: true,
                borderRadius: AppRadius.all(AppRadius.sm),
                dropdownColor:
                    context.isDark ? AppColors.darkSurfaceHigh : Colors.white,
                style: const TextStyle(
                    fontSize: 14.5, fontWeight: FontWeight.w600),
                icon: Icon(Icons.expand_more_rounded, color: context.dim),
                items: widget.items,
                onChanged: widget.onChanged,
              ),
            ),
          ),
        ),
      );
}
