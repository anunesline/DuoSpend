import 'package:flutter/material.dart';

import '../../finances/data/financial_accounts_repository.dart';
import '../../goals/domain/models/savings_goal.dart';
import '../../home/data/models/wallet_model.dart';
import 'controllers/wallet_details_controller.dart';
import 'pages/wallet_details_page.dart';

Future<void> openWalletDetails(
  BuildContext context, {
  required WalletModel wallet,
  List<WalletModel> individualWallets = const [],
  String? currentUserId,
  Future<void> Function()? onAdd,
  Future<void> Function()? onRoutines,
  Future<WalletDetailsData> Function(WalletModel)? dataLoader,
  Future<List<SavingsGoal>> Function(String)? goalsLoader,
  FinancialAccountsRepository? accountsRepository,
  bool valuesVisible = true,
  VoidCallback? onHome,
  VoidCallback? onFinance,
}) async {
  await Navigator.of(context).push<void>(
    MaterialPageRoute<void>(
      builder: (_) => WalletDetailsPage(
        wallet: wallet,
        individualWallets: individualWallets,
        currentUserId: currentUserId,
        onAdd: onAdd,
        onRoutines: onRoutines,
        dataLoader: dataLoader,
        goalsLoader: goalsLoader,
        accountsRepository: accountsRepository,
        valuesVisible: valuesVisible,
        onHome: onHome,
        onFinance: onFinance,
      ),
    ),
  );
}
