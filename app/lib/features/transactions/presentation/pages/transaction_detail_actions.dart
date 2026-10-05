import 'package:flutter/material.dart';
import '../../data/models/transaction_model.dart';
import '../../domain/services/transaction_maintenance_service.dart';

class TransactionDetailResult {
  final TransactionModel? transaction;
  final bool deleted;

  const TransactionDetailResult.updated(TransactionModel value)
    : transaction = value,
      deleted = false;

  const TransactionDetailResult.deleted() : transaction = null, deleted = true;
}

/// One implementation of the existing edit/delete dialogs and financial calls.
mixin TransactionDetailActions<T extends StatefulWidget> on State<T> {
  late final TransactionMaintenanceService _maintenanceService =
      TransactionMaintenanceService();
  TransactionModel get actionTransaction;
  set actionTransaction(TransactionModel value);
  DateTime? get recurrenceOccurrenceDate => null;
  bool processingTransaction = false;
  String formatTransactionDate(DateTime value) =>
      '${value.day.toString().padLeft(2, '0')}/${value.month.toString().padLeft(2, '0')}/${value.year}';
  void showTransactionMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(message), behavior: SnackBarBehavior.floating),
      );
  }

  Future<RecurringEditScope?> _chooseRecurringEditScope() {
    return showModalBottomSheet<RecurringEditScope>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const ListTile(title: Text('Aplicar alteração a:')),
            ListTile(
              leading: const Icon(Icons.event_available_outlined),
              title: const Text('Somente esta'),
              onTap: () =>
                  Navigator.pop(sheetContext, RecurringEditScope.onlyThis),
            ),
            ListTile(
              leading: const Icon(Icons.event_repeat_rounded),
              title: const Text('Esta e as próximas'),
              onTap: () => Navigator.pop(
                sheetContext,
                RecurringEditScope.thisAndFollowing,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> editTransaction() async {
    if (processingTransaction) return;

    final descriptionController = TextEditingController(
      text: actionTransaction.description,
    );
    final valueController = TextEditingController(
      text: actionTransaction.value.toStringAsFixed(2).replaceAll('.', ','),
    );
    final categoryController = TextEditingController(
      text: actionTransaction.category,
    );
    final subcategoryController = TextEditingController(
      text: actionTransaction.subcategory,
    );
    final notesController = TextEditingController(
      text: actionTransaction.notes ?? '',
    );
    var selectedDate = actionTransaction.date;

    final draft = await showDialog<_TransactionEditDraft>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Editar transação'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: descriptionController,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: const InputDecoration(labelText: 'Descrição'),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: valueController,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: InputDecoration(
                    labelText: 'Valor',
                    prefixText: 'R\$ ',
                    helperText: actionTransaction.paymentMethod == 'creditCard'
                        ? 'Valor de compra no crédito é controlado pela fatura.'
                        : actionTransaction.hasFinancialSplit
                        ? 'Para mudar o valor, refaça a divisão financeira.'
                        : null,
                  ),
                ),
                const SizedBox(height: 12),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.calendar_month_rounded),
                  title: const Text('Data'),
                  subtitle: Text(formatTransactionDate(selectedDate)),
                  onTap: () async {
                    final picked = await showDatePicker(
                      context: context,
                      initialDate: selectedDate,
                      firstDate: DateTime(2000),
                      lastDate: DateTime.now().add(const Duration(days: 3650)),
                    );
                    if (picked != null && dialogContext.mounted) {
                      setDialogState(() {
                        selectedDate = DateTime(
                          picked.year,
                          picked.month,
                          picked.day,
                          selectedDate.hour,
                          selectedDate.minute,
                        );
                      });
                    }
                  },
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: categoryController,
                  decoration: const InputDecoration(labelText: 'Categoria'),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: subcategoryController,
                  decoration: const InputDecoration(labelText: 'Subcategoria'),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: notesController,
                  minLines: 2,
                  maxLines: 4,
                  decoration: const InputDecoration(labelText: 'Observações'),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Cancelar'),
            ),
            FilledButton(
              onPressed: () {
                Navigator.pop(
                  dialogContext,
                  _TransactionEditDraft(
                    description: descriptionController.text,
                    value: valueController.text,
                    date: selectedDate,
                    category: categoryController.text,
                    subcategory: subcategoryController.text,
                    notes: notesController.text,
                  ),
                );
              },
              child: const Text('Salvar'),
            ),
          ],
        ),
      ),
    );

    await Future<void>.delayed(const Duration(milliseconds: 320));
    descriptionController.dispose();
    valueController.dispose();
    categoryController.dispose();
    subcategoryController.dispose();
    notesController.dispose();

    if (draft == null || !mounted) return;
    final value = double.tryParse(
      draft.value.trim().replaceAll('.', '').replaceAll(',', '.'),
    );
    if (value == null || value <= 0 || draft.description.trim().isEmpty) {
      showTransactionMessage('Confira descrição e valor.');
      return;
    }

    final recurringScope = actionTransaction.isRecurring
        ? await _chooseRecurringEditScope()
        : null;
    if (!mounted || (actionTransaction.isRecurring && recurringScope == null)) {
      return;
    }

    setState(() => processingTransaction = true);
    try {
      final updated = actionTransaction.isRecurring
          ? await _maintenanceService.updateRecurringOccurrence(
              original: actionTransaction,
              occurrenceDate:
                  recurrenceOccurrenceDate ?? actionTransaction.date,
              scope: recurringScope!,
              description: draft.description,
              value: value,
              date: draft.date,
              category: draft.category,
              subcategory: draft.subcategory,
              notes: draft.notes,
            )
          : await _maintenanceService.updateTransaction(
              original: actionTransaction,
              description: draft.description,
              value: value,
              date: draft.date,
              category: draft.category,
              subcategory: draft.subcategory,
              notes: draft.notes,
            );
      if (!mounted) return;
      setState(() {
        actionTransaction = updated;
        processingTransaction = false;
      });
      Navigator.pop(context, TransactionDetailResult.updated(updated));
    } catch (error) {
      if (!mounted) return;
      setState(() => processingTransaction = false);
      showTransactionMessage(
        error
            .toString()
            .replaceFirst('Bad state: ', '')
            .replaceFirst('Invalid argument(s): ', '')
            .replaceFirst('Exception: ', ''),
      );
    }
  }

  Future<void> deleteTransaction() async {
    if (processingTransaction) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Excluir transação?'),
        content: Text(
          '“${actionTransaction.description}” será removida do histórico. '
          'Se ela já movimentou saldo, o valor será estornado automaticamente.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Excluir'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => processingTransaction = true);
    try {
      await _maintenanceService.deleteTransaction(actionTransaction);
      if (!mounted) return;
      Navigator.pop(context, const TransactionDetailResult.deleted());
    } catch (error) {
      if (!mounted) return;
      setState(() => processingTransaction = false);
      showTransactionMessage(
        error
            .toString()
            .replaceFirst('Bad state: ', '')
            .replaceFirst('Invalid argument(s): ', '')
            .replaceFirst('Exception: ', ''),
      );
    }
  }
}

class _TransactionEditDraft {
  final String description;
  final String value;
  final DateTime date;
  final String category;
  final String subcategory;
  final String notes;

  const _TransactionEditDraft({
    required this.description,
    required this.value,
    required this.date,
    required this.category,
    required this.subcategory,
    required this.notes,
  });
}
