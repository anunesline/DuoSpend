import 'package:flutter/material.dart';

import '../../data/repositories/custom_category_repository.dart';
import '../../domain/models/custom_category_model.dart';

class CustomCategoriesPage extends StatefulWidget {
  const CustomCategoriesPage({
    super.key,
    required this.scopeId,
    this.repository,
  });

  final String scopeId;
  final CustomCategoryRepository? repository;

  @override
  State<CustomCategoriesPage> createState() => _CustomCategoriesPageState();
}

class _CustomCategoriesPageState extends State<CustomCategoriesPage> {
  late final CustomCategoryRepository _repository =
      widget.repository ?? CustomCategoryRepository();
  List<CustomCategoryModel> _items = const [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final items = await _repository.list(scopeId: widget.scopeId);
      if (mounted) setState(() => _items = items.where((item) => !item.isArchived).toList());
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _add({String? parentId}) async {
    final controller = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(parentId == null ? 'Nova categoria' : 'Nova subcategoria'),
        content: TextField(controller: controller, autofocus: true, decoration: const InputDecoration(labelText: 'Nome')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(context, controller.text), child: const Text('Salvar')),
        ],
      ),
    );
    controller.dispose();
    if (name == null || name.trim().isEmpty) return;
    try {
      await _repository.save(scopeId: widget.scopeId, name: name, parentId: parentId);
      await _load();
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error.toString())));
    }
  }

  Future<void> _edit(CustomCategoryModel item) async {
    final controller = TextEditingController(text: item.name);
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Editar cadastro'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Nome'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(context, controller.text), child: const Text('Salvar')),
        ],
      ),
    );
    controller.dispose();
    if (name == null || name.trim().isEmpty) return;
    try {
      await _repository.save(
        scopeId: widget.scopeId,
        name: name,
        parentId: item.parentId,
        icon: item.icon,
        id: item.id,
      );
      await _load();
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error.toString())));
    }
  }

  Future<void> _archive(CustomCategoryModel item) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Arquivar cadastro?'),
        content: Text('“${item.name}” não aparecerá em novos lançamentos, mas o histórico será preservado.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Arquivar')),
        ],
      ),
    );
    if (confirmed == true) {
      await _repository.archive(scopeId: widget.scopeId, id: item.id);
      await _load();
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Categorias personalizadas')),
    floatingActionButton: FloatingActionButton(
      onPressed: () => _add(),
      child: const Icon(Icons.add),
    ),
    body: _loading
        ? const Center(child: CircularProgressIndicator())
        : _error != null
        ? Center(child: Text(_error!))
        : _items.isEmpty
        ? const Center(child: Text('Nenhuma categoria personalizada.'))
        : ListView(
            padding: const EdgeInsets.all(16),
            children: [
              for (final item in _items.where((item) => item.parentId == null))
                Card(
                  child: Column(
                    children: [
                      ListTile(
                        leading: Text(item.icon),
                        title: Text(item.name),
                        trailing: PopupMenuButton<String>(
                          onSelected: (value) {
                            if (value == 'edit') _edit(item);
                            if (value == 'sub') _add(parentId: item.id);
                            if (value == 'archive') _archive(item);
                          },
                          itemBuilder: (_) => const [
                            PopupMenuItem(value: 'edit', child: Text('Editar')),
                            PopupMenuItem(value: 'sub', child: Text('Nova subcategoria')),
                            PopupMenuItem(value: 'archive', child: Text('Arquivar')),
                          ],
                        ),
                      ),
                      for (final child in _items.where((child) => child.parentId == item.id))
                        ListTile(
                          contentPadding: const EdgeInsets.only(left: 48, right: 16),
                          leading: Text(child.icon),
                          title: Text(child.name),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(icon: const Icon(Icons.edit_outlined), onPressed: () => _edit(child)),
                              IconButton(icon: const Icon(Icons.archive_outlined), onPressed: () => _archive(child)),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
            ],
          ),
  );
}
