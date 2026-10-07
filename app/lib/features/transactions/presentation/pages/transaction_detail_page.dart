import 'package:flutter/material.dart';
import 'package:firebase_auth/firebase_auth.dart';

import '../../../../core/design_system/duo_card.dart';
import '../../../../core/design_system/duo_colors.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../data/models/transaction_model.dart';
import 'transaction_detail_actions.dart';
export 'transaction_detail_actions.dart' show TransactionDetailResult;
import '../transaction_timestamp_presentation.dart';
import '../../../auth/data/repositories/user_repository.dart';
import '../../../home/data/repositories/wallet_repository.dart';
import '../../../home/presentation/widgets/orbit_home_primitives.dart';
import '../../../consumption/application/purchase_consumption_loader.dart';
import 'purchase_detail_page.dart';
import '../../data/repositories/firebase_purchase_repository.dart';

class TransactionDetailPage extends StatefulWidget {
  final TransactionModel transaction;
  final DateTime? recurrenceOccurrenceDate;

  const TransactionDetailPage({
    super.key,
    required this.transaction,
    this.recurrenceOccurrenceDate,
  });

  @override
  State<TransactionDetailPage> createState() => _TransactionDetailPageState();
}

class _TransactionDetailPageState extends State<TransactionDetailPage>
    with TransactionDetailActions<TransactionDetailPage> {
  late TransactionModel _transaction;
  @override
  TransactionModel get actionTransaction => _transaction;
  @override
  set actionTransaction(TransactionModel value) => _transaction = value;
  @override
  DateTime? get recurrenceOccurrenceDate => widget.recurrenceOccurrenceDate;

  @override
  void initState() {
    super.initState();
    _transaction = widget.transaction;
  }

  bool get _isIncome => _transaction.type == 'income';

  String get _formattedValue {
    final prefix = _isIncome ? '+' : '-';
    return '$prefix R\$ ${_transaction.value.toStringAsFixed(2).replaceAll('.', ',')}';
  }

  String _formatDate(DateTime value) {
    final day = value.day.toString().padLeft(2, '0');
    final month = value.month.toString().padLeft(2, '0');
    return '$day/$month/${value.year}';
  }

  String _formatTime(DateTime value) {
    final hour = value.hour.toString().padLeft(2, '0');
    final minute = value.minute.toString().padLeft(2, '0');
    return '$hour:$minute';
  }

  String _formatDateTime(DateTime value) =>
      '${_formatDate(value)} às ${_formatTime(value)}';

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(message), behavior: SnackBarBehavior.floating),
      );
  }

  Future<void> _openConsumption() async {
    if (processingTransaction) return;
    final userId = FirebaseAuth.instance.currentUser?.uid;
    if (userId == null) return;
    setState(() => processingTransaction = true);
    try {
      final repository = FirebasePurchaseRepository();
      final data = await PurchaseConsumptionLoader(
        purchases: repository,
        wallets: WalletRepository(),
        users: UserRepository(),
      ).load(transaction: _transaction, currentUserId: userId);
      if (!mounted) return;
      final result = await Navigator.of(context).push<TransactionDetailResult>(
        MaterialPageRoute(
          builder: (_) => PurchaseDetailPage(
            transaction: _transaction,
            data: data,
            repository: repository,
          ),
        ),
      );
      if (mounted && result != null) Navigator.pop(context, result);
    } catch (error) {
      if (!mounted) return;
      _showMessage(
        error is StateError
            ? error.message.toString()
            : 'Não foi possível abrir o consumo desta compra. Tente novamente.',
      );
    } finally {
      if (mounted) setState(() => processingTransaction = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: DuoColors.background,
      appBar: AppBar(title: const Text('Detalhes'), centerTitle: true),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(AppSpacing.lg),
          children: [
            Text(
              _transaction.description,
              style: const TextStyle(
                color: DuoColors.textPrimary,
                fontSize: 28,
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            Text(
              _formattedValue,
              style: TextStyle(
                fontSize: 32,
                fontWeight: FontWeight.bold,
                color: _isIncome ? OrbitHomeTokens.green : OrbitHomeTokens.red,
              ),
            ),
            const SizedBox(height: AppSpacing.xl),
            DuoCard(
              child: Column(
                children: [
                  _DetailRow(
                    icon: Icons.swap_vert,
                    label: 'Tipo',
                    value: _isIncome ? 'Receita' : 'Despesa',
                  ),
                  const Divider(),
                  _DetailRow(
                    icon: _transaction.isFinanciallySettled
                        ? Icons.check_circle_outline_rounded
                        : Icons.schedule_rounded,
                    label: 'Estado financeiro',
                    value: _transaction.financialStatusLabel,
                  ),
                  const Divider(),
                  _DetailRow(
                    icon: Icons.calendar_today,
                    label: 'Data prevista',
                    value: _formatDate(_transaction.date),
                  ),
                  const Divider(),
                  _DetailRow(
                    icon: Icons.access_time,
                    label: 'Incluída em',
                    value: _formatDateTime(
                      localTransactionTimestamp(_transaction.createdAt),
                    ),
                  ),
                  if (_transaction.financialSettledAt != null) ...[
                    const Divider(),
                    _DetailRow(
                      icon: Icons.check_circle_outline_rounded,
                      label: 'Liquidada em',
                      value: _formatDateTime(
                        localTransactionTimestamp(
                          _transaction.financialSettledAt!,
                        ),
                      ),
                    ),
                  ],
                  const Divider(),
                  _DetailRow(
                    icon: Icons.category_outlined,
                    label: 'Categoria',
                    value: _transaction.subcategory.isEmpty
                        ? _transaction.category
                        : '${_transaction.category} • ${_transaction.subcategory}',
                  ),
                  if ((_transaction.notes ?? '').trim().isNotEmpty) ...[
                    const Divider(),
                    _DetailRow(
                      icon: Icons.notes_rounded,
                      label: 'Observações',
                      value: _transaction.notes!,
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: AppSpacing.xl),
            if (!_isIncome && _transaction.items.isNotEmpty) ...[
              OutlinedButton.icon(
                key: const ValueKey('open-purchase-consumption'),
                onPressed: processingTransaction ? null : _openConsumption,
                icon: const Icon(Icons.people_outline_rounded),
                label: const Text('Consumo por item'),
              ),
              const SizedBox(height: AppSpacing.md),
            ],
            FilledButton.icon(
              onPressed: processingTransaction ? null : editTransaction,
              icon: const Icon(Icons.edit_rounded),
              label: const Text('Editar transação'),
            ),
            const SizedBox(height: AppSpacing.sm),
            OutlinedButton.icon(
              onPressed: processingTransaction ? null : deleteTransaction,
              icon: processingTransaction
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.delete_outline_rounded),
              label: const Text('Excluir transação'),
            ),
          ],
        ),
      ),
    );
  }
}

class _DetailRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;

  const _DetailRow({
    required this.icon,
    required this.label,
    required this.value,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 20, color: DuoColors.primaryLight),
          const SizedBox(width: AppSpacing.md),
          Text(label, style: const TextStyle(color: DuoColors.textSecondary)),
          const SizedBox(width: 16),
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.end,
              style: const TextStyle(
                color: DuoColors.textPrimary,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
