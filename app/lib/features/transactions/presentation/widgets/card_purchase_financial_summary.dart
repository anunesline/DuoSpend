import 'package:flutter/material.dart';

import '../../data/models/transaction_model.dart';

class CardPurchaseFinancialSummary extends StatelessWidget {
  const CardPurchaseFinancialSummary({
    super.key,
    required this.transaction,
    required this.memberNames,
  });

  final TransactionModel transaction;
  final Map<String, String> memberNames;

  @override
  Widget build(BuildContext context) {
    if (transaction.cardUsedByMemberId == null &&
        transaction.responsibilityStatus != 'pendingOwnerDefinition') {
      return const SizedBox.shrink();
    }
    final cardUser = transaction.cardUsedByMemberId;
    final payer = transaction.paidByMemberId;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 12),
        const Divider(height: 1),
        const SizedBox(height: 10),
        if (cardUser != null)
          Text(
            'Usou o cartão: ${memberNames[cardUser] ?? 'Membro autorizado'}',
            style: const TextStyle(fontSize: 12),
          ),
        if (payer != null)
          Text(
            'Responsável pela fatura: ${memberNames[payer] ?? 'Titular do cartão'}',
            style: const TextStyle(fontSize: 12),
          ),
        if (transaction.responsibilityStatus == 'pendingOwnerDefinition') ...[
          const SizedBox(height: 8),
          const Row(
            children: [
              Icon(Icons.schedule_rounded, size: 18, color: Color(0xFFDEA256)),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Aguardando o titular definir as responsabilidades. '
                  'A compra já está na fatura, sem divisão automática.',
                  style: TextStyle(fontSize: 12),
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }
}
