import 'package:flutter/material.dart';

import '../../../../core/theme/app_spacing.dart';
import '../../../../shared/knowledge/products/product_repository.dart';
import '../../../home/presentation/widgets/orbit_home_primitives.dart';
import '../../data/models/product_model.dart';

class RegisteredProductsPage extends StatefulWidget {
  final String userId;
  final ProductRepository repository;

  const RegisteredProductsPage({
    super.key,
    required this.userId,
    required this.repository,
  });

  @override
  State<RegisteredProductsPage> createState() =>
      _RegisteredProductsPageState();
}

class _RegisteredProductsPageState extends State<RegisteredProductsPage> {
  final TextEditingController _searchController = TextEditingController();
  List<ProductModel> _products = const [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _searchController.addListener(_refresh);
    _load();
  }

  @override
  void dispose() {
    _searchController
      ..removeListener(_refresh)
      ..dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final products = await widget.repository.getLearnedProducts(
        userId: widget.userId,
      );
      products.sort(
        (left, right) => left.name.toLowerCase().compareTo(
          right.name.toLowerCase(),
        ),
      );
      if (!mounted) return;
      setState(() {
        _products = products;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Não foi possível carregar os itens cadastrados.';
      });
    }
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  List<ProductModel> get _visibleProducts {
    final query = widget.repository.normalize(_searchController.text);
    if (query.isEmpty) return _products;
    return _products.where((product) {
      final searchable = [
        product.name,
        product.brand,
        product.barcode,
        product.productCategoryName,
      ].map(widget.repository.normalize).join(' ');
      return searchable.contains(query);
    }).toList(growable: false);
  }

  Future<void> _edit(ProductModel product) async {
    final nameController = TextEditingController(text: product.name);
    final brandController = TextEditingController(text: product.brand);
    final updated = await showDialog<ProductModel>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Editar item cadastrado'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: nameController,
              autofocus: true,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(labelText: 'Nome do item'),
            ),
            const SizedBox(height: AppSpacing.sm),
            TextField(
              controller: brandController,
              textCapitalization: TextCapitalization.words,
              decoration: const InputDecoration(labelText: 'Marca'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () {
              final name = nameController.text.trim();
              if (name.isEmpty) return;
              Navigator.pop(
                dialogContext,
                product.copyWith(
                  name: name,
                  normalizedName: widget.repository.normalize(name),
                  brand: brandController.text.trim(),
                  updatedAt: DateTime.now(),
                ),
              );
            },
            child: const Text('Salvar'),
          ),
        ],
      ),
    );
    nameController.dispose();
    brandController.dispose();
    if (updated == null || !mounted) return;

    try {
      await widget.repository.saveLearnedProduct(
        userId: widget.userId,
        product: updated,
      );
      if (!mounted) return;
      setState(() {
        final index = _products.indexWhere((item) => item.id == updated.id);
        if (index >= 0) _products[index] = updated;
        _products.sort(
          (left, right) => left.name.toLowerCase().compareTo(
            right.name.toLowerCase(),
          ),
        );
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Item atualizado.')),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Não foi possível salvar o item.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final products = _visibleProducts;
    return Scaffold(
      appBar: AppBar(title: const Text('Itens cadastrados')),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: const EdgeInsets.all(AppSpacing.lg),
          children: [
            const Text(
              'Produtos reconhecidos nas suas compras ficam salvos aqui. '
              'Você pode ajustar o nome e a marca para facilitar os próximos registros.',
              style: TextStyle(
                color: OrbitHomeTokens.muted,
                height: 1.45,
              ),
            ),
            const SizedBox(height: AppSpacing.lg),
            TextField(
              controller: _searchController,
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search_rounded),
                hintText: 'Buscar por nome, marca ou código',
                suffixIcon: _searchController.text.isEmpty
                    ? null
                    : IconButton(
                        tooltip: 'Limpar busca',
                        onPressed: _searchController.clear,
                        icon: const Icon(Icons.close_rounded),
                      ),
              ),
            ),
            const SizedBox(height: AppSpacing.md),
            if (_loading)
              const Padding(
                padding: EdgeInsets.all(AppSpacing.xl),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_error != null)
              OrbitHomeSurface(
                padding: const EdgeInsets.all(AppSpacing.lg),
                child: Column(
                  children: [
                    Text(_error!),
                    TextButton(onPressed: _load, child: const Text('Tentar novamente')),
                  ],
                ),
              )
            else if (_products.isEmpty)
              const OrbitHomeSurface(
                padding: EdgeInsets.all(AppSpacing.lg),
                child: Text(
                  'Ainda não há itens cadastrados. Quando você registrar compras com produtos, eles aparecerão aqui.',
                  textAlign: TextAlign.center,
                ),
              )
            else if (products.isEmpty)
              const Padding(
                padding: EdgeInsets.all(AppSpacing.lg),
                child: Text(
                  'Nenhum item encontrado com essa busca.',
                  textAlign: TextAlign.center,
                ),
              )
            else ...[
              Text(
                '${products.length} ${products.length == 1 ? 'item' : 'itens'}',
                style: const TextStyle(
                  color: OrbitHomeTokens.muted,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              for (final product in products)
                Padding(
                  padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                  child: OrbitHomeSurface(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.md,
                      vertical: AppSpacing.sm,
                    ),
                    child: ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        product.name,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      subtitle: Text(
                        [
                          if (product.brand.trim().isNotEmpty) product.brand,
                          if (product.productCategoryName.trim().isNotEmpty)
                            product.productCategoryName,
                          if (product.barcode.trim().isNotEmpty)
                            'Código: ${product.barcode}',
                        ].join(' · '),
                      ),
                      trailing: IconButton(
                        tooltip: 'Editar item',
                        onPressed: () => _edit(product),
                        icon: const Icon(Icons.edit_outlined),
                      ),
                      onTap: () => _edit(product),
                    ),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}
