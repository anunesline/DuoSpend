import 'package:flutter/material.dart';

import '../../../home/presentation/widgets/orbit_home_primitives.dart';
import 'shared_item_financial_fields.dart';

/// Presentation-only draft contract. It deliberately contains no repository
/// or financial persistence operation.
abstract interface class OrbitItemEditorDraft {
  String get id;
  String get title;
  String get subtitle;
  double get quantity;
  String get unit;
  double get unitPrice;
}

class OrbitItemEditorCallbacks {
  const OrbitItemEditorCallbacks({
    required this.onToggle,
    required this.onChanged,
    this.onScanBarcode,
  });

  final VoidCallback onToggle;
  final VoidCallback onChanged;
  final Future<void> Function(BuildContext context)? onScanBarcode;
}

class OrbitItemEditorCard extends StatelessWidget {
  const OrbitItemEditorCard({
    super.key,
    required this.draft,
    required this.mode,
    required this.expanded,
    required this.callbacks,
    required this.productFields,
    required this.classificationFields,
    required this.consumptionFields,
    required this.units,
    required this.onQuantityChanged,
    required this.onUnitChanged,
    required this.onUnitPriceChanged,
    this.unitPriceValidator,
    this.onUnitPriceSubmitted,
  });

  final OrbitItemEditorDraft draft;
  final ItemEditorMode mode;
  final bool expanded;
  final OrbitItemEditorCallbacks callbacks;
  final Widget productFields;
  final Widget classificationFields;
  final Widget consumptionFields;
  final List<String> units;
  final ValueChanged<double> onQuantityChanged;
  final ValueChanged<String> onUnitChanged;
  final ValueChanged<double> onUnitPriceChanged;
  final FormFieldValidator<String>? unitPriceValidator;
  final ValueChanged<String>? onUnitPriceSubmitted;

  @override
  Widget build(BuildContext context) {
    return OrbitHomeSurface(
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            button: true,
            expanded: expanded,
            child: InkWell(
              key: ValueKey('orbit-item-toggle-${draft.id}'),
              onTap: callbacks.onToggle,
              borderRadius: BorderRadius.circular(16),
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Row(
                  children: [
                    const Icon(Icons.shopping_bag_outlined),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(draft.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700)),
                          const SizedBox(height: 3),
                          Text(draft.subtitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: OrbitHomeTokens.muted, fontSize: 12)),
                        ],
                      ),
                    ),
                    Text('R\$ ${(draft.quantity * draft.unitPrice).toStringAsFixed(2).replaceAll('.', ',')}', style: const TextStyle(fontWeight: FontWeight.w700)),
                    const SizedBox(width: 8),
                    Icon(expanded ? Icons.expand_less : Icons.expand_more, color: OrbitHomeTokens.muted),
                  ],
                ),
              ),
            ),
          ),
          if (expanded) ...[
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  productFields,
                  const SizedBox(height: 16),
                  classificationFields,
                  const SizedBox(height: 16),
                  SharedItemFinancialFields(
                    mode: mode,
                    quantity: draft.quantity,
                    unit: draft.unit,
                    unitPrice: draft.unitPrice,
                    units: units,
                    onQuantityChanged: onQuantityChanged,
                    onUnitChanged: onUnitChanged,
                    onUnitPriceChanged: onUnitPriceChanged,
                    unitPriceValidator: unitPriceValidator,
                    onUnitPriceSubmitted: onUnitPriceSubmitted,
                  ),
                  const SizedBox(height: 16),
                  consumptionFields,
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}
