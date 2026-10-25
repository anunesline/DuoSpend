import 'package:flutter/material.dart';
import 'package:firebase_auth/firebase_auth.dart';
import '../../data/models/transaction_model.dart';
import '../../domain/services/transaction_maintenance_service.dart';
import '../../../../shared/knowledge/taxonomy/duo_taxonomy.dart';
import '../../../../shared/knowledge/taxonomy/taxonomy_item.dart';
import '../../../home/data/models/wallet_model.dart';
import '../../../home/data/repositories/wallet_repository.dart';
import '../../data/repositories/transaction_repository.dart';
import '../../../auth/data/repositories/user_repository.dart';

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
  TransactionMaintenanceService? _defaultMaintenanceService;
  TransactionMaintenanceService? get injectedMaintenanceService => null;
  TransactionMaintenanceService get maintenanceService =>
      injectedMaintenanceService ??
      (_defaultMaintenanceService ??= TransactionMaintenanceService());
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

  Future<TaxonomyItem?> _chooseTaxonomyItem({
    required String title,
    required List<TaxonomyItem> items,
    required TaxonomyItem? selected,
  }) async {
    var query = '';
    return showDialog<TaxonomyItem>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setState) {
          final normalized = query.trim().toLowerCase();
          final filtered = items
              .where((item) => item.name.toLowerCase().contains(normalized))
              .toList(growable: false);
          return AlertDialog(
            title: Text(title),
            content: SizedBox(
              width: double.maxFinite,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    autofocus: true,
                    decoration: const InputDecoration(
                      labelText: 'Pesquisar',
                      prefixIcon: Icon(Icons.search),
                    ),
                    onChanged: (value) => setState(() => query = value),
                  ),
                  const SizedBox(height: 8),
                  Flexible(
                    child: filtered.isEmpty
                        ? const Center(child: Text('Nenhuma opção encontrada.'))
                        : ListView.builder(
                            shrinkWrap: true,
                            itemCount: filtered.length,
                            itemBuilder: (_, index) {
                              final item = filtered[index];
                              return ListTile(
                                leading: Text(item.icon),
                                title: Text(item.name),
                                trailing: item.id == selected?.id
                                    ? const Icon(Icons.check)
                                    : null,
                                onTap: () => Navigator.pop(dialogContext, item),
                              );
                            },
                          ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('Cancelar'),
              ),
            ],
          );
        },
      ),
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
    final notesController = TextEditingController(
      text: actionTransaction.notes ?? '',
    );
    var selectedDate = actionTransaction.date;
    TaxonomyItem selectedCategory = DuoTaxonomy.items.firstWhere(
      (item) =>
          DuoTaxonomy.canonicalCategory(item.name) ==
          DuoTaxonomy.canonicalCategory(actionTransaction.category),
      orElse: () => DuoTaxonomy.items.first,
    );
    TaxonomyItem? selectedSubcategory;
    for (final item in selectedCategory.children) {
      if (item.name.trim().toLowerCase() ==
          actionTransaction.subcategory.trim().toLowerCase()) {
        selectedSubcategory = item;
        break;
      }
    }
    final contextLabel =
        actionTransaction.isSharedExpense ||
            actionTransaction.purchaseFor == 'both'
        ? 'Nós'
        : 'Eu';
    final originalContextLabel = contextLabel;
    final paymentLabel = switch (actionTransaction.paymentMethod) {
      'creditCard' => 'Cartão de crédito',
      'debitCard' => 'Débito',
      'pix' => 'Pix',
      'cash' => 'Dinheiro',
      _ => 'Não informado',
    };
    final userId = FirebaseAuth.instance.currentUser?.uid;
    final availableWallets = userId == null
        ? <WalletModel>[]
        : await WalletRepository().getAllUserWallets();
    final authorizedWallets = availableWallets
        .where(
          (wallet) => wallet.isShared
              ? wallet.hasMember(userId!)
              : wallet.isOwner(userId!),
        )
        .toList(growable: false);
    final memberNames = userId == null
        ? const <String, UserProfileSummary>{}
        : await UserRepository().getUserProfileSummaries(
            authorizedWallets.expand((wallet) => wallet.memberIds),
          );
    if (!mounted) {
      descriptionController.dispose();
      valueController.dispose();
      notesController.dispose();
      return;
    }
    var selectedWallet = authorizedWallets
        .where((wallet) => wallet.id == actionTransaction.walletId)
        .firstOrNull;
    var selectedContext = selectedWallet?.isShared == true ? 'Nós' : 'Eu';
    final editsPlannedPayer = !actionTransaction.isFinanciallySettled;
    var selectedPayer = editsPlannedPayer
        ? actionTransaction.plannedPayerMemberId
        : actionTransaction.paidByMemberId;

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
                DropdownButtonFormField<String>(
                  initialValue: selectedWallet?.id,
                  decoration: const InputDecoration(labelText: 'Carteira'),
                  items: authorizedWallets
                      .map(
                        (wallet) => DropdownMenuItem(
                          value: wallet.id,
                          child: Text(wallet.name),
                        ),
                      )
                      .toList(growable: false),
                  onChanged: authorizedWallets.isEmpty
                      ? null
                      : (value) => setDialogState(() {
                          selectedWallet = authorizedWallets
                              .where((wallet) => wallet.id == value)
                              .firstOrNull;
                          selectedContext = selectedWallet?.isShared == true
                              ? 'Nós'
                              : 'Eu';
                          selectedPayer =
                              selectedWallet?.memberIds.contains(
                                    selectedPayer,
                                  ) ==
                                  true
                              ? selectedPayer
                              : selectedWallet?.ownerId;
                        }),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: selectedContext,
                  decoration: const InputDecoration(labelText: 'Contexto'),
                  items: const [
                    DropdownMenuItem(value: 'Eu', child: Text('Eu')),
                    DropdownMenuItem(value: 'Nós', child: Text('Nós')),
                  ],
                  onChanged: authorizedWallets.isEmpty
                      ? null
                      : (value) => setDialogState(() {
                          selectedContext = value ?? selectedContext;
                        }),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: selectedPayer,
                  decoration: InputDecoration(
                    labelText: editsPlannedPayer
                        ? 'Responsável previsto'
                        : 'Quem pagou',
                  ),
                  items: selectedWallet == null
                      ? const []
                      : selectedWallet!.memberIds
                            .map(
                              (memberId) => DropdownMenuItem(
                                value: memberId,
                                child: Text(
                                  memberNames[memberId]?.displayName ??
                                      'Membro do casal',
                                ),
                              ),
                            )
                            .toList(growable: false),
                  onChanged: selectedWallet == null
                      ? null
                      : (value) => setDialogState(() => selectedPayer = value),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: paymentLabel,
                  decoration: const InputDecoration(
                    labelText: 'Meio de pagamento e origem financeira',
                  ),
                  items: [
                    DropdownMenuItem(
                      value: paymentLabel,
                      child: Text(
                        '$paymentLabel · ${actionTransaction.paymentSourceId ?? 'Não informada'}',
                      ),
                    ),
                  ],
                  onChanged: null,
                ),
                const SizedBox(height: 8),
                const Text(
                  'Carteira, contexto, pagador e modalidade financeira permanecem bloqueados neste fluxo até a camada financeira suportar a alteração com segurança.',
                  style: TextStyle(fontSize: 12),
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
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Text(selectedCategory.icon),
                  title: const Text('Categoria'),
                  subtitle: Text(selectedCategory.name),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () async {
                    final result = await _chooseTaxonomyItem(
                      title: 'Selecionar categoria',
                      items: DuoTaxonomy.items,
                      selected: selectedCategory,
                    );
                    if (result != null && dialogContext.mounted) {
                      setDialogState(() {
                        selectedCategory = result;
                        if (!selectedCategory.children.any(
                          (item) => item.id == selectedSubcategory?.id,
                        )) {
                          selectedSubcategory = null;
                        }
                      });
                    }
                  },
                ),
                const SizedBox(height: 12),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.sell_outlined),
                  title: const Text('Subcategoria'),
                  subtitle: Text(
                    selectedSubcategory?.name ??
                        (selectedCategory.children.isEmpty
                            ? 'Nenhuma subcategoria disponível'
                            : 'Selecionar subcategoria'),
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  enabled: selectedCategory.children.isNotEmpty,
                  onTap: selectedCategory.children.isEmpty
                      ? null
                      : () async {
                          final result = await _chooseTaxonomyItem(
                            title: 'Selecionar subcategoria',
                            items: selectedCategory.children,
                            selected: selectedSubcategory,
                          );
                          if (result != null && dialogContext.mounted) {
                            setDialogState(() => selectedSubcategory = result);
                          }
                        },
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
                    category: selectedCategory.name,
                    subcategory:
                        selectedSubcategory?.name ?? 'Sem subcategoria',
                    notes: notesController.text,
                    walletId: selectedWallet?.id,
                    contextLabel: selectedContext,
                    payerMemberId: selectedPayer,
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
    notesController.dispose();

    if (draft == null || !mounted) return;
    final value = double.tryParse(
      draft.value.trim().replaceAll('.', '').replaceAll(',', '.'),
    );
    if (value == null || value <= 0 || draft.description.trim().isEmpty) {
      showTransactionMessage('Confira descrição e valor.');
      return;
    }
    final originalContext = actionTransaction.walletId.trim();
    final contextChanged = draft.contextLabel != originalContextLabel;
    if (contextChanged && draft.walletId == originalContext) {
      showTransactionMessage(
        'Alterar Eu/Nós exige migração da transação e ainda não está disponível.',
      );
      return;
    }
    final originalPayer = editsPlannedPayer
        ? actionTransaction.plannedPayerMemberId
        : actionTransaction.paidByMemberId;
    final payerChanged = draft.payerMemberId != originalPayer;
    if (payerChanged &&
        (actionTransaction.isFinanciallySettled ||
            actionTransaction.paymentMethod == 'creditCard')) {
      showTransactionMessage(
        'Trocar o pagador de uma transação já efetivada exige rastreabilidade financeira.',
      );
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
          ? await maintenanceService.updateRecurringOccurrence(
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
          : await maintenanceService.updateTransaction(
              original: actionTransaction,
              description: draft.description,
              value: value,
              date: draft.date,
              category: draft.category,
              subcategory: draft.subcategory,
              notes: draft.notes,
            );
      var finalTransaction = updated;
      if (draft.walletId != null && draft.walletId != originalContext) {
        finalTransaction = await maintenanceService.migrateTransactionWallet(
          original: finalTransaction,
          destinationWallet: authorizedWallets.firstWhere(
            (wallet) => wallet.id == draft.walletId,
          ),
        );
      }
      if (payerChanged) {
        if (draft.payerMemberId == null) {
          throw StateError('Informe o responsável pelo pagamento.');
        }
        if (editsPlannedPayer) {
          finalTransaction = await maintenanceService.updatePlannedPayer(
            original: finalTransaction,
            plannedPayerMemberId: draft.payerMemberId!,
          );
        } else {
          if (finalTransaction.paymentSourceId == null ||
              finalTransaction.paymentSourceId!.trim().isEmpty) {
            throw StateError(
              'A origem financeira atual não é válida para trocar o pagador.',
            );
          }
          finalTransaction = await maintenanceService.updateFinancialAssignment(
            original: finalTransaction,
            payerMemberId: draft.payerMemberId!,
            financialWalletId: finalTransaction.paymentSourceId!,
          );
        }
      }
      if (!mounted) return;
      setState(() {
        actionTransaction = finalTransaction;
        processingTransaction = false;
      });
      Navigator.pop(context, TransactionDetailResult.updated(finalTransaction));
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

  Future<void> reverseTransaction() async {
    if (processingTransaction) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Estornar transação?'),
        content: Text(
          '“${actionTransaction.description}” continuará no histórico como estornada. '
          'O Orbit vai registrar a reversão financeira e impedir que ela seja aplicada duas vezes. '
          'Se a compra estiver em uma fatura já paga, será necessário tratar o reembolso separadamente.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Estornar'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => processingTransaction = true);
    try {
      final wallets = await WalletRepository().getAllUserWallets();
      final wallet = wallets.where((item) => item.id == actionTransaction.walletId).firstOrNull;
      if (wallet == null) {
        throw StateError('Não foi possível localizar a carteira da transação.');
      }
      final reversed = await TransactionRepository().reverseSettledTransaction(
        transaction: actionTransaction,
        transactionWallet: wallet,
      );
      if (!mounted) return;
      setState(() {
        actionTransaction = reversed;
        processingTransaction = false;
      });
      Navigator.pop(context, TransactionDetailResult.updated(reversed));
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
    if (actionTransaction.isFinanciallySettled ||
        actionTransaction.isSettledByInvoice ||
        actionTransaction.isFinanciallyReversed) {
      showTransactionMessage('Transações com impacto financeiro não podem ser excluídas. Use o estorno quando permitido.');
      return;
    }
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
      await maintenanceService.deleteTransaction(actionTransaction);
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
  final String? walletId;
  final String contextLabel;
  final String? payerMemberId;

  const _TransactionEditDraft({
    required this.description,
    required this.value,
    required this.date,
    required this.category,
    required this.subcategory,
    required this.notes,
    required this.walletId,
    required this.contextLabel,
    required this.payerMemberId,
  });
}
