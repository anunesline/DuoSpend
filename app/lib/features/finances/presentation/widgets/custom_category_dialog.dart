import 'package:flutter/material.dart';

import '../../data/repositories/custom_category_repository.dart';
import '../../domain/models/custom_category_model.dart';

Future<CustomCategoryModel?> showCustomCategoryDialog({
  required BuildContext context,
  required String scopeId,
  String? parentId,
  String? parentName,
  CustomCategoryRepository? repository,
}) async {
  final nameController = TextEditingController();
  final iconController = TextEditingController(text: '📁');
  try {
    return await showDialog<CustomCategoryModel>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(parentId == null ? 'Nova categoria' : 'Nova subcategoria'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (parentName != null)
              Align(
                alignment: Alignment.centerLeft,
                child: Text('Dentro de $parentName'),
              ),
            TextField(
              controller: nameController,
              autofocus: true,
              decoration: const InputDecoration(labelText: 'Nome'),
            ),
            TextField(
              controller: iconController,
              decoration: const InputDecoration(labelText: 'Ícone'),
              maxLength: 2,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () async {
              final name = nameController.text.trim();
              if (name.isEmpty) return;
              try {
                final item = await (repository ?? CustomCategoryRepository()).save(
                  scopeId: scopeId,
                  name: name,
                  parentId: parentId,
                  icon: iconController.text.trim().isEmpty
                      ? '📁'
                      : iconController.text.trim(),
                );
                if (dialogContext.mounted) Navigator.pop(dialogContext, item);
              } catch (error) {
                if (dialogContext.mounted) {
                  ScaffoldMessenger.of(dialogContext).showSnackBar(
                    SnackBar(content: Text(error.toString())),
                  );
                }
              }
            },
            child: const Text('Salvar'),
          ),
        ],
      ),
    );
  } finally {
    nameController.dispose();
    iconController.dispose();
  }
}
