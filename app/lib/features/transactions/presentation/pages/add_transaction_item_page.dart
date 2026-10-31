import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import '../../../../core/theme/app_spacing.dart';
import '../../../../shared/knowledge/products/product_repository.dart';
import '../../../../shared/knowledge/taxonomy/duo_taxonomy.dart';
import '../../../../shared/knowledge/taxonomy/taxonomy_item.dart';
import '../../../finances/domain/services/custom_category_taxonomy.dart';
import '../../../finances/presentation/widgets/custom_category_dialog.dart';
import '../../../../shared/widgets/product_search_field.dart';
import '../../../../shared/widgets/product_summary_card.dart';
import '../../../receipt_scanner/presentation/pages/product_barcode_scanner_page.dart';
import '../../data/models/product_model.dart';
import '../../data/models/transaction_item_model.dart';
import '../../domain/purchase/models/item_consumption.dart';
import '../../../../shared/knowledge/products/catalog_models.dart';
import '../../../../shared/knowledge/products/catalog_repository.dart';
import '../../data/repositories/firestore_catalog_repository.dart';
import '../widgets/orbit_item_editor_card.dart';
import '../widgets/shared_item_financial_fields.dart';

class AddTransactionItemPage extends StatefulWidget {
  final TransactionItemModel? initialItem;
  final ProductModel? initialProduct;
  final String? initialBarcode;
  final ProductRepository productRepository;
  final CatalogRepository? catalogRepository;
  final CatalogCandidateRepository? candidateRepository;
  final String? currentMemberId;
  final String? partnerMemberId;
  final String currentMemberLabel;
  final String partnerMemberLabel;
  final String? categoryScopeId;

  const AddTransactionItemPage({
    super.key,
    this.initialItem,
    this.initialProduct,
    this.initialBarcode,
    required this.productRepository,
    this.catalogRepository,
    this.candidateRepository,
    this.currentMemberId,
    this.partnerMemberId,
    this.currentMemberLabel = 'Eu',
    this.partnerMemberLabel = 'Parceiro',
    this.categoryScopeId,
  });

  bool get isEditing => initialItem != null;

  @override
  State<AddTransactionItemPage> createState() {
    return _AddTransactionItemPageState();
  }
}

class _AddTransactionItemPageState extends State<AddTransactionItemPage> {
  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();

  ProductRepository get productRepository {
    return widget.productRepository;
  }

  CatalogRepository get catalogRepository =>
      widget.catalogRepository ?? FirestoreCatalogRepository();

  CatalogCandidateRepository get candidateRepository =>
      widget.candidateRepository ?? FirestoreCatalogCandidateRepository();

  final Map<String, _CatalogSelection> _catalogSelections = {};
  String? _canonicalProductId;
  String? _variantId;

  final TextEditingController nameController = TextEditingController();

  final TextEditingController brandController = TextEditingController();
  final TextEditingController barcodeController = TextEditingController();

  final TextEditingController quantityController = TextEditingController(
    text: '1',
  );

  final TextEditingController unitPriceController = TextEditingController();

  List<ProductModel> productSuggestions = [];

  ProductModel? selectedProduct;

  bool _isApplyingSelectedProduct = false;
  bool _showValidationErrors = false;
  bool _isSavingItem = false;
  bool _creationCardExpanded = true;
  List<TaxonomyItem> _availableCategories = DuoTaxonomy.items;

  String _selectedConsumer = 'me';

  String unit = 'un';

  final List<String> units = [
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
  ];

  TaxonomyItem selectedFinancialCategory = DuoTaxonomy.items.first;

  TaxonomyItem? selectedFinancialSubcategory =
      DuoTaxonomy.items.first.children.isNotEmpty
      ? DuoTaxonomy.items.first.children.first
      : null;

  TaxonomyItem? selectedProductCategory;

  bool get isKnownProduct {
    final product = selectedProduct;

    return product != null && !_isGenericOtherProduct(product);
  }

  bool get hasValidProductName {
    final normalizedName = _normalize(nameController.text);

    return normalizedName.isNotEmpty &&
        normalizedName != 'outro' &&
        normalizedName != 'outros';
  }

  List<TaxonomyItem> get financialSubcategories {
    return selectedFinancialCategory.children;
  }

  List<TaxonomyItem> get productCategories {
    return selectedFinancialSubcategory?.children ?? const <TaxonomyItem>[];
  }

  double get currentQuantity {
    final quantity = _parseNumber(quantityController.text);

    if (quantity == null || quantity <= 0) {
      return 0;
    }

    return quantity;
  }

  double get currentUnitPrice {
    final unitPrice = _parseNumber(unitPriceController.text);

    if (unitPrice == null || unitPrice <= 0) {
      return 0;
    }

    return unitPrice;
  }

  double get currentSubtotal {
    return currentQuantity * currentUnitPrice;
  }

  bool get hasValidSubtotal {
    return currentQuantity > 0 && currentUnitPrice > 0;
  }

  ProductModel? get productForSummary {
    final product = selectedProduct;

    if (product == null || _isGenericOtherProduct(product)) {
      return null;
    }

    final currentName = nameController.text.trim();
    final currentBrand = brandController.text.trim();

    return ProductModel(
      id: product.id,
      name: currentName.isEmpty ? product.name : currentName,
      normalizedName: currentName.isEmpty
          ? product.normalizedName
          : _normalize(currentName),
      brand: currentBrand,
      barcode: product.barcode,
      defaultUnit: unit,
      productCategoryId: product.productCategoryId,
      productCategoryName: product.productCategoryName,
      taxonomyId: product.taxonomyId,
      averagePrice: product.averagePrice,
      lastPrice: product.lastPrice,
      lastMerchantId: product.lastMerchantId,
      favorite: product.favorite,
      createdAt: product.createdAt,
      updatedAt: DateTime.now(),
    );
  }

  @override
  void initState() {
    super.initState();
    _loadCustomCategories();

    _setDefaultProductCategory();
    _populateInitialItem();
    barcodeController.text =
        widget.initialItem?.barcode ??
        widget.initialProduct?.barcode ??
        widget.initialBarcode ??
        '';
    _initializeConsumerSelection();
    if (widget.initialItem == null && widget.initialProduct != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _selectProduct(widget.initialProduct!);
      });
    }

    nameController.addListener(_handleProductDataChanged);
    brandController.addListener(_handleProductDataChanged);
    barcodeController.addListener(_handleProductDataChanged);
    quantityController.addListener(_handlePurchaseValuesChanged);
    unitPriceController.addListener(_handlePurchaseValuesChanged);
  }

  Future<void> _loadCustomCategories() async {
    final scopeId = widget.categoryScopeId;
    if (scopeId == null || scopeId.isEmpty) return;
    try {
      final categories = await CustomCategoryTaxonomy.load(scopeId: scopeId);
      if (!mounted) return;
      setState(() {
        _availableCategories = categories;
        final initialItem = widget.initialItem;
        if (initialItem != null) {
          // Re-resolve saved classification after custom categories load.
          _selectTaxonomyFromItemNames(initialItem);
        }
      });
    } catch (_) {}
  }

  Future<void> _createInlineCategory({String? parentId, String? parentName}) async {
    final scopeId = widget.categoryScopeId;
    if (scopeId == null) return;
    final created = await showCustomCategoryDialog(
      context: context,
      scopeId: scopeId,
      parentId: parentId,
      parentName: parentName,
    );
    if (created == null || !mounted) return;
    final categories = await CustomCategoryTaxonomy.load(scopeId: scopeId);
    setState(() {
      _availableCategories = categories;
      if (parentId == null) {
        selectedFinancialCategory = categories.firstWhere((item) => item.id == created.id);
        selectedFinancialSubcategory = selectedFinancialCategory.children.firstOrNull;
      } else {
        selectedFinancialCategory = categories.firstWhere((item) => item.id == parentId);
        selectedFinancialSubcategory = selectedFinancialCategory.children.firstWhere((item) => item.id == created.id);
      }
    });
  }

  @override
  void dispose() {
    nameController.removeListener(_handleProductDataChanged);
    brandController.removeListener(_handleProductDataChanged);
    barcodeController.removeListener(_handleProductDataChanged);
    quantityController.removeListener(_handlePurchaseValuesChanged);
    unitPriceController.removeListener(_handlePurchaseValuesChanged);

    nameController.dispose();
    brandController.dispose();
    barcodeController.dispose();
    quantityController.dispose();
    unitPriceController.dispose();

    super.dispose();
  }

  Future<void> _scanBarcode() async {
    final value = await Navigator.push<String>(
      context,
      MaterialPageRoute(builder: (_) => const ProductBarcodeScannerPage()),
    );
    if (!mounted || value == null) return;
    barcodeController.text = value;
    try {
      final variant = await catalogRepository.findPublishedVariantByBarcode(value);
      if (!mounted || variant == null) return;
      final product = await catalogRepository.getPublishedProduct(
        variant.canonicalProductId,
      );
      if (!mounted || product == null) return;
      final id = 'catalog:${product.id}:${variant.id}';
      _catalogSelections[id] = _CatalogSelection(
        product: product,
        variant: variant,
      );
      _selectProduct(
        ProductModel(
          id: id,
          name: product.name,
          normalizedName: product.normalizedName,
          brand: variant.brand,
          barcode: variant.barcode ?? value,
          defaultUnit: variant.unit,
          productCategoryId: product.categoryId,
          productCategoryName: product.categoryName,
          taxonomyId: product.categoryId,
          averagePrice: 0,
          lastPrice: 0,
          lastMerchantId: '',
          favorite: false,
          createdAt: product.createdAt,
          updatedAt: product.updatedAt,
        ),
      );
    } catch (_) {
      // Keep the scanned barcode as typed when catalog lookup is unavailable.
    }
  }

  void _populateInitialItem() {
    final item = widget.initialItem;

    if (item == null) {
      return;
    }

    _isApplyingSelectedProduct = true;

    nameController.text = item.name;
    brandController.text = item.brand;
    quantityController.text = _formatEditableNumber(item.quantity);

    unitPriceController.text = item.unitPrice
        .toStringAsFixed(2)
        .replaceAll('.', ',');

    unit = item.unit;

    if (!units.contains(unit)) {
      units.add(unit);
    }

    final taxonomyPath = _findTaxonomyPath(item.taxonomyId);

    if (taxonomyPath.isNotEmpty) {
      selectedFinancialCategory = taxonomyPath.first;

      selectedFinancialSubcategory = taxonomyPath.length > 1
          ? taxonomyPath[1]
          : null;

      selectedProductCategory = taxonomyPath.length > 2
          ? taxonomyPath[2]
          : null;
    } else {
      _selectTaxonomyFromItemNames(item);
    }

    final existingProduct = _findExistingProduct(
      name: item.name,
      brand: item.brand,
    );

    selectedProduct =
        existingProduct != null && !_isGenericOtherProduct(existingProduct)
        ? existingProduct
        : null;

    _isApplyingSelectedProduct = false;
  }

  void _selectTaxonomyFromItemNames(TransactionItemModel item) {
    for (final category in _availableCategories) {
      if (category.name != item.category) {
        continue;
      }

      selectedFinancialCategory = category;

      TaxonomyItem? matchingSubcategory;

      for (final subcategory in category.children) {
        if (subcategory.name == item.subcategory) {
          matchingSubcategory = subcategory;
          break;
        }
      }

      selectedFinancialSubcategory =
          matchingSubcategory ??
          (category.children.isNotEmpty ? category.children.first : null);

      final categories =
          selectedFinancialSubcategory?.children ?? const <TaxonomyItem>[];

      TaxonomyItem? matchingProductCategory;

      for (final productCategory in categories) {
        final matchesId = productCategory.id == item.productCategoryId;

        final matchesName = productCategory.name == item.productCategoryName;

        if (matchesId || matchesName) {
          matchingProductCategory = productCategory;
          break;
        }
      }

      selectedProductCategory =
          matchingProductCategory ??
          (categories.isNotEmpty ? categories.first : null);

      return;
    }
  }

  String? get _resolvedCurrentMemberId {
    final providedMemberId = widget.currentMemberId?.trim();

    if (providedMemberId != null && providedMemberId.isNotEmpty) {
      return providedMemberId;
    }

    final authenticatedMemberId = FirebaseAuth.instance.currentUser?.uid.trim();

    if (authenticatedMemberId == null || authenticatedMemberId.isEmpty) {
      return null;
    }

    return authenticatedMemberId;
  }

  String? get _resolvedPartnerMemberId {
    final partnerMemberId = widget.partnerMemberId?.trim();

    if (partnerMemberId == null || partnerMemberId.isEmpty) {
      return null;
    }

    return partnerMemberId;
  }

  bool get _hasPartnerMember => _resolvedPartnerMemberId != null;

  void _initializeConsumerSelection() {
    final item = widget.initialItem;
    final currentMemberId = _resolvedCurrentMemberId;
    final partnerMemberId = _resolvedPartnerMemberId;

    if (item == null || item.consumptions.isEmpty || currentMemberId == null) {
      _selectedConsumer = 'me';
      return;
    }

    final consumerIds = item.consumptions
        .map((consumption) => consumption.consumerId.trim())
        .where((consumerId) => consumerId.isNotEmpty)
        .toSet();

    final consumedByCurrent = consumerIds.contains(currentMemberId);
    final consumedByPartner =
        partnerMemberId != null && consumerIds.contains(partnerMemberId);

    if (consumedByCurrent && consumedByPartner) {
      _selectedConsumer = 'both';
      return;
    }

    if (consumedByPartner) {
      _selectedConsumer = 'partner';
      return;
    }

    if (consumedByCurrent) {
      _selectedConsumer = 'me';
    }
  }

  List<ItemConsumption> _buildConsumptions() {
    final currentMemberId = _resolvedCurrentMemberId;
    final partnerMemberId = _resolvedPartnerMemberId;

    if (currentMemberId == null) {
      return List.unmodifiable(
        widget.initialItem?.consumptions ?? const <ItemConsumption>[],
      );
    }

    switch (_selectedConsumer) {
      case 'partner':
        if (partnerMemberId == null) {
          return [ItemConsumption(consumerId: currentMemberId, percentage: 1)];
        }

        return [ItemConsumption(consumerId: partnerMemberId, percentage: 1)];
      case 'both':
        if (partnerMemberId == null) {
          return [ItemConsumption(consumerId: currentMemberId, percentage: 1)];
        }

        return ItemConsumption.equallyBetween(currentMemberId, partnerMemberId);
      case 'me':
      default:
        return [ItemConsumption(consumerId: currentMemberId, percentage: 1)];
    }
  }

  void _changeConsumer(String selection) {
    if (_isSavingItem) {
      return;
    }

    setState(() {
      _selectedConsumer = selection;
    });
  }

  String _formatEditableNumber(double value) {
    if (value == value.truncateToDouble()) {
      return value.toInt().toString();
    }

    return value
        .toStringAsFixed(2)
        .replaceAll(RegExp(r'0+$'), '')
        .replaceAll(RegExp(r'[,.]$'), '')
        .replaceAll('.', ',');
  }

  String _normalize(String value) {
    return productRepository.normalize(value);
  }

  bool _isGenericOtherProduct(ProductModel product) {
    final normalizedName = _normalize(product.name);

    return normalizedName == 'outro' || normalizedName == 'outros';
  }

  double? _parseNumber(String value) {
    return double.tryParse(value.trim().replaceAll(',', '.'));
  }

  void _adjustQuantity(double delta) {
    final current = currentQuantity < 1 ? 1 : currentQuantity;
    final next = (current + delta).clamp(1, double.infinity).toDouble();
    quantityController.value = quantityController.value.copyWith(
      text: _formatEditableNumber(next),
      selection: TextSelection.collapsed(
        offset: _formatEditableNumber(next).length,
      ),
      composing: TextRange.empty,
    );
  }

  String _formatMoney(double value) {
    return 'R\$ ${value.toStringAsFixed(2).replaceAll('.', ',')}';
  }

  void _handlePurchaseValuesChanged() {
    if (!mounted) {
      return;
    }

    setState(() {});
  }

  void _handleProductDataChanged() {
    if (_isApplyingSelectedProduct) {
      return;
    }

    final product = selectedProduct;

    if (product == null) {
      return;
    }

    final currentName = _normalize(nameController.text);

    final selectedName = _normalize(product.name);

    if (currentName != selectedName) {
      setState(() {
        selectedProduct = null;
      });

      return;
    }

    final currentBrand = _normalize(brandController.text);

    final selectedBrand = _normalize(product.brand);

    if (currentBrand != selectedBrand) {
      setState(() {});
    }
  }

  void _setDefaultProductCategory() {
    final categories = productCategories;

    selectedProductCategory = categories.isNotEmpty ? categories.first : null;
  }

  void _searchProducts(String query) {
    _loadProductSuggestions(query);
  }

  Future<void> _loadProductSuggestions(String query) async {
    final normalizedQuery = query.trim();

    if (normalizedQuery.isEmpty) {
      setState(() {
        productSuggestions = [];
      });

      return;
    }

    final legacy = productRepository.search(normalizedQuery);
    List<ProductModel> global = const [];
    List<ProductModel> mine = const [];
    try {
      final products = await catalogRepository.searchPublishedProducts(normalizedQuery);
      final catalogResults = <ProductModel>[];
      for (final product in products) {
        final variants = await catalogRepository.getPublishedVariants(product.id);
        final choices = variants.isEmpty ? <CatalogVariant?>[null] : variants;
        for (final variant in choices) {
          final id = 'catalog:${product.id}:${variant?.id ?? 'product'}';
          _catalogSelections[id] = _CatalogSelection(product: product, variant: variant);
          catalogResults.add(ProductModel(
            id: id,
            name: product.name,
            normalizedName: product.normalizedName,
            brand: variant?.brand ?? '',
            barcode: variant?.barcode ?? '',
            defaultUnit: variant?.unit ?? 'un',
            productCategoryId: product.categoryId,
            productCategoryName: product.categoryName,
            taxonomyId: product.categoryId,
            averagePrice: 0,
            lastPrice: 0,
            lastMerchantId: '',
            favorite: false,
            createdAt: product.createdAt,
            updatedAt: product.updatedAt,
          ));
        }
      }
      global = catalogResults;
    } catch (_) {
      // Global catalog is optional; private legacy search remains usable.
    }
    final userId = FirebaseAuth.instance.currentUser?.uid;
    if (userId != null && userId.isNotEmpty) {
      try {
        final candidates = await candidateRepository.getMine(userId: userId);
        final normalized = _normalize(normalizedQuery);
        final candidateResults = <ProductModel>[];
        for (final candidate in candidates) {
          final values = <String>[
            candidate.product.name,
            candidate.product.normalizedName,
            candidate.variant.brand,
            candidate.variant.presentation,
            candidate.variant.barcode ?? '',
            ...candidate.product.aliases.map((alias) => alias.value),
            ...candidate.variant.aliases.map((alias) => alias.value),
          ];
          if (!values.any((value) => _normalize(value).contains(normalized))) continue;
          final id = 'candidate:${candidate.id}';
          _catalogSelections[id] = _CatalogSelection(
            product: candidate.product,
            variant: candidate.variant,
            isPublished: false,
          );
          candidateResults.add(ProductModel(
            id: id,
            name: candidate.product.name,
            normalizedName: candidate.product.normalizedName,
            brand: candidate.variant.brand,
            barcode: candidate.variant.barcode ?? '',
            defaultUnit: candidate.variant.unit,
            productCategoryId: candidate.product.categoryId,
            productCategoryName: candidate.product.categoryName,
            taxonomyId: candidate.product.categoryId,
            averagePrice: 0,
            lastPrice: 0,
            lastMerchantId: '',
            favorite: false,
            createdAt: candidate.product.createdAt,
            updatedAt: candidate.product.updatedAt,
          ));
        }
        mine = candidateResults;
      } catch (_) {
        // Private candidates are optional and never block item creation.
      }
    }
    if (!mounted) return;
    setState(() {
      productSuggestions = [...global, ...mine, ...legacy];
    });
  }

  void _selectProduct(ProductModel product) {
    final path = _findTaxonomyPath(product.taxonomyId);
    final isGenericOther = _isGenericOtherProduct(product);

    final typedName = nameController.text.trim();
    final typedBrand = brandController.text.trim();

    _isApplyingSelectedProduct = true;

    final catalog = _catalogSelections[product.id];
    _canonicalProductId = catalog?.isPublished == true ? catalog?.product.id : null;
    _variantId = catalog?.isPublished == true ? catalog?.variant?.id : null;

    setState(() {
      selectedProduct = isGenericOther ? null : product;

      if (!isGenericOther) {
        nameController.text = catalog?.product.name ?? product.name;
        brandController.text = catalog?.variant?.brand ?? product.brand;

        unit = catalog?.variant?.unit ?? product.defaultUnit;

        if (!units.contains(unit)) {
          units.add(unit);
        }
      } else {
        final normalizedTypedName = _normalize(typedName);

        if (typedName.isNotEmpty &&
            normalizedTypedName != 'outro' &&
            normalizedTypedName != 'outros') {
          nameController.text = typedName;
        } else {
          nameController.clear();
        }

        brandController.text = typedBrand;
      }

      if (path.isNotEmpty) {
        selectedFinancialCategory = path.first;

        selectedFinancialSubcategory = path.length > 1 ? path[1] : null;

        selectedProductCategory = path.length > 2 ? path[2] : null;
      }

      productSuggestions = [];
      _showValidationErrors = false;
    });

    _isApplyingSelectedProduct = false;

    FocusScope.of(context).unfocus();
  }

  List<TaxonomyItem> _findTaxonomyPath(String id) {
    for (final item in _availableCategories) {
      final path = _findPathRecursive(item, id);

      if (path.isNotEmpty) {
        return path;
      }
    }

    return [];
  }

  List<TaxonomyItem> _findPathRecursive(TaxonomyItem item, String id) {
    if (item.id == id) {
      return [item];
    }

    for (final child in item.children) {
      final childPath = _findPathRecursive(child, id);

      if (childPath.isNotEmpty) {
        return [item, ...childPath];
      }
    }

    return [];
  }

  void _changeFinancialCategory(TaxonomyItem category) {
    setState(() {
      selectedFinancialCategory = category;

      selectedFinancialSubcategory = category.children.isNotEmpty
          ? category.children.first
          : null;

      _setDefaultProductCategory();

      selectedProduct = null;
    });
  }

  void _changeFinancialSubcategory(TaxonomyItem? subcategory) {
    setState(() {
      selectedFinancialSubcategory = subcategory;

      _setDefaultProductCategory();

      selectedProduct = null;
    });
  }

  void _changeProductCategory(TaxonomyItem? category) {
    setState(() {
      selectedProductCategory = category;
      selectedProduct = null;
    });
  }

  ProductModel? _findExistingProduct({
    required String name,
    required String brand,
    String barcode = '',
  }) {
    final product = productRepository.findByIdentity(
      name: name,
      brand: brand,
      barcode: barcode,
    );
    return product == null || _isGenericOtherProduct(product) ? null : product;
  }

  bool _selectedProductMatchesCurrentFields() {
    final product = selectedProduct;

    if (product == null || _isGenericOtherProduct(product)) {
      return false;
    }

    return _normalize(product.name) == _normalize(nameController.text) &&
        _normalize(product.brand) == _normalize(brandController.text);
  }

  Future<ProductModel> _resolveAndSaveProduct({
    required String name,
    required String brand,
    required String taxonomyId,
    required String productCategoryId,
    required String productCategoryName,
    required double unitPrice,
    required String barcode,
  }) async {
    if (_selectedProductMatchesCurrentFields()) {
      return selectedProduct!;
    }

    final existingProduct = _findExistingProduct(
      name: name,
      brand: brand,
      barcode: barcode,
    );

    if (existingProduct != null) {
      return existingProduct;
    }

    final user = FirebaseAuth.instance.currentUser;

    if (user == null) {
      throw StateError(
        'Usuário não autenticado. Entre novamente para salvar o produto.',
      );
    }

    final now = DateTime.now();

    final newProduct = ProductModel(
      id: now.microsecondsSinceEpoch.toString(),
      name: name,
      normalizedName: _normalize(name),
      brand: brand,
      barcode: barcode,
      defaultUnit: unit,
      productCategoryId: productCategoryId,
      productCategoryName: productCategoryName,
      taxonomyId: taxonomyId,
      averagePrice: unitPrice,
      lastPrice: unitPrice,
      lastMerchantId: '',
      favorite: false,
      createdAt: now,
      updatedAt: now,
    );

    return productRepository.resolveLearnedProduct(
      userId: user.uid,
      candidate: newProduct,
    );
  }

  String? _validateQuantity(String? value) {
    final quantity = _parseNumber(value ?? '');

    if (quantity == null || quantity <= 0) {
      return 'Informe uma quantidade válida.';
    }

    return null;
  }

  String? _validateUnitPrice(String? value) {
    final unitPrice = _parseNumber(value ?? '');

    if (unitPrice == null || unitPrice <= 0) {
      return 'Informe um preço unitário válido.';
    }

    return null;
  }

  Future<void> _saveItem() async {
    if (_isSavingItem) {
      return;
    }

    FocusScope.of(context).unfocus();

    setState(() {
      _showValidationErrors = true;
    });

    final isFormValid = _formKey.currentState?.validate() ?? false;

    if (!hasValidProductName || !isFormValid) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Confira os campos obrigatórios destacados.'),
        ),
      );

      return;
    }

    setState(() {
      _isSavingItem = true;
    });

    try {
      final name = nameController.text.trim();
      final brand = brandController.text.trim();

      final quantity = _parseNumber(quantityController.text)!;

      final unitPrice = _parseNumber(unitPriceController.text)!;

      final totalPrice = quantity * unitPrice;

      final productCategoryId =
          selectedProduct?.productCategoryId ??
          selectedProductCategory?.id ??
          '';

      final productCategoryName =
          selectedProduct?.productCategoryName ??
          selectedProductCategory?.name ??
          '';

      final taxonomyId =
          selectedProduct?.taxonomyId ??
          selectedProductCategory?.id ??
          selectedFinancialSubcategory?.id ??
          selectedFinancialCategory.id;

      final product = await _resolveAndSaveProduct(
        name: name,
        brand: brand,
        taxonomyId: taxonomyId,
        productCategoryId: productCategoryId,
        productCategoryName: productCategoryName,
        unitPrice: unitPrice,
        barcode: barcodeController.text.trim(),
      );

      final originalItem = widget.initialItem;
      final now = DateTime.now();

      final selectedCatalog = _catalogSelections[selectedProduct?.id];
      final publishedCatalog = selectedCatalog?.isPublished == true ? selectedCatalog : null;
      final item = TransactionItemModel(
        id: originalItem?.id ?? now.microsecondsSinceEpoch.toString(),
        transactionId: originalItem?.transactionId ?? '',
        productId: publishedCatalog == null ? product.id : null,
        canonicalProductId: publishedCatalog?.product.id ?? _canonicalProductId,
        variantId: publishedCatalog?.variant?.id ?? _variantId,
        merchantId: originalItem?.merchantId,
        name: product.name,
        brand: product.brand,
        quantity: quantity,
        unit: unit,
        unitPrice: unitPrice,
        totalPrice: totalPrice,
        barcode: barcodeController.text.trim().isEmpty
            ? null
            : barcodeController.text.trim(),
        printedCode: originalItem?.printedCode,
        discount: originalItem?.discount,
        taxonomyId: product.taxonomyId,
        category: selectedFinancialCategory.name,
        subcategory: selectedFinancialSubcategory?.name ?? 'Sem subcategoria',
        productCategoryId: product.productCategoryId,
        productCategoryName: product.productCategoryName,
        consumptions: _buildConsumptions(),
        createdAt: originalItem?.createdAt ?? now,
      );

      if (!mounted) {
        return;
      }

      Navigator.pop(context, item);
    } catch (error) {
      if (!mounted) {
        return;
      }

      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text('Não foi possível salvar o produto: $error'),
            behavior: SnackBarBehavior.floating,
          ),
        );
    } finally {
      if (mounted) {
        setState(() {
          _isSavingItem = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return _buildSharedEditor();
    // Legacy creation surface retained temporarily for comparison and safe
    // rollback; it is intentionally unreachable at runtime.
    /*
    final summaryProduct = productForSummary;

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.isEditing ? 'Editar item' : 'Adicionar item'),
        centerTitle: true,
      ),
      body: SafeArea(
        child: Form(
          key: _formKey,
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(AppSpacing.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'Produto *',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: AppSpacing.sm),
                ProductSearchField(
                  controller: nameController,
                  suggestions: productSuggestions,
                  onSearch: _searchProducts,
                  onSelected: _selectProduct,
                  onCreateRequested: _saveItem,
                ),
                if (_showValidationErrors && !hasValidProductName) ...[
                  const SizedBox(height: AppSpacing.sm),
                  Text(
                    'Informe o nome do produto.',
                    style: TextStyle(
                      fontSize: 12,
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ],
                const SizedBox(height: AppSpacing.sm),
                Text(
                  '* Campos obrigatórios',
                  style: TextStyle(
                    fontSize: 12,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: AppSpacing.lg),
                TextFormField(
                  controller: brandController,
                  textCapitalization: TextCapitalization.words,
                  decoration: const InputDecoration(
                    labelText: 'Marca',
                    hintText: 'Ex.: Tirol',
                    helperText: 'Opcional. O DuoSpend aprenderá essa variação.',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: AppSpacing.lg),
                TextFormField(
                  controller: barcodeController,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                    labelText: 'Código de barras (opcional)',
                    helperText:
                        'Usado apenas para reconhecer este produto no seu catálogo.',
                    border: const OutlineInputBorder(),
                    suffixIcon: IconButton(
                      tooltip: 'Ler código de barras',
                      icon: const Icon(Icons.barcode_reader),
                      onPressed: _scanBarcode,
                    ),
                  ),
                ),
                const SizedBox(height: AppSpacing.lg),
                if (summaryProduct != null) ...[
                  ProductSummaryCard(
                    key: ValueKey(
                      '${summaryProduct.id}-'
                      '${summaryProduct.name}-'
                      '${summaryProduct.brand}-'
                      '$unit',
                    ),
                    product: summaryProduct,
                    category:
                        selectedFinancialSubcategory?.name ??
                        selectedFinancialCategory.name,
                    subcategory:
                        selectedProductCategory?.name ??
                        summaryProduct.productCategoryName,
                  ),
                ] else ...[
                  const Text(
                    'Classificação',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  Text(
                    'Ajude o DuoSpend a entender este produto.',
                    style: TextStyle(
                      fontSize: 13,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  DropdownButtonFormField<TaxonomyItem>(
                    key: ValueKey(
                      'financial-category-'
                      '${selectedFinancialCategory.id}',
                    ),
                    initialValue: selectedFinancialCategory,
                    decoration: const InputDecoration(
                      labelText: 'Tipo de gasto',
                      helperText: 'Classificação financeira da compra',
                      border: OutlineInputBorder(),
                    ),
                    items: [
                      const DropdownMenuItem<TaxonomyItem>(
                        value: TaxonomyItem(id: '__new_category__', name: '+ Nova categoria', icon: '＋'),
                        child: Text('+ Nova categoria'),
                      ),
                      ..._availableCategories
                        .map(
                          (category) => DropdownMenuItem<TaxonomyItem>(
                            value: category,
                            child: Text('${category.icon} ${category.name}'),
                          ),
                        )
                        .toList(),
                    ],
                    onChanged: (value) {
                      if (value?.id == '__new_category__') {
                        _createInlineCategory();
                        return;
                      }
                      if (value != null) {
                        _changeFinancialCategory(value);
                      }
                    },
                  ),
                  const SizedBox(height: AppSpacing.lg),
                  DropdownButtonFormField<TaxonomyItem>(
                    key: ValueKey(
                      'financial-subcategory-'
                      '${selectedFinancialCategory.id}-'
                      '${selectedFinancialSubcategory?.id}',
                    ),
                    initialValue: selectedFinancialSubcategory,
                    decoration: const InputDecoration(
                      labelText: 'Contexto da compra',
                      helperText: 'Ex.: Mercado, Restaurante ou Padaria',
                      border: OutlineInputBorder(),
                    ),
                    items: [
                      if (selectedFinancialCategory.id.isNotEmpty)
                        const DropdownMenuItem<TaxonomyItem>(
                          value: TaxonomyItem(id: '__new_subcategory__', name: '+ Nova subcategoria', icon: '＋'),
                          child: Text('+ Nova subcategoria'),
                        ),
                      ...financialSubcategories
                        .map(
                          (subcategory) => DropdownMenuItem<TaxonomyItem>(
                            value: subcategory,
                            child: Text(
                              '${subcategory.icon} ${subcategory.name}',
                            ),
                          ),
                        )
                        .toList(),
                    ],
                    onChanged: (value) {
                      if (value?.id == '__new_subcategory__') {
                        _createInlineCategory(
                          parentId: selectedFinancialCategory.id,
                          parentName: selectedFinancialCategory.name,
                        );
                      } else if (value != null) {
                        _changeFinancialSubcategory(value);
                      }
                    },
                  ),
                  if (productCategories.isNotEmpty) ...[
                    const SizedBox(height: AppSpacing.lg),
                    DropdownButtonFormField<TaxonomyItem>(
                      key: ValueKey(
                        'product-category-'
                        '${selectedFinancialSubcategory?.id}-'
                        '${selectedProductCategory?.id}',
                      ),
                      initialValue: selectedProductCategory,
                      decoration: const InputDecoration(
                        labelText: 'Categoria do produto',
                        helperText: 'Ex.: Laticínios, Bebidas ou Carnes',
                        border: OutlineInputBorder(),
                      ),
                      items: productCategories
                          .map(
                            (category) => DropdownMenuItem<TaxonomyItem>(
                              value: category,
                              child: Text('${category.icon} ${category.name}'),
                            ),
                          )
                          .toList(),
                      onChanged: _changeProductCategory,
                    ),
                  ],
                ],
                const SizedBox(height: AppSpacing.lg),
                SharedItemFinancialFields(
                  mode: ItemEditorMode.creation,
                  quantity: currentQuantity < 1 ? 1 : currentQuantity,
                  unit: unit,
                  unitPrice: currentUnitPrice,
                  units: units,
                  onQuantityChanged: (value) {
                    quantityController.text = _formatEditableNumber(value);
                  },
                  onUnitChanged: (value) => setState(() => unit = value),
                  onUnitPriceChanged: (value) {
                    unitPriceController.text = value.toStringAsFixed(2).replaceAll('.', ',');
                  },
                  unitPriceValidator: _validateUnitPrice,
                  onUnitPriceSubmitted: (_) async => _saveItem(),
                ),
                const SizedBox(height: AppSpacing.lg),
                _ItemConsumerSection(
                  selectedConsumer: _selectedConsumer,
                  currentMemberLabel: widget.currentMemberLabel,
                  partnerMemberLabel: widget.partnerMemberLabel,
                  hasPartnerMember: _hasPartnerMember,
                  enabled: !_isSavingItem,
                  onChanged: _changeConsumer,
                ),
                const SizedBox(height: AppSpacing.xl),
                SizedBox(
                  height: 52,
                  child: FilledButton.icon(
                    onPressed: _isSavingItem
                        ? null
                        : () async {
                            await _saveItem();
                          },
                    icon: _isSavingItem
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : Icon(
                            widget.isEditing ? Icons.check_outlined : Icons.add,
                          ),
                    label: Text(
                      _isSavingItem
                          ? 'Salvando...'
                          : widget.isEditing
                          ? 'Salvar alterações'
                          : 'Adicionar item',
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    */
  }

  Widget _buildSharedEditor() {
    final draft = _CreationItemDraft(this);
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.isEditing ? 'Editar item' : 'Adicionar item'),
        centerTitle: true,
      ),
      body: SafeArea(
        child: Form(
          key: _formKey,
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(AppSpacing.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                OrbitItemEditorCard(
                  draft: draft,
                  mode: ItemEditorMode.creation,
                  expanded: _creationCardExpanded,
                  callbacks: OrbitItemEditorCallbacks(
                    onToggle: () => setState(() => _creationCardExpanded = !_creationCardExpanded),
                    onChanged: () => setState(() {}),
                    onScanBarcode: (_) => _scanBarcode(),
                  ),
                  productFields: _buildCreationProductFields(),
                  classificationFields: _buildCreationClassificationFields(),
                  consumptionFields: _buildCreationConsumptionFields(),
                  units: units,
                  onQuantityChanged: (value) {
                    quantityController.text = _formatEditableNumber(value);
                  },
                  onUnitChanged: (value) => setState(() => unit = value),
                  onUnitPriceChanged: (value) {
                    unitPriceController.text = value.toStringAsFixed(2).replaceAll('.', ',');
                  },
                  unitPriceValidator: _validateUnitPrice,
                  onUnitPriceSubmitted: (_) async => _saveItem(),
                ),
                const SizedBox(height: AppSpacing.xl),
                SizedBox(
                  height: 52,
                  child: FilledButton.icon(
                    onPressed: _isSavingItem ? null : _saveItem,
                    icon: _isSavingItem
                        ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                        : Icon(widget.isEditing ? Icons.check_outlined : Icons.add),
                    label: Text(_isSavingItem ? 'Salvando...' : widget.isEditing ? 'Salvar alterações' : 'Adicionar item'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildCreationProductFields() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const Text('Produto *', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
      const SizedBox(height: AppSpacing.sm),
      ProductSearchField(
        controller: nameController,
        suggestions: productSuggestions,
        onSearch: _searchProducts,
        onSelected: _selectProduct,
        onCreateRequested: _openCandidateProposal,
        sourceLabelBuilder: _catalogSourceLabel,
      ),
      if (_showValidationErrors && !hasValidProductName)
        Text('Informe o nome do produto.', style: TextStyle(color: Theme.of(context).colorScheme.error)),
      const SizedBox(height: AppSpacing.md),
      TextField(
        controller: brandController,
        textCapitalization: TextCapitalization.words,
        decoration: const InputDecoration(labelText: 'Marca', border: OutlineInputBorder()),
      ),
      const SizedBox(height: AppSpacing.md),
      TextField(
        controller: barcodeController,
        keyboardType: TextInputType.number,
        decoration: InputDecoration(
          labelText: 'Código de barras',
          border: const OutlineInputBorder(),
          suffixIcon: IconButton(icon: const Icon(Icons.barcode_reader), onPressed: _scanBarcode),
        ),
      ),
    ],
  );

  String _catalogSourceLabel(ProductModel product) {
    if (product.id.startsWith('catalog:')) return 'Catálogo global';
    if (product.id.startsWith('candidate:')) return 'Aguardando revisão';
    return 'Meus produtos';
  }

  Future<void> _openCandidateProposal() async {
    final userId = FirebaseAuth.instance.currentUser?.uid;
    if (userId == null || userId.isEmpty) return;
    final proposal = await showDialog<_CandidateProposal>(
      context: context,
      builder: (_) => _CandidateProposalDialog(
        name: nameController.text.trim(),
        brand: brandController.text.trim(),
        barcode: barcodeController.text.trim(),
        unit: unit,
        quantity: currentQuantity,
        category: selectedProductCategory?.name ?? selectedFinancialCategory.name,
      ),
    );
    if (!mounted || proposal == null) return;
    final selected = _catalogSelections[selectedProduct?.id];
    final canonicalId = selected?.isPublished == true ? selected!.product.id : null;
    final now = DateTime.now();
    final product = CatalogProduct(
      id: canonicalId ?? 'candidate-product-${now.microsecondsSinceEpoch}',
      name: proposal.name,
      normalizedName: _normalize(proposal.name),
      categoryId: selectedProductCategory?.id ?? selectedFinancialCategory.id,
      categoryName: proposal.category,
      aliases: const [],
      reviewStatus: CatalogReviewStatus.candidate,
      createdAt: now,
      updatedAt: now,
    );
    final candidate = CatalogCandidate(
      id: 'candidate-${now.microsecondsSinceEpoch}',
      product: product,
      variant: CatalogVariant(
        id: 'candidate-variant-${now.microsecondsSinceEpoch}',
        canonicalProductId: product.id,
        brand: proposal.brand,
        presentation: proposal.presentation,
        nominalQuantity: proposal.quantity,
        unit: proposal.unit,
        barcode: proposal.barcode.isEmpty ? null : proposal.barcode,
        aliases: const [],
        reviewStatus: CatalogReviewStatus.candidate,
        createdAt: now,
        updatedAt: now,
      ),
      submittedBy: userId,
      submittedAt: now,
    );
    try {
      final duplicate = await candidateRepository.findDuplicate(userId: userId, candidate: candidate);
      if (duplicate == null) await candidateRepository.submit(candidate);
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(
        duplicate == null ? 'Proposta enviada para revisão.' : 'Você já possui essa proposta.',
      )));
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Não foi possível enviar a proposta. O item pode ser salvo normalmente.')),
      );
    }
  }

  Widget _buildCreationClassificationFields() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const Text('Classificação', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
      const SizedBox(height: AppSpacing.sm),
      DropdownButtonFormField<TaxonomyItem>(
        initialValue: selectedFinancialCategory,
        decoration: const InputDecoration(labelText: 'Tipo de gasto', border: OutlineInputBorder()),
        items: [
          const DropdownMenuItem<TaxonomyItem>(value: TaxonomyItem(id: '__new_category__', name: '+ Nova categoria', icon: '＋'), child: Text('+ Nova categoria')),
          ..._availableCategories.map((item) => DropdownMenuItem(value: item, child: Text('${item.icon} ${item.name}'))),
        ],
        onChanged: (value) { if (value?.id == '__new_category__') { _createInlineCategory(); } else if (value != null) _changeFinancialCategory(value); },
      ),
      const SizedBox(height: AppSpacing.md),
      DropdownButtonFormField<TaxonomyItem>(
        initialValue: selectedFinancialSubcategory,
        decoration: const InputDecoration(labelText: 'Contexto da compra', border: OutlineInputBorder()),
        items: [
          const DropdownMenuItem<TaxonomyItem>(value: TaxonomyItem(id: '__new_subcategory__', name: '+ Nova subcategoria', icon: '＋'), child: Text('+ Nova subcategoria')),
          ...financialSubcategories.map((item) => DropdownMenuItem(value: item, child: Text('${item.icon} ${item.name}'))),
        ],
        onChanged: (value) { if (value?.id == '__new_subcategory__') { _createInlineCategory(parentId: selectedFinancialCategory.id, parentName: selectedFinancialCategory.name); } else if (value != null) _changeFinancialSubcategory(value); },
      ),
      if (productCategories.isNotEmpty) ...[
        const SizedBox(height: AppSpacing.md),
        DropdownButtonFormField<TaxonomyItem>(
          initialValue: selectedProductCategory,
          decoration: const InputDecoration(labelText: 'Categoria do produto', border: OutlineInputBorder()),
          items: productCategories.map((item) => DropdownMenuItem(value: item, child: Text('${item.icon} ${item.name}'))).toList(),
          onChanged: _changeProductCategory,
        ),
      ],
    ],
  );

  Widget _buildCreationConsumptionFields() => _ItemConsumerSection(
    selectedConsumer: _selectedConsumer,
    currentMemberLabel: widget.currentMemberLabel,
    partnerMemberLabel: widget.partnerMemberLabel,
    hasPartnerMember: _hasPartnerMember,
    enabled: !_isSavingItem,
    onChanged: _changeConsumer,
  );
}

class _CatalogSelection {
  const _CatalogSelection({required this.product, this.variant, this.isPublished = true});

  final CatalogProduct product;
  final CatalogVariant? variant;
  final bool isPublished;
}

class _CandidateProposal {
  const _CandidateProposal({required this.name, required this.brand, required this.presentation, required this.quantity, required this.unit, required this.barcode, required this.category});
  final String name, brand, presentation, unit, barcode, category;
  final double quantity;
}

class _CandidateProposalDialog extends StatefulWidget {
  const _CandidateProposalDialog({required this.name, required this.brand, required this.barcode, required this.unit, required this.quantity, required this.category});
  final String name, brand, barcode, unit, category;
  final double quantity;
  @override State<_CandidateProposalDialog> createState() => _CandidateProposalDialogState();
}

class _CandidateProposalDialogState extends State<_CandidateProposalDialog> {
  late final name = TextEditingController(text: widget.name);
  late final brand = TextEditingController(text: widget.brand);
  late final presentation = TextEditingController();
  late final quantity = TextEditingController(text: widget.quantity.toString());
  late final barcode = TextEditingController(text: widget.barcode);
  @override void dispose() { name.dispose(); brand.dispose(); presentation.dispose(); quantity.dispose(); barcode.dispose(); super.dispose(); }
  @override Widget build(BuildContext context) => AlertDialog(
    title: const Text('Adicionar produto ao catálogo'),
    content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
      TextField(controller: name, decoration: const InputDecoration(labelText: 'Produto *')),
      TextField(controller: brand, decoration: const InputDecoration(labelText: 'Marca (opcional)')),
      TextField(controller: presentation, decoration: const InputDecoration(labelText: 'Apresentação')),
      TextField(controller: quantity, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'Quantidade nominal')),
      TextField(controller: barcode, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Código de barras (opcional)')),
    ])),
    actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancelar')), FilledButton(onPressed: () {
      final parsed = double.tryParse(quantity.text.replaceAll(',', '.'));
      if (name.text.trim().isEmpty || parsed == null || parsed <= 0) return;
      Navigator.pop(context, _CandidateProposal(name: name.text.trim(), brand: brand.text.trim(), presentation: presentation.text.trim(), quantity: parsed, unit: widget.unit, barcode: barcode.text.trim(), category: widget.category));
    }, child: const Text('Enviar proposta'))],
  );
}

class _CreationItemDraft implements OrbitItemEditorDraft {
  _CreationItemDraft(this.state);
  final _AddTransactionItemPageState state;

  @override
  String get id => state.widget.initialItem?.id ?? 'new-item';
  @override
  String get title => state.nameController.text.trim().isEmpty ? 'Novo item' : state.nameController.text.trim();
  @override
  String get subtitle => state.selectedFinancialSubcategory?.name ?? state.selectedFinancialCategory.name;
  @override
  double get quantity => state.currentQuantity > 0 ? state.currentQuantity : 1;
  @override
  String get unit => state.unit;
  @override
  double get unitPrice => state.currentUnitPrice;
}

class _ItemConsumerSection extends StatelessWidget {
  final String selectedConsumer;
  final String currentMemberLabel;
  final String partnerMemberLabel;
  final bool hasPartnerMember;
  final bool enabled;
  final ValueChanged<String> onChanged;

  const _ItemConsumerSection({
    required this.selectedConsumer,
    required this.currentMemberLabel,
    required this.partnerMemberLabel,
    required this.hasPartnerMember,
    required this.enabled,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: colorScheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: colorScheme.secondaryContainer,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(
                  Icons.restaurant_outlined,
                  color: colorScheme.onSecondaryContainer,
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Consumido por',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    Text(
                      hasPartnerMember
                          ? 'Escolha quem vai consumir este item.'
                          : 'Este item será associado a você.',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: [
              _ConsumerChoiceChip(
                label: currentMemberLabel,
                icon: Icons.person_outline,
                selected: selectedConsumer == 'me',
                enabled: enabled,
                onSelected: () => onChanged('me'),
              ),
              if (hasPartnerMember)
                _ConsumerChoiceChip(
                  label: partnerMemberLabel,
                  icon: Icons.favorite_border,
                  selected: selectedConsumer == 'partner',
                  enabled: enabled,
                  onSelected: () => onChanged('partner'),
                ),
              if (hasPartnerMember)
                _ConsumerChoiceChip(
                  label: 'Ambos',
                  icon: Icons.group_outlined,
                  selected: selectedConsumer == 'both',
                  enabled: enabled,
                  onSelected: () => onChanged('both'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ConsumerChoiceChip extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool selected;
  final bool enabled;
  final VoidCallback onSelected;

  const _ConsumerChoiceChip({
    required this.label,
    required this.icon,
    required this.selected,
    required this.enabled,
    required this.onSelected,
  });

  @override
  Widget build(BuildContext context) {
    return ChoiceChip(
      selected: selected,
      onSelected: enabled ? (_) => onSelected() : null,
      avatar: Icon(icon, size: 18),
      label: Text(label),
      labelStyle: const TextStyle(fontWeight: FontWeight.w700),
    );
  }
}
