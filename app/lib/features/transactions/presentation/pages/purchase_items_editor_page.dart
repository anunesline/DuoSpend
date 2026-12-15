import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../auth/data/repositories/user_repository.dart';
import '../../../finances/domain/services/custom_category_taxonomy.dart';
import '../../../finances/presentation/widgets/custom_category_dialog.dart';
import '../../../home/presentation/widgets/orbit_home_primitives.dart';
import '../../../receipt_scanner/presentation/pages/product_barcode_scanner_page.dart';
import '../../../../shared/knowledge/taxonomy/duo_taxonomy.dart';
import '../../../../shared/knowledge/taxonomy/taxonomy_item.dart';
import '../../domain/purchase/models/item_consumption.dart';
import '../../domain/purchase/models/purchase_item_metadata_update.dart';
import '../../domain/purchase/models/purchase_item_model.dart';
import '../../domain/purchase/models/purchase_model.dart';
import '../widgets/orbit_item_editor_card.dart';
import '../widgets/shared_item_financial_fields.dart';

enum PurchaseItemsEditorResult { metadataSaved, openConsumption }

typedef PurchaseItemBarcodeScanner =
    Future<String?> Function(BuildContext context);

/// Maintains the catalog identity of the recorded items without changing any
/// amount, quantity, unit or consumption distribution.
class PurchaseItemsEditorPage extends StatefulWidget {
  const PurchaseItemsEditorPage({
    super.key,
    required this.purchase,
    required this.onSave,
    required this.members,
    required this.currentUserId,
    this.scanBarcode,
    this.scopeId,
  });

  final PurchaseModel purchase;
  final Future<void> Function(List<PurchaseItemMetadataUpdate> updates) onSave;
  final List<UserProfileSummary> members;
  final String? currentUserId;
  final PurchaseItemBarcodeScanner? scanBarcode;
  final String? scopeId;

  @override
  State<PurchaseItemsEditorPage> createState() =>
      _PurchaseItemsEditorPageState();
}

class _PurchaseItemsEditorPageState extends State<PurchaseItemsEditorPage> {
  late final List<_ItemDraft> _drafts = [
    for (final entry in widget.purchase.items.indexed)
      _ItemDraft.fromPurchase(entry.$2, index: entry.$1),
  ];
  bool _saving = false;
  String? _expandedItemId;
  List<TaxonomyItem> _categories = DuoTaxonomy.items;

  @override
  void initState() {
    super.initState();
    for (final draft in _drafts) {
      draft.addListener(_onDraftChanged);
    }
    _loadCategories();
  }

  Future<void> _loadCategories() async {
    final scopeId = widget.scopeId;
    if (scopeId == null || scopeId.isEmpty) return;
    try {
      final categories = await CustomCategoryTaxonomy.load(scopeId: scopeId);
      if (mounted) setState(() => _categories = categories);
    } catch (_) {}
  }

  Future<TaxonomyItem?> _createCategory(
    String? parentId,
    String? parentName,
  ) async {
    final scopeId = widget.scopeId;
    if (scopeId == null || scopeId.isEmpty) return null;
    final created = await showCustomCategoryDialog(
      context: context,
      scopeId: scopeId,
      parentId: parentId,
      parentName: parentName,
    );
    if (created == null || !mounted) return null;
    await _loadCategories();
    return _categories
        .expand((category) => [category, ...category.children])
        .firstWhere((item) => item.id == created.id);
  }

  void _onDraftChanged() {
    if (mounted) setState(() {});
  }

  bool get _hasChanges => _drafts.any((draft) => draft.hasChanges);

  Future<void> _save() async {
    final updates = [
      for (final draft in _drafts)
        if (draft.hasChanges) draft.toUpdate(),
    ];
    if (updates.isEmpty) {
      Navigator.pop(context);
      return;
    }
    if (_drafts.any((draft) => draft.name.text.trim().isEmpty)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Informe a descrição de todos os itens.')),
      );
      return;
    }
    setState(() => _saving = true);
    try {
      await widget.onSave(updates);
      if (!mounted) return;
      Navigator.pop(context, PurchaseItemsEditorResult.metadataSaved);
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(content: Text('Não foi possível salvar os itens: $error')),
        );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<bool> _confirmDiscard() async {
    if (!_hasChanges || _saving) return true;
    final discard = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Descartar alterações?'),
        content: const Text('As correções nos itens ainda não foram salvas.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Continuar editando'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Descartar'),
          ),
        ],
      ),
    );
    return discard ?? false;
  }

  void _toggleItem(String itemId) {
    setState(() {
      _expandedItemId = _expandedItemId == itemId ? null : itemId;
    });
  }

  @override
  void dispose() {
    for (final draft in _drafts) {
      draft.removeListener(_onDraftChanged);
      draft.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_hasChanges && !_saving,
    onPopInvokedWithResult: (didPop, _) async {
      if (didPop || !await _confirmDiscard() || !mounted) return;
      Navigator.of(this.context).pop();
    },
    child: Theme(
      data: Theme.of(context).copyWith(brightness: Brightness.dark),
      child: Scaffold(
        backgroundColor: OrbitHomeTokens.background,
        appBar: AppBar(
          title: const Text('Editar itens da compra'),
          backgroundColor: OrbitHomeTokens.background,
          foregroundColor: OrbitHomeTokens.text,
        ),
        body: SafeArea(
          child: ListView(
            key: const ValueKey('purchase-items-editor-scroll'),
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
            children: [
              const _RestrictionNotice(),
              const SizedBox(height: 14),
              for (final entry in _drafts.indexed) ...[
                _ItemEditorCard(
                  draft: entry.$2,
                  members: widget.members,
                  currentUserId: widget.currentUserId,
                  expanded: _expandedItemId == entry.$2.id,
                  onToggle: () => _toggleItem(entry.$2.id),
                  onChanged: _onDraftChanged,
                  categories: _categories,
                  onCreateCategory: _createCategory,
                  scanBarcode: widget.scanBarcode,
                ),
                if (entry.$1 != _drafts.length - 1) const SizedBox(height: 12),
              ],
            ],
          ),
        ),
        bottomNavigationBar: SafeArea(
          minimum: const EdgeInsets.fromLTRB(16, 8, 16, 16),
          child: FilledButton.icon(
            key: const ValueKey('save-purchase-item-metadata'),
            onPressed: _saving ? null : _save,
            icon: _saving
                ? const SizedBox(
                    height: 18,
                    width: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.save_outlined),
            label: Text(_saving ? 'Salvando...' : 'Salvar alterações'),
          ),
        ),
      ),
    ),
  );
}

class _RestrictionNotice extends StatelessWidget {
  const _RestrictionNotice();

  @override
  Widget build(BuildContext context) => OrbitHomeSurface(
    padding: const EdgeInsets.all(14),
    child: const Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Tooltip(
          message:
              'Quantidade, unidade e preço permanecem apenas para consulta neste editor.',
          child: Icon(Icons.info_outline, color: OrbitHomeTokens.purple),
        ),
        SizedBox(width: 10),
        Expanded(
          child: Text(
            'Você pode corrigir descrição, marca e código de barras. Quantidade, unidade, preço, inclusão e remoção exigem um ajuste financeiro rastreável e permanecem apenas para consulta.',
            style: TextStyle(color: OrbitHomeTokens.muted, height: 1.35),
          ),
        ),
      ],
    ),
  );
}

class _ItemEditorCard extends StatelessWidget {
  const _ItemEditorCard({
    required this.draft,
    required this.members,
    required this.currentUserId,
    required this.expanded,
    required this.onToggle,
    required this.onChanged,
    required this.categories,
    required this.onCreateCategory,
    this.scanBarcode,
  });

  final _ItemDraft draft;
  final List<UserProfileSummary> members;
  final String? currentUserId;
  final bool expanded;
  final VoidCallback onToggle;
  final VoidCallback onChanged;
  final List<TaxonomyItem> categories;
  final Future<TaxonomyItem?> Function(String?, String?) onCreateCategory;
  final PurchaseItemBarcodeScanner? scanBarcode;

  @override
  Widget build(BuildContext context) {
    return OrbitItemEditorCard(
      draft: draft,
      mode: ItemEditorMode.editing,
      expanded: expanded,
      callbacks: OrbitItemEditorCallbacks(
        onToggle: onToggle,
        onChanged: onChanged,
        onScanBarcode: (context) => _scanBarcode(context),
      ),
      productFields: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const _SectionTitle('Dados do produto'),
          const SizedBox(height: 10),
          TextField(
            key: ValueKey('purchase-item-name-${draft.id}'),
            controller: draft.name,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(labelText: 'Descrição'),
          ),
          const SizedBox(height: 10),
          TextField(
            key: ValueKey('purchase-item-brand-${draft.id}'),
            controller: draft.brand,
            textCapitalization: TextCapitalization.words,
            decoration: const InputDecoration(labelText: 'Marca'),
          ),
          const SizedBox(height: 10),
          TextField(
            key: ValueKey('purchase-item-barcode-${draft.id}'),
            controller: draft.barcode,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(
              labelText: 'Código de barras',
              suffixIcon: IconButton(
                key: ValueKey('purchase-item-scan-${draft.id}'),
                tooltip: 'Ler código de barras',
                icon: const Icon(Icons.barcode_reader),
                onPressed: () => _scanBarcode(context),
              ),
            ),
          ),
        ],
      ),
      classificationFields: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const _SectionTitle('Classificação'),
          const SizedBox(height: 8),
          DropdownButtonFormField<TaxonomyItem>(
            key: ValueKey('purchase-item-financial-category-${draft.id}'),
            value: _categoryFor(draft, categories),
            decoration: const InputDecoration(labelText: 'Tipo de gasto'),
            items: [
              const DropdownMenuItem<TaxonomyItem>(
                value: TaxonomyItem(
                  id: '__new_category__',
                  name: '+ Nova categoria',
                  icon: '＋',
                ),
                child: Text('+ Nova categoria'),
              ),
              ..._menuItems(categories),
            ],
            onChanged: (value) {
              if (value == null) return;
              if (value.id == '__new_category__') {
                onCreateCategory(null, null).then((created) {
                  if (created != null) {
                    draft.changeCategory(created);
                    onChanged();
                  }
                });
                return;
              }
              draft.changeCategory(value);
              onChanged();
            },
          ),
          const SizedBox(height: 10),
          DropdownButtonFormField<TaxonomyItem>(
            key: ValueKey('purchase-item-financial-subcategory-${draft.id}'),
            value: _subcategoryFor(draft, categories),
            decoration: const InputDecoration(labelText: 'Contexto da compra'),
            items: [
              const DropdownMenuItem<TaxonomyItem>(
                value: TaxonomyItem(
                  id: '__new_subcategory__',
                  name: '+ Nova subcategoria',
                  icon: '＋',
                ),
                child: Text('+ Nova subcategoria'),
              ),
              ..._menuItems(_categoryFor(draft, categories).children),
            ],
            onChanged: (value) {
              if (value == null) return;
              if (value.id == '__new_subcategory__') {
                final category = _categoryFor(draft, categories);
                onCreateCategory(category.id, category.name).then((created) {
                  if (created != null) {
                    draft.changeSubcategory(category, created);
                    onChanged();
                  }
                });
                return;
              }
              draft.changeSubcategory(_categoryFor(draft, categories), value);
              onChanged();
            },
          ),
          if (_subcategoryFor(draft, categories).children.isNotEmpty) ...[
            const SizedBox(height: 10),
            DropdownButtonFormField<TaxonomyItem>(
              key: ValueKey('purchase-item-product-category-${draft.id}'),
              value: _productCategoryFor(draft, categories),
              decoration: const InputDecoration(
                labelText: 'Categoria do produto',
              ),
              items: _menuItems(_subcategoryFor(draft, categories).children),
              onChanged: (value) {
                if (value == null) return;
                draft.changeProductCategory(
                  _subcategoryFor(draft, categories),
                  value,
                );
                onChanged();
              },
            ),
          ],
        ],
      ),
      consumptionFields: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const _SectionTitle('Consumido por'),
          const SizedBox(height: 8),
          _ConsumerEditor(
            draft: draft,
            members: members,
            currentUserId: currentUserId,
            onChanged: onChanged,
          ),
        ],
      ),
      units: const [
        'un',
        'kg',
        'g',
        'L',
        'ml',
        'lata',
        'garrafa',
        'pacote',
        'caixa',
        'frasco',
        'sachê',
        'bandeja',
        'pote',
        'rolo',
        'dúzia',
      ],
      onQuantityChanged: (_) {},
      onUnitChanged: (_) {},
      onUnitPriceChanged: (_) {},
    );
  }

  Future<void> _scanBarcode(BuildContext context) async {
    final value =
        await (scanBarcode?.call(context) ??
            Navigator.of(context).push<String>(
              MaterialPageRoute(
                builder: (_) => const ProductBarcodeScannerPage(),
              ),
            ));
    if (value == null || value.trim().isEmpty) return;
    draft.barcode.text = value.trim();
  }

  static List<DropdownMenuItem<TaxonomyItem>> _menuItems(
    List<TaxonomyItem> items,
  ) => [
    for (final item in items)
      DropdownMenuItem(value: item, child: Text('${item.icon} ${item.name}')),
  ];

  static TaxonomyItem _categoryFor(
    _ItemDraft draft,
    List<TaxonomyItem> categories,
  ) => categories.firstWhere(
    (item) => item.name == draft.financialCategory,
    orElse: () => categories.first,
  );

  static TaxonomyItem _subcategoryFor(
    _ItemDraft draft,
    List<TaxonomyItem> categories,
  ) {
    final category = _categoryFor(draft, categories);
    return category.children.firstWhere(
      (item) => item.name == draft.financialSubcategory,
      orElse: () => category.children.isNotEmpty
          ? category.children.first
          : TaxonomyItem(id: '', name: 'Sem subcategoria', icon: ''),
    );
  }

  static TaxonomyItem _productCategoryFor(
    _ItemDraft draft,
    List<TaxonomyItem> allCategories,
  ) {
    final categories = _subcategoryFor(draft, allCategories).children;
    return categories.firstWhere(
      (item) =>
          item.id == draft.productCategoryId ||
          item.name == draft.productCategoryName,
      orElse: () => categories.first,
    );
  }
}

class _LegacyItemEditorCard extends StatelessWidget {
  const _LegacyItemEditorCard({
    required this.draft,
    required this.members,
    required this.currentUserId,
    required this.expanded,
    required this.onToggle,
    required this.onChanged,
    required this.categories,
    required this.onCreateCategory,
    required this.scanBarcode,
  });

  final _ItemDraft draft;
  final List<UserProfileSummary> members;
  final String? currentUserId;
  final bool expanded;
  final VoidCallback onToggle;
  final VoidCallback onChanged;
  final List<TaxonomyItem> categories;
  final Future<TaxonomyItem?> Function(String?, String?)? onCreateCategory;
  final PurchaseItemBarcodeScanner? scanBarcode;

  @override
  Widget build(BuildContext context) => OrbitHomeSurface(
    padding: EdgeInsets.zero,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          button: true,
          expanded: expanded,
          child: InkWell(
            key: ValueKey('purchase-item-toggle-${draft.id}'),
            borderRadius: BorderRadius.circular(16),
            onTap: onToggle,
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Row(
                children: [
                  Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(
                      color: OrbitHomeTokens.purple.withValues(alpha: .14),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Icon(
                      Icons.shopping_bag_outlined,
                      color: OrbitHomeTokens.purple,
                      size: 18,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          draft.name.text.trim().isEmpty
                              ? 'Item ${draft.index + 1}'
                              : draft.name.text.trim(),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          _classificationSummary(draft),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: OrbitHomeTokens.muted,
                            fontSize: 12,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '${_formatQuantity(draft.quantity)} ${draft.unit} · ${_currency(draft.unitPrice)} cada',
                          style: const TextStyle(
                            color: OrbitHomeTokens.muted,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        _currency(draft.totalPrice),
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(height: 3),
                      Icon(
                        expanded ? Icons.expand_less : Icons.expand_more,
                        color: OrbitHomeTokens.muted,
                      ),
                    ],
                  ),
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
                const _SectionTitle('Dados do produto'),
                const SizedBox(height: 10),
                TextField(
                  key: ValueKey('purchase-item-name-${draft.id}'),
                  controller: draft.name,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: const InputDecoration(labelText: 'Descrição'),
                ),
                const SizedBox(height: 10),
                TextField(
                  key: ValueKey('purchase-item-brand-${draft.id}'),
                  controller: draft.brand,
                  textCapitalization: TextCapitalization.words,
                  decoration: const InputDecoration(labelText: 'Marca'),
                ),
                const SizedBox(height: 10),
                TextField(
                  key: ValueKey('purchase-item-barcode-${draft.id}'),
                  controller: draft.barcode,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                    labelText: 'Código de barras',
                    suffixIcon: IconButton(
                      key: ValueKey('purchase-item-scan-${draft.id}'),
                      tooltip: 'Ler código de barras',
                      icon: const Icon(Icons.barcode_reader),
                      onPressed: () => _scanBarcode(context),
                    ),
                  ),
                ),
                const SizedBox(height: 20),
                const _SectionTitle('Classificação'),
                const SizedBox(height: 8),
                DropdownButtonFormField<TaxonomyItem>(
                  key: ValueKey('purchase-item-financial-category-${draft.id}'),
                  value: _categoryFor(draft),
                  decoration: const InputDecoration(labelText: 'Tipo de gasto'),
                  items: [
                    const DropdownMenuItem<TaxonomyItem>(
                      value: TaxonomyItem(
                        id: '__new_category__',
                        name: '+ Nova categoria',
                        icon: '＋',
                      ),
                      child: Text('+ Nova categoria'),
                    ),
                    ..._menuItems(categories),
                  ],
                  onChanged: (value) async {
                    if (value == null) return;
                    if (value.id == '__new_category__') {
                      final created = await onCreateCategory?.call(null, null);
                      if (created != null) {
                        draft.changeCategory(created);
                        onChanged();
                      }
                      return;
                    }
                    draft.changeCategory(value);
                    onChanged();
                  },
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<TaxonomyItem>(
                  key: ValueKey(
                    'purchase-item-financial-subcategory-${draft.id}',
                  ),
                  value: _subcategoryFor(draft),
                  decoration: const InputDecoration(
                    labelText: 'Contexto da compra',
                  ),
                  items: [
                    const DropdownMenuItem<TaxonomyItem>(
                      value: TaxonomyItem(
                        id: '__new_subcategory__',
                        name: '+ Nova subcategoria',
                        icon: '＋',
                      ),
                      child: Text('+ Nova subcategoria'),
                    ),
                    ..._menuItems(_categoryFor(draft).children),
                  ],
                  onChanged: (value) async {
                    if (value == null) return;
                    if (value.id == '__new_subcategory__') {
                      final category = _categoryFor(draft);
                      final created = await onCreateCategory?.call(
                        category.id,
                        category.name,
                      );
                      if (created != null) {
                        draft.changeSubcategory(category, created);
                        onChanged();
                      }
                      return;
                    }
                    draft.changeSubcategory(_categoryFor(draft), value);
                    onChanged();
                  },
                ),
                if (_subcategoryFor(draft).children.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  DropdownButtonFormField<TaxonomyItem>(
                    key: ValueKey('purchase-item-product-category-${draft.id}'),
                    value: _productCategoryFor(draft),
                    decoration: const InputDecoration(
                      labelText: 'Categoria do produto',
                    ),
                    items: _menuItems(_subcategoryFor(draft).children),
                    onChanged: (value) {
                      if (value == null) return;
                      draft.changeProductCategory(
                        _subcategoryFor(draft),
                        value,
                      );
                      onChanged();
                    },
                  ),
                ],
                const SizedBox(height: 20),
                const _SectionTitle('Quantidade e preço'),
                const SizedBox(height: 8),
                SharedItemFinancialFields(
                  mode: ItemEditorMode.editing,
                  quantity: draft.quantity,
                  unit: draft.unit,
                  unitPrice: draft.unitPrice,
                  units: const [
                    'un',
                    'kg',
                    'g',
                    'L',
                    'ml',
                    'lata',
                    'garrafa',
                    'pacote',
                    'caixa',
                    'frasco',
                    'sachê',
                    'bandeja',
                    'pote',
                    'rolo',
                    'dúzia',
                  ],
                  onQuantityChanged: (_) {},
                  onUnitChanged: (_) {},
                  onUnitPriceChanged: (_) {},
                ),
                const SizedBox(height: 20),
                const _SectionTitle('Consumido por'),
                const SizedBox(height: 8),
                _ConsumerEditor(
                  draft: draft,
                  members: members,
                  currentUserId: currentUserId,
                  onChanged: onChanged,
                ),
              ],
            ),
          ),
        ],
      ],
    ),
  );

  static String _classificationSummary(_ItemDraft draft) {
    final values = [
      draft.financialCategory.trim(),
      draft.financialSubcategory.trim(),
      draft.productCategoryName.trim(),
    ].where((value) => value.isNotEmpty && !value.startsWith('Sem '));
    return values.isEmpty ? 'Sem classificação informada' : values.join(' · ');
  }

  static String _formatQuantity(double value) =>
      NumberFormat('0.######', 'pt_BR').format(value);

  static String _currency(double value) =>
      NumberFormat.simpleCurrency(locale: 'pt_BR').format(value);

  Future<void> _scanBarcode(BuildContext context) async {
    final value =
        await (scanBarcode?.call(context) ??
            Navigator.of(context).push<String>(
              MaterialPageRoute(
                builder: (_) => const ProductBarcodeScannerPage(),
              ),
            ));
    if (value == null || value.trim().isEmpty) return;
    draft.barcode.text = value.trim();
  }

  static List<DropdownMenuItem<TaxonomyItem>> _menuItems(
    List<TaxonomyItem> items,
  ) => [
    for (final item in items)
      DropdownMenuItem(value: item, child: Text('${item.icon} ${item.name}')),
  ];

  static TaxonomyItem _categoryFor(_ItemDraft draft) =>
      DuoTaxonomy.items.firstWhere(
        (item) => item.name == draft.financialCategory,
        orElse: () => DuoTaxonomy.items.first,
      );

  static TaxonomyItem _subcategoryFor(_ItemDraft draft) {
    final category = _categoryFor(draft);
    return category.children.firstWhere(
      (item) => item.name == draft.financialSubcategory,
      orElse: () => category.children.isNotEmpty
          ? category.children.first
          : TaxonomyItem(id: '', name: 'Sem subcategoria', icon: ''),
    );
  }

  static TaxonomyItem _productCategoryFor(_ItemDraft draft) {
    final categories = _subcategoryFor(draft).children;
    return categories.firstWhere(
      (item) =>
          item.id == draft.productCategoryId ||
          item.name == draft.productCategoryName,
      orElse: () => categories.first,
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.value);

  final String value;

  @override
  Widget build(BuildContext context) => Text(
    value,
    style: const TextStyle(
      color: OrbitHomeTokens.muted,
      fontSize: 12,
      fontWeight: FontWeight.w700,
    ),
  );
}

class _ConsumerEditor extends StatelessWidget {
  const _ConsumerEditor({
    required this.draft,
    required this.members,
    required this.currentUserId,
    required this.onChanged,
  });

  final _ItemDraft draft;
  final List<UserProfileSummary> members;
  final String? currentUserId;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    final consumptions = draft.consumptions;
    final consumerIds = consumptions.map((item) => item.consumerId).toSet();
    final memberIds = members.map((member) => member.userId).toSet();
    final consumedByBoth =
        members.length == 2 &&
        consumerIds.length == 2 &&
        consumerIds.containsAll(memberIds);

    final canEdit =
        currentUserId != null &&
        members.any((member) => member.userId == currentUserId);
    final partner = members
        .where((member) => member.userId != currentUserId)
        .firstOrNull;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: OrbitHomeTokens.purple.withValues(alpha: .08),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(Icons.restaurant_outlined, color: OrbitHomeTokens.purple),
              SizedBox(width: 8),
              Text(
                'Consumido por',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            children: [
              ChoiceChip(
                label: const Text('Eu'),
                selected:
                    !consumedByBoth && consumerIds.contains(currentUserId),
                onSelected: canEdit
                    ? (_) => _select(currentUserId!, false)
                    : null,
              ),
              if (partner != null)
                ChoiceChip(
                  label: Text(
                    partner.displayName.isEmpty
                        ? 'Parceiro'
                        : partner.displayName,
                  ),
                  selected:
                      !consumedByBoth && consumerIds.contains(partner.userId),
                  onSelected: canEdit
                      ? (_) => _select(partner.userId, false)
                      : null,
                ),
              if (partner != null)
                ChoiceChip(
                  label: const Text('Ambos'),
                  selected: consumedByBoth,
                  onSelected: canEdit
                      ? (_) => _select(partner.userId, true)
                      : null,
                ),
            ],
          ),
          if (consumptions.isEmpty) ...[
            const SizedBox(height: 8),
            const Text(
              'Sem consumo atribuído',
              style: TextStyle(color: OrbitHomeTokens.muted, fontSize: 12),
            ),
          ],
          if (consumptions.isNotEmpty) const SizedBox(height: 8),
          for (final consumption in consumptions)
            Padding(
              padding: const EdgeInsets.only(bottom: 3),
              child: Text(
                _consumptionDetail(consumption),
                style: const TextStyle(
                  color: OrbitHomeTokens.muted,
                  fontSize: 12,
                ),
              ),
            ),
        ],
      ),
    );
  }

  void _select(String memberId, bool both) {
    final current = currentUserId;
    if (current == null) return;
    draft.changeConsumption(
      both
          ? [
              ItemConsumption(
                consumerId: current,
                percentage: .5,
                quantity: draft.quantity / 2,
              ),
              ItemConsumption(
                consumerId: memberId,
                percentage: .5,
                quantity: draft.quantity / 2,
              ),
            ]
          : [
              ItemConsumption(
                consumerId: memberId,
                percentage: 1,
                quantity: draft.quantity,
              ),
            ],
    );
    onChanged();
  }

  String _consumerLabel(String consumerId) {
    if (consumerId == currentUserId) return 'Eu';
    final member = members
        .where((candidate) => candidate.userId == consumerId)
        .firstOrNull;
    if (member == null) return 'Membro indisponível';
    if (currentUserId == null || currentUserId!.trim().isEmpty) {
      return member.displayName.trim().isEmpty
          ? 'Membro identificado'
          : member.displayName;
    }
    return 'Parceiro';
  }

  String _consumptionDetail(ItemConsumption consumption) {
    final details = <String>[_consumerLabel(consumption.consumerId)];
    if (consumption.quantity != null) {
      details.add(
        '${_LegacyItemEditorCard._formatQuantity(consumption.quantity!)} un.',
      );
    }
    if (consumption.percentage != null) {
      details.add(
        '${NumberFormat('0.#', 'pt_BR').format(consumption.percentage! * 100)}%',
      );
    }
    return details.join(' · ');
  }
}

class _ItemDraft implements OrbitItemEditorDraft {
  _ItemDraft({
    required this.id,
    required this.index,
    required this.originalName,
    required this.originalBrand,
    required this.originalBarcode,
    required this.quantity,
    required this.unit,
    required this.unitPrice,
    required this.totalPrice,
    required this.financialCategory,
    required this.financialSubcategory,
    required this.productCategoryId,
    required this.productCategoryName,
    required this.taxonomyId,
    required this.consumptions,
  }) : name = TextEditingController(text: originalName),
       brand = TextEditingController(text: originalBrand),
       barcode = TextEditingController(text: originalBarcode ?? ''),
       originalFinancialCategory = financialCategory,
       originalFinancialSubcategory = financialSubcategory,
       originalProductCategoryId = productCategoryId,
       originalProductCategoryName = productCategoryName,
       originalTaxonomyId = taxonomyId,
       originalConsumptions = List.unmodifiable(consumptions);

  factory _ItemDraft.fromPurchase(
    PurchaseItemModel item, {
    required int index,
  }) => _ItemDraft(
    id: item.id,
    index: index,
    originalName: item.name,
    originalBrand: item.brand,
    originalBarcode: item.barcode,
    quantity: item.quantity,
    unit: item.unit,
    unitPrice: item.unitPrice,
    totalPrice: item.totalPrice,
    financialCategory: item.financialCategory,
    financialSubcategory: item.financialSubcategory,
    productCategoryName: item.productCategoryName,
    productCategoryId: item.productCategoryId,
    taxonomyId: item.taxonomyId,
    consumptions: item.consumptions,
  );

  @override
  final String id;
  final int index;
  final String originalName;
  final String originalBrand;
  final String? originalBarcode;
  @override
  final double quantity;
  @override
  final String unit;
  @override
  final double unitPrice;
  final double totalPrice;
  final String originalFinancialCategory;
  final String originalFinancialSubcategory;
  final String originalProductCategoryId;
  final String originalProductCategoryName;
  final String originalTaxonomyId;
  final List<ItemConsumption> originalConsumptions;
  String financialCategory;
  String financialSubcategory;
  String productCategoryId;
  String productCategoryName;
  String taxonomyId;
  List<ItemConsumption> consumptions;
  final TextEditingController name;
  final TextEditingController brand;
  final TextEditingController barcode;

  @override
  String get title =>
      name.text.trim().isEmpty ? 'Item ${index + 1}' : name.text.trim();

  @override
  String get subtitle =>
      [financialCategory, financialSubcategory, productCategoryName]
          .where(
            (value) => value.trim().isNotEmpty && !value.startsWith('Sem '),
          )
          .join(' · ');

  bool get hasChanges =>
      name.text.trim() != originalName ||
      brand.text.trim() != originalBrand ||
      _normalizedBarcode(barcode.text) != originalBarcode ||
      financialCategory != originalFinancialCategory ||
      financialSubcategory != originalFinancialSubcategory ||
      productCategoryId != originalProductCategoryId ||
      productCategoryName != originalProductCategoryName ||
      taxonomyId != originalTaxonomyId ||
      !_sameConsumptions(consumptions, originalConsumptions);

  PurchaseItemMetadataUpdate toUpdate() => PurchaseItemMetadataUpdate(
    itemId: id,
    name: name.text,
    brand: brand.text,
    barcode: _normalizedBarcode(barcode.text),
    financialCategory: financialCategory,
    financialSubcategory: financialSubcategory,
    productCategoryId: productCategoryId,
    productCategoryName: productCategoryName,
    taxonomyId: taxonomyId,
    consumptions: _sameConsumptions(consumptions, originalConsumptions)
        ? null
        : consumptions,
  );

  void changeCategory(TaxonomyItem category) {
    financialCategory = category.name;
    final subcategory = category.children.isNotEmpty
        ? category.children.first
        : null;
    financialSubcategory = subcategory?.name ?? 'Sem subcategoria';
    final product = subcategory?.children.isNotEmpty == true
        ? subcategory!.children.first
        : null;
    productCategoryId = product?.id ?? '';
    productCategoryName = product?.name ?? '';
    taxonomyId = product?.id ?? subcategory?.id ?? category.id;
  }

  void changeSubcategory(TaxonomyItem category, TaxonomyItem subcategory) {
    financialCategory = category.name;
    financialSubcategory = subcategory.name;
    final product = subcategory.children.isNotEmpty
        ? subcategory.children.first
        : null;
    productCategoryId = product?.id ?? '';
    productCategoryName = product?.name ?? '';
    taxonomyId = product?.id ?? subcategory.id;
  }

  void changeProductCategory(TaxonomyItem subcategory, TaxonomyItem product) {
    financialSubcategory = subcategory.name;
    productCategoryId = product.id;
    productCategoryName = product.name;
    taxonomyId = product.id;
  }

  void changeConsumption(List<ItemConsumption> value) {
    consumptions = List.unmodifiable(value);
  }

  void dispose() {
    name.dispose();
    brand.dispose();
    barcode.dispose();
  }

  void addListener(VoidCallback listener) {
    name.addListener(listener);
    brand.addListener(listener);
    barcode.addListener(listener);
  }

  void removeListener(VoidCallback listener) {
    name.removeListener(listener);
    brand.removeListener(listener);
    barcode.removeListener(listener);
  }

  static String? _normalizedBarcode(String value) {
    final normalized = value.trim();
    return normalized.isEmpty ? null : normalized;
  }

  static bool _sameConsumptions(
    List<ItemConsumption> left,
    List<ItemConsumption> right,
  ) =>
      left.length == right.length &&
      Iterable.generate(left.length).every(
        (index) =>
            left[index].consumerId == right[index].consumerId &&
            left[index].quantity == right[index].quantity &&
            left[index].percentage == right[index].percentage &&
            left[index].source == right[index].source &&
            left[index].confidence == right[index].confidence,
      );
}
