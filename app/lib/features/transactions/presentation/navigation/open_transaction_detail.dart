import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import '../../../auth/data/repositories/user_repository.dart';
import '../../../consumption/application/purchase_consumption_loader.dart';
import '../../../home/data/repositories/wallet_repository.dart';
import '../../data/models/transaction_model.dart';
import '../../data/repositories/firebase_purchase_repository.dart';
import '../../domain/purchase/repositories/purchase_repository.dart';
import '../pages/purchase_detail_page.dart';
import '../pages/transaction_detail_actions.dart';

Future<TransactionDetailResult?> openTransactionDetail(
  BuildContext context, {
  required TransactionModel transaction,
  String? currentUserId,
  PurchaseConsumptionLoader? loader,
  PurchaseRepository? repository,
  DateTime? recurrenceOccurrenceDate,
}) async {
  final userId = currentUserId ?? FirebaseAuth.instance.currentUser?.uid;
  if (userId == null || userId.trim().isEmpty) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Entre na sua conta para abrir a compra.')),
    );
    return null;
  }
  final purchaseRepository =
      repository ?? loader?.purchases ?? FirebasePurchaseRepository();
  final detailLoader =
      loader ??
      PurchaseConsumptionLoader(
        purchases: purchaseRepository,
        wallets: WalletRepository(),
        users: UserRepository(),
      );
  try {
    final data = await detailLoader.loadForDetail(
      transaction: transaction,
      currentUserId: userId,
    );
    if (!context.mounted) return null;
    return Navigator.of(context).push<TransactionDetailResult>(
      MaterialPageRoute(
        builder: (_) => PurchaseDetailPage(
          transaction: transaction,
          data: data,
          repository: purchaseRepository,
          recurrenceOccurrenceDate: recurrenceOccurrenceDate,
        ),
      ),
    );
  } catch (error) {
    if (!context.mounted) return null;
    final message = error
        .toString()
        .replaceFirst('Bad state: ', '')
        .replaceFirst('StateError: ', '');
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
    return null;
  }
}
