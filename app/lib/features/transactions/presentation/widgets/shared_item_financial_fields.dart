import 'package:flutter/material.dart';

enum ItemEditorMode { creation, editing }

/// Shared presentation for item quantity, unit, unit price and subtotal.
/// Persistence and financial policy remain owned by the caller.
class SharedItemFinancialFields extends StatelessWidget {
  const SharedItemFinancialFields({
    super.key,
    required this.mode,
    required this.quantity,
    required this.unit,
    required this.unitPrice,
    required this.units,
    required this.onQuantityChanged,
    required this.onUnitChanged,
    required this.onUnitPriceChanged,
    this.unitPriceValidator,
    this.onUnitPriceSubmitted,
  });

  final ItemEditorMode mode;
  final double quantity;
  final String unit;
  final double unitPrice;
  final List<String> units;
  final ValueChanged<double> onQuantityChanged;
  final ValueChanged<String> onUnitChanged;
  final ValueChanged<double> onUnitPriceChanged;
  final FormFieldValidator<String>? unitPriceValidator;
  final ValueChanged<String>? onUnitPriceSubmitted;

  bool get _editable => mode == ItemEditorMode.creation;

  String _quantityLabel(double value) {
    if (value == value.truncateToDouble()) return value.toInt().toString();
    return value
        .toStringAsFixed(3)
        .replaceFirst(RegExp(r'0+$'), '')
        .replaceAll('.', ',');
  }

  String _money(double value) =>
      'R\$ ${value.toStringAsFixed(2).replaceAll('.', ',')}';

  @override
  Widget build(BuildContext context) {
    final subtotal = quantity * unitPrice;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: TextFormField(
                key: const ValueKey('shared-item-quantity'),
                initialValue: _quantityLabel(quantity),
                readOnly: !_editable,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(
                  labelText: 'Quantidade',
                  filled: true,
                  fillColor: _editable ? Colors.transparent : const Color(0x141A1730),
                  border: const OutlineInputBorder(),
                  enabledBorder: const OutlineInputBorder(
                    borderSide: BorderSide(color: Color(0xFFB9B4C7)),
                  ),
                  focusedBorder: const OutlineInputBorder(
                    borderSide: BorderSide(color: Color(0xFF8B5CFF), width: 1.5),
                  ),
                  suffixIcon: _editable
                      ? Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              tooltip: 'Diminuir quantidade',
                              visualDensity: VisualDensity.compact,
                              icon: const Icon(Icons.remove),
                              onPressed: quantity > 1
                                  ? () => onQuantityChanged(quantity - 1)
                                  : null,
                            ),
                            IconButton(
                              tooltip: 'Aumentar quantidade',
                              visualDensity: VisualDensity.compact,
                              icon: const Icon(Icons.add),
                              onPressed: () => onQuantityChanged(quantity + 1),
                            ),
                          ],
                        )
                      : null,
                ),
                onChanged: _editable
                    ? (value) {
                        final parsed = double.tryParse(value.replaceAll(',', '.'));
                        if (parsed != null && parsed > 0) {
                          onQuantityChanged(parsed);
                        }
                      }
                    : null,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: DropdownButtonFormField<String>(
                key: ValueKey('shared-item-unit-$unit'),
                initialValue: units.contains(unit) ? unit : null,
          decoration: const InputDecoration(
                  labelText: 'Unidade',
                  border: OutlineInputBorder(),
                ),
                items: units
                    .map((value) => DropdownMenuItem(value: value, child: Text(value)))
                    .toList(),
                onChanged: _editable
                    ? (value) {
                        if (value != null) onUnitChanged(value);
                      }
                    : null,
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        TextFormField(
          key: const ValueKey('shared-item-unit-price'),
          // Keep a zero value visually empty so the first typed digit is
          // entered as the price instead of being appended to `0,00`.
          initialValue: unitPrice <= 0
              ? ''
              : unitPrice.toStringAsFixed(2).replaceAll('.', ','),
          readOnly: !_editable,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          validator: unitPriceValidator,
          onFieldSubmitted: onUnitPriceSubmitted,
          decoration: InputDecoration(
            labelText: 'Preço unitário',
            prefixText: 'R\$ ',
            filled: true,
            fillColor: _editable ? Colors.transparent : Color(0x141A1730),
            border: const OutlineInputBorder(),
            enabledBorder: const OutlineInputBorder(
              borderSide: BorderSide(color: Color(0xFFB9B4C7)),
            ),
            focusedBorder: const OutlineInputBorder(
              borderSide: BorderSide(color: Color(0xFF8B5CFF), width: 1.5),
            ),
          ),
          onChanged: _editable
              ? (value) {
                  final parsed = double.tryParse(value.replaceAll(',', '.'));
                  if (parsed != null && parsed >= 0) {
                    onUnitPriceChanged(parsed);
                  }
                }
              : null,
        ),
        const SizedBox(height: 12),
        Container(
          key: const ValueKey('shared-item-subtotal'),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            children: [
              const Icon(Icons.calculate_outlined),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Subtotal\n${_quantityLabel(quantity)} $unit × ${_money(unitPrice)}',
                  style: const TextStyle(height: 1.4),
                ),
              ),
              Text(_money(subtotal), style: const TextStyle(fontWeight: FontWeight.w700)),
            ],
          ),
        ),
      ],
    );
  }
}
