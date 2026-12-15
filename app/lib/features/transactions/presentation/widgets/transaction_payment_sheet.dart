import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import '../../../../core/theme/app_spacing.dart';
import '../../../auth/data/repositories/user_repository.dart';
import '../../../home/data/models/credit_card_model.dart';
import '../../../home/data/models/wallet_model.dart';
import '../../../home/data/repositories/credit_card_repository.dart';
import '../../../home/data/repositories/wallet_repository.dart';
import '../../data/models/transaction_model.dart';
import '../../data/repositories/transaction_repository.dart';
import '../../domain/financial_split/financial_split_rules.dart';
import '../../domain/services/transaction_maintenance_service.dart';
import '../../domain/services/transaction_payment_request_notification_service.dart';

enum TransactionPaymentMethod {
  pix('Pix', Icons.pix_rounded),
  debit('Débito', Icons.credit_card_rounded),
  credit('Crédito', Icons.receipt_long_rounded),
  benefit('VR/benefício', Icons.card_giftcard_rounded),
  cash('Dinheiro', Icons.payments_outlined),
  other('Outro', Icons.more_horiz_rounded);

  const TransactionPaymentMethod(this.label, this.icon);
  final String label;
  final IconData icon;
}

class TransactionPaymentResources {
  const TransactionPaymentResources({
    required this.currentUserId,
    required this.transactionWallet,
    required this.personalWallets,
    required this.cards,
    required this.memberNames,
  });

  final String currentUserId;
  final WalletModel transactionWallet;
  final List<WalletModel> personalWallets;
  final List<CreditCardModel> cards;
  final Map<String, UserProfileSummary> memberNames;
}

class TransactionPaymentSelection {
  const TransactionPaymentSelection({
    required this.payerMemberId,
    required this.method,
    required this.sourceId,
    required this.settledAt,
  });

  final String payerMemberId;
  final TransactionPaymentMethod method;
  final String sourceId;
  final DateTime settledAt;
}

typedef TransactionPaymentResourcesLoader =
    Future<TransactionPaymentResources> Function(TransactionModel transaction);
typedef TransactionPaymentSubmit =
    Future<TransactionModel> Function(
      TransactionModel transaction,
      TransactionPaymentResources resources,
      TransactionPaymentSelection selection,
    );
typedef TransactionPaymentContextUpdater =
    Future<TransactionModel> Function(
      TransactionModel transaction,
      String purchaseFor,
    );
typedef TransactionPartnerPaymentRequest =
    Future<TransactionModel> Function(
      TransactionModel transaction,
      TransactionPaymentResources resources,
      String plannedPayerMemberId,
    );

class TransactionPaymentCoordinator {
  TransactionPaymentCoordinator({
    FirebaseAuth? auth,
    WalletRepository? wallets,
    CreditCardRepository? cards,
    TransactionRepository? transactions,
    UserRepository? users,
    TransactionMaintenanceService? maintenance,
    TransactionPaymentRequestNotificationService? paymentRequests,
  }) : _auth = auth ?? FirebaseAuth.instance,
       _wallets = wallets ?? WalletRepository(),
       _cards = cards ?? CreditCardRepository(),
       _transactions = transactions ?? TransactionRepository(),
       _users = users ?? UserRepository(),
       _maintenance = maintenance ?? TransactionMaintenanceService(),
       _paymentRequests =
           paymentRequests ?? TransactionPaymentRequestNotificationService();

  final FirebaseAuth _auth;
  final WalletRepository _wallets;
  final CreditCardRepository _cards;
  final TransactionRepository _transactions;
  final UserRepository _users;
  final TransactionMaintenanceService _maintenance;
  final TransactionPaymentRequestNotificationService _paymentRequests;

  Future<TransactionPaymentResources> load(TransactionModel transaction) async {
    final userId = _auth.currentUser?.uid.trim() ?? '';
    if (userId.isEmpty) throw StateError('É necessário estar autenticado.');
    final transactionWallet = await _wallets.getWalletById(
      transaction.walletId,
    );
    if (transactionWallet == null || !transactionWallet.hasMember(userId)) {
      throw StateError('Carteira da transação indisponível.');
    }
    final allWallets = await _wallets.getAllUserWallets();
    final personalWallets = allWallets
        .where((wallet) => wallet.isIndividual && wallet.isOwner(userId))
        .toList(growable: false);
    final cards = await _cards.getEligibleCards(
      wallet: transactionWallet,
      currentUserId: userId,
    );
    final names = await _users.getWalletProfileSummaries(
      transactionWallet, transactionWallet.memberIds,
    );
    return TransactionPaymentResources(
      currentUserId: userId,
      transactionWallet: transactionWallet,
      personalWallets: personalWallets,
      cards: cards,
      memberNames: names,
    );
  }

  Future<TransactionModel> settle(
    TransactionModel transaction,
    TransactionPaymentResources resources,
    TransactionPaymentSelection selection,
  ) async {
    if (selection.method == TransactionPaymentMethod.benefit) {
      final card = await _cards.getAuthorizedCardById(
        cardId: selection.sourceId,
        transactionWallet: resources.transactionWallet,
      );
      if (card == null ||
          !card.isBalance ||
          card.ownerMemberId != selection.payerMemberId) {
        throw StateError('Cartão de benefício não autorizado.');
      }
      final settled = transaction.copyWith(
        paidByMemberId: card.ownerMemberId,
        paymentMethod: 'creditCard',
        paymentSourceId: card.id,
        financialStatus: 'settled',
        financialSettledAt: selection.settledAt,
      );
      await _cards.registerBalancePurchase(
        cardId: card.id,
        transactionModel: settled,
        transactionWallet: resources.transactionWallet,
      );
      return settled;
    }
    if (selection.method == TransactionPaymentMethod.credit) {
      final card = await _cards.getAuthorizedCardById(
        cardId: selection.sourceId,
        transactionWallet: resources.transactionWallet,
      );
      if (card == null ||
          !card.isCredit ||
          card.ownerMemberId != resources.currentUserId ||
          selection.payerMemberId != resources.currentUserId) {
        throw StateError(
          'Compras no crédito só podem ser lançadas pelo titular do cartão.',
        );
      }
      final invoiced = transaction.copyWith(
        paidByMemberId: resources.currentUserId,
        paymentMethod: 'creditCard',
        paymentSourceId: card.id,
        financialStatus: 'invoice',
        clearFinancialSettledAt: true,
      );
      await _cards.registerPurchase(
        cardId: card.id,
        transactionModel: invoiced,
        transactionWallet: resources.transactionWallet,
      );
      return invoiced;
    }
    if (selection.payerMemberId != resources.currentUserId) {
      throw StateError(
        'Você só pode movimentar suas próprias contas. O responsável indicado deve acessar a transação para pagar.',
      );
    }
    final wallet = resources.personalWallets
        .where((item) => item.id == selection.sourceId)
        .firstOrNull;
    if (wallet == null || !wallet.isOwner(resources.currentUserId)) {
      throw StateError('Conta própria não autorizada.');
    }
    return _transactions.settleFinancialObligation(
      obligation: transaction,
      transactionWallet: resources.transactionWallet,
      financialWallet: wallet,
      settledAt: selection.settledAt,
    );
  }

  Future<TransactionModel> updatePurchaseContext(
    TransactionModel transaction,
    String purchaseFor,
  ) => _maintenance.updatePurchaseContext(
    original: transaction,
    purchaseFor: purchaseFor,
  );

  Future<TransactionModel> requestPartnerPayment(
    TransactionModel transaction,
    TransactionPaymentResources resources,
    String plannedPayerMemberId,
  ) async {
    final recipient = plannedPayerMemberId.trim();
    if (!resources.transactionWallet.isShared ||
        recipient.isEmpty ||
        recipient == resources.currentUserId ||
        !resources.transactionWallet.hasMember(recipient)) {
      throw StateError(
        'Escolha outro membro da carteira Nós para solicitar o pagamento.',
      );
    }
    if (!transaction.isFinanciallyPending) {
      throw StateError(
        'Somente transações pendentes podem solicitar pagamento.',
      );
    }
    final updated = await _maintenance.updatePlannedPayer(
      original: transaction,
      plannedPayerMemberId: recipient,
    );
    await _paymentRequests.notifyPartner(
      transaction: updated,
      recipientUserId: recipient,
    );
    return updated;
  }
}

class TransactionPaymentSheet extends StatefulWidget {
  const TransactionPaymentSheet({
    super.key,
    required this.transaction,
    required this.loadResources,
    required this.submit,
    this.updateContext,
    this.requestPartnerPayment,
  });

  final TransactionModel transaction;
  final TransactionPaymentResourcesLoader loadResources;
  final TransactionPaymentSubmit submit;
  final TransactionPaymentContextUpdater? updateContext;
  final TransactionPartnerPaymentRequest? requestPartnerPayment;

  static Future<TransactionModel?> show(
    BuildContext context, {
    required TransactionModel transaction,
    TransactionPaymentResourcesLoader? loadResources,
    TransactionPaymentSubmit? submit,
    TransactionPaymentContextUpdater? updateContext,
    TransactionPartnerPaymentRequest? requestPartnerPayment,
  }) {
    TransactionPaymentCoordinator? coordinator;
    final effectiveLoader =
        loadResources ?? (coordinator ??= TransactionPaymentCoordinator()).load;
    final effectiveSubmit =
        submit ?? (coordinator ??= TransactionPaymentCoordinator()).settle;
    // Do not instantiate the Firebase-backed coordinator merely to show a
    // sheet whose collaborators were injected (notably widget tests). These
    // callbacks are reached only when the corresponding action is selected.
    final effectiveContextUpdater =
        updateContext ??
        (transaction, purchaseFor) =>
            (coordinator ??= TransactionPaymentCoordinator())
                .updatePurchaseContext(transaction, purchaseFor);
    final effectivePartnerRequest =
        requestPartnerPayment ??
        (transaction, resources, payerId) =>
            (coordinator ??= TransactionPaymentCoordinator())
                .requestPartnerPayment(transaction, resources, payerId);
    return showModalBottomSheet<TransactionModel>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => TransactionPaymentSheet(
        transaction: transaction,
        loadResources: effectiveLoader,
        submit: effectiveSubmit,
        updateContext: effectiveContextUpdater,
        requestPartnerPayment: effectivePartnerRequest,
      ),
    );
  }

  @override
  State<TransactionPaymentSheet> createState() =>
      _TransactionPaymentSheetState();
}

class _TransactionPaymentSheetState extends State<TransactionPaymentSheet> {
  late TransactionModel _transaction;
  TransactionPaymentResources? _resources;
  Object? _loadError;
  String? _payerId;
  TransactionPaymentMethod _method = TransactionPaymentMethod.pix;
  String? _sourceId;
  bool _sourceChosenByInstrument = false;
  DateTime _settledAt = DateTime.now();
  bool _processing = false;
  String? _submitError;

  @override
  void initState() {
    super.initState();
    _transaction = widget.transaction;
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loadError = null;
      _resources = null;
    });
    try {
      final resources = await widget.loadResources(_transaction);
      if (!mounted) return;
      setState(() {
        _resources = resources;
        _payerId = resources.currentUserId;
        _selectFirstCompatibleSource();
        _logInstrumentDiagnostics();
      });
    } catch (error) {
      if (mounted) setState(() => _loadError = error);
    }
  }

  List<WalletModel> get _compatibleWallets {
    final resources = _resources;
    if (resources == null || _payerId != resources.currentUserId) {
      return const [];
    }
    if (_method == TransactionPaymentMethod.credit ||
        _method == TransactionPaymentMethod.benefit) {
      return const [];
    }
    if (_method == TransactionPaymentMethod.cash) {
      return resources.personalWallets
          .where((wallet) => wallet.accountKind == AccountKind.cash)
          .toList(growable: false);
    }
    return resources.personalWallets
        .where((wallet) => wallet.accountKind != AccountKind.cash)
        .toList(growable: false);
  }

  List<CreditCardModel> get _compatibleCards {
    final resources = _resources;
    if (resources == null) return const [];
    return resources.cards
        .where((card) {
          if (!card.isActive || card.ownerMemberId != _payerId) return false;
          if (_method == TransactionPaymentMethod.benefit) {
            return card.isBalance;
          }
          if (_method == TransactionPaymentMethod.credit) {
            return card.isCredit &&
                card.ownerMemberId == resources.currentUserId;
          }
          return false;
        })
        .toList(growable: false);
  }

  void _selectFirstCompatibleSource() {
    final validIds = <String>{
      ..._compatibleWallets.map((item) => item.id),
      ..._compatibleCards.map((item) => item.id),
    };
    if (_sourceId != null && validIds.contains(_sourceId)) {
      return;
    }
    _sourceId = validIds.firstOrNull;
  }

  void _changePayer(String payerId) {
    setState(() {
      _payerId = payerId;
      _sourceId = null;
      _sourceChosenByInstrument = false;
      _submitError = null;
      _selectFirstCompatibleSource();
      _logInstrumentDiagnostics();
    });
  }

  bool get _isPartnerRequest {
    final resources = _resources;
    return resources != null &&
        _payerId != null &&
        _payerId != resources.currentUserId;
  }

  List<CreditCardModel> get _partnerBenefitCards {
    return _benefitInstruments;
  }

  List<CreditCardModel> get _benefitInstruments {
    final payerId = _payerId;
    if (payerId == null) return const [];
    return (_resources?.cards ?? const <CreditCardModel>[])
        .where((card) => card.isBalance && _canUseBalanceCard(card))
        .toList(growable: false);
  }

  bool _canUseBalanceCard(CreditCardModel card) {
    final resources = _resources;
    final payerId = _payerId;
    if (resources == null || payerId == null || !card.isActive) return false;
    if (card.ownerMemberId != payerId) return false;
    if (payerId == resources.currentUserId) return true;
    return resources.transactionWallet.isShared &&
        card.sharedWithHousehold &&
        resources.transactionWallet.hasMember(card.ownerMemberId);
  }

  List<CreditCardModel> get _creditInstruments {
    final resources = _resources;
    if (resources == null || _payerId != resources.currentUserId) {
      return const [];
    }
    return resources.cards
        .where(
          (card) =>
              card.isActive &&
              card.ownerMemberId == resources.currentUserId &&
              card.isCredit,
        )
        .toList(growable: false);
  }

  List<WalletModel> get _debitInstruments {
    final resources = _resources;
    if (resources == null || _payerId != resources.currentUserId) {
      return const [];
    }
    return resources.personalWallets
        .where((wallet) => wallet.accountKind != AccountKind.cash)
        .toList(growable: false);
  }

  Future<void> _changePurchaseContext(String purchaseFor) async {
    if (_processing || purchaseFor == _transaction.purchaseFor) return;
    final update = widget.updateContext;
    if (update == null) return;
    setState(() {
      _processing = true;
      _submitError = null;
    });
    try {
      final updated = await update(_transaction, purchaseFor);
      if (!mounted) return;
      setState(() {
        _transaction = updated;
        _processing = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _processing = false;
        _submitError = error.toString().replaceFirst('Bad state: ', '');
      });
    }
  }

  Future<void> _requestPartnerPayment() async {
    final resources = _resources;
    final payerId = _payerId;
    final request = widget.requestPartnerPayment;
    if (resources == null || payerId == null || request == null) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Solicitar pagamento ao parceiro'),
        content: Text(
          '${_nameFor(payerId)} receberá esta solicitação e poderá escolher a própria origem financeira.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Enviar solicitação'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _processing = true;
      _submitError = null;
    });
    try {
      final updated = await request(_transaction, resources, payerId);
      if (mounted) Navigator.pop(context, updated);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _processing = false;
        _submitError = error.toString().replaceFirst('Bad state: ', '');
      });
    }
  }

  void _changeMethod(TransactionPaymentMethod method) {
    setState(() {
      _method = method;
      _sourceId = null;
      _sourceChosenByInstrument = false;
      _submitError = null;
      _selectFirstCompatibleSource();
    });
  }

  void _selectInstrument(TransactionPaymentMethod method, String sourceId) {
    setState(() {
      _method = method;
      _sourceId = sourceId;
      _sourceChosenByInstrument = true;
      _submitError = null;
    });
  }

  void _logInstrumentDiagnostics() {
    assert(() {
      final resources = _resources;
      if (resources == null) return true;
      debugPrint(
        'TransactionPaymentSheet instruments: '
        'eligibleCards=${resources.cards.length}, '
        'benefit=${_benefitInstruments.length}, '
        'credit=${_creditInstruments.length}, '
        'debitAccounts=${_debitInstruments.length}.',
      );
      return true;
    }());
  }

  String _nameFor(String memberId) =>
      _resources?.memberNames[memberId]?.displayName ?? 'Membro do casal';

  String _sourceLabel(String sourceId) {
    for (final wallet in _compatibleWallets) {
      if (wallet.id == sourceId) return wallet.name;
    }
    for (final card in _compatibleCards) {
      if (card.id == sourceId) return _cardLabel(card);
    }
    return 'Origem não selecionada';
  }

  String _cardLabel(CreditCardModel card) {
    final modality = card.isBalance ? 'Benefício' : 'Crédito';
    final suffix = card.lastFourDigits?.trim();
    final ending = suffix == null || suffix.isEmpty ? '' : ' •••• $suffix';
    return '${card.name}$ending · $modality';
  }

  String _instrumentLabel(CreditCardModel card) {
    if (card.ownerMemberId != _resources?.currentUserId) {
      return _cardLabel(card);
    }
    final amount = card.isBalance ? card.availableBalance : card.availableLimit;
    final label = card.isBalance ? 'saldo' : 'limite disponível';
    return '${_cardLabel(card)} · $label R\$ ${amount.toStringAsFixed(2).replaceAll('.', ',')}';
  }

  int get _compatibleSourceCount =>
      _compatibleWallets.length + _compatibleCards.length;

  String get _impactMessage => switch (_method) {
    TransactionPaymentMethod.credit =>
      'A compra será vinculada à fatura; nenhuma conta bancária será debitada agora.',
    TransactionPaymentMethod.benefit =>
      'O saldo do cartão de benefício será reduzido uma única vez.',
    _ => 'O saldo da conta selecionada será atualizado uma única vez.',
  };

  Future<void> _reviewAndConfirm() async {
    final resources = _resources;
    final payerId = _payerId;
    final sourceId = _sourceId;
    if (resources == null || payerId == null || sourceId == null) {
      setState(() => _submitError = 'Selecione uma origem compatível.');
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Revisar e confirmar'),
        content: Text(
          '${_transaction.description}\n'
          'R\$ ${_transaction.value.toStringAsFixed(2).replaceAll('.', ',')}\n\n'
          'Pagador: ${_nameFor(payerId)}\n'
          'Meio: ${_method.label}\n'
          'Origem: ${_sourceLabel(sourceId)}\n'
          'Data efetiva: ${_formatDate(_settledAt)}\n\n'
          '$_impactMessage',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Voltar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Confirmar pagamento'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _processing = true;
      _submitError = null;
    });
    try {
      final updated = await widget.submit(
        _transaction,
        resources,
        TransactionPaymentSelection(
          payerMemberId: payerId,
          method: _method,
          sourceId: sourceId,
          settledAt: _settledAt,
        ),
      );
      if (mounted) Navigator.pop(context, updated);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _processing = false;
        _submitError = error.toString().replaceFirst('Bad state: ', '');
      });
    }
  }

  List<Widget> _settlementFields({bool benefitOnly = false}) => [
    const SizedBox(height: AppSpacing.lg),
    const _StepTitle(index: 3, title: 'Como pagou?'),
    Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        if (!benefitOnly)
          for (final method in const [
            TransactionPaymentMethod.pix,
            TransactionPaymentMethod.cash,
            TransactionPaymentMethod.other,
          ])
            ChoiceChip(
              avatar: Icon(method.icon, size: 18),
              label: Text(method.label),
              selected: _method == method,
              onSelected: _processing ? null : (_) => _changeMethod(method),
            ),
        if (!benefitOnly)
          for (final wallet in _debitInstruments)
            ChoiceChip(
              avatar: const Icon(Icons.account_balance_outlined, size: 18),
              label: Text('Débito · ${wallet.name}'),
              selected:
                  _method == TransactionPaymentMethod.debit &&
                  _sourceId == wallet.id,
              onSelected: _processing
                  ? null
                  : (_) => _selectInstrument(
                      TransactionPaymentMethod.debit,
                      wallet.id,
                    ),
            ),
        for (final card in _benefitInstruments)
          ChoiceChip(
            avatar: const Icon(Icons.card_giftcard_rounded, size: 18),
            label: Text(_instrumentLabel(card)),
            selected:
                _method == TransactionPaymentMethod.benefit &&
                _sourceId == card.id,
            onSelected: _processing
                ? null
                : (_) => _selectInstrument(
                    TransactionPaymentMethod.benefit,
                    card.id,
                  ),
          ),
        if (!benefitOnly)
          for (final card in _creditInstruments)
            ChoiceChip(
              avatar: const Icon(Icons.credit_card_rounded, size: 18),
              label: Text(_instrumentLabel(card)),
              selected:
                  _method == TransactionPaymentMethod.credit &&
                  _sourceId == card.id,
              onSelected: _processing
                  ? null
                  : (_) => _selectInstrument(
                      TransactionPaymentMethod.credit,
                      card.id,
                    ),
            ),
      ],
    ),
    if (!_sourceChosenByInstrument && _compatibleSourceCount != 1)
      const SizedBox(height: AppSpacing.lg),
    if (!_sourceChosenByInstrument && _compatibleSourceCount != 1)
      const _StepTitle(index: 4, title: 'De onde saiu o dinheiro?'),
    if (_sourceChosenByInstrument)
      ListTile(
        key: const ValueKey('selected-payment-instrument'),
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.check_circle_outline),
        title: Text(_sourceLabel(_sourceId!)),
        subtitle: const Text('Instrumento selecionado'),
      )
    else if (_compatibleWallets.isEmpty && _compatibleCards.isEmpty)
      const Text(
        'Nenhuma origem compatível e autorizada está disponível.',
        key: ValueKey('no-compatible-payment-source'),
      )
    else if (_compatibleSourceCount == 1)
      ListTile(
        key: const ValueKey('automatic-payment-source'),
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.check_circle_outline),
        title: Text(_sourceLabel(_sourceId!)),
        subtitle: const Text('Origem única autorizada'),
      )
    else
      RadioGroup<String>(
        groupValue: _sourceId,
        onChanged: (value) {
          if (!_processing) {
            setState(() {
              _sourceId = value;
              _sourceChosenByInstrument = false;
            });
          }
        },
        child: Column(
          children: [
            for (final wallet in _compatibleWallets)
              RadioListTile<String>(
                value: wallet.id,
                title: Text(wallet.name),
                subtitle: Text(wallet.accountKind.label),
              ),
            for (final card in _compatibleCards)
              RadioListTile<String>(
                value: card.id,
                title: Text(_cardLabel(card)),
                subtitle: Text(
                  card.isBalance
                      ? 'Saldo/benefício autorizado'
                      : 'Compra vinculada à fatura',
                ),
              ),
          ],
        ),
      ),
    const SizedBox(height: AppSpacing.lg),
    const _StepTitle(index: 5, title: 'Quando pagou?'),
    ListTile(
      contentPadding: EdgeInsets.zero,
      title: const Text('Data efetiva'),
      subtitle: Text(_formatDate(_settledAt)),
      trailing: const Icon(Icons.calendar_month_outlined),
      onTap: _processing
          ? null
          : () async {
              final picked = await showDatePicker(
                context: context,
                initialDate: _settledAt,
                firstDate: DateTime(2000),
                lastDate: DateTime.now().add(const Duration(days: 3650)),
              );
              if (picked != null && mounted) {
                setState(() => _settledAt = picked);
              }
            },
    ),
    const SizedBox(height: AppSpacing.lg),
    const _StepTitle(index: 6, title: 'Revisar pagamento'),
    Text(_impactMessage),
    const SizedBox(height: AppSpacing.md),
    FilledButton(
      key: const ValueKey('review-payment'),
      onPressed: _processing ? null : _reviewAndConfirm,
      child: _processing
          ? const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Text('Revisar pagamento'),
    ),
  ];

  List<Widget> _partnerRequestFields() => [
    const SizedBox(height: AppSpacing.lg),
    const Text(
      'A conta bancária privada do parceiro não será exibida. Ele poderá escolher a própria origem ao abrir esta solicitação.',
    ),
    if (_partnerBenefitCards.isNotEmpty) ...[
      const SizedBox(height: AppSpacing.md),
      ChoiceChip(
        avatar: const Icon(Icons.card_giftcard_rounded, size: 18),
        label: const Text('Usar benefício compartilhado agora'),
        selected: _method == TransactionPaymentMethod.benefit,
        onSelected: _processing
            ? null
            : (_) => _changeMethod(TransactionPaymentMethod.benefit),
      ),
    ],
    if (_method == TransactionPaymentMethod.benefit)
      ..._settlementFields(benefitOnly: true)
    else ...[
      const SizedBox(height: AppSpacing.md),
      FilledButton(
        key: const ValueKey('request-partner-payment'),
        onPressed: _processing ? null : _requestPartnerPayment,
        child: const Text('Solicitar pagamento ao parceiro'),
      ),
    ],
  ];

  String _formatDate(DateTime value) =>
      '${value.day.toString().padLeft(2, '0')}/${value.month.toString().padLeft(2, '0')}/${value.year}';

  @override
  Widget build(BuildContext context) {
    final bottom = MediaQuery.viewInsetsOf(context).bottom;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.md,
        AppSpacing.lg,
        AppSpacing.lg + bottom,
      ),
      child: _loadError != null
          ? _PaymentError(
              message: 'Não foi possível carregar as origens autorizadas.',
              onRetry: _load,
            )
          : _resources == null
          ? const SizedBox(
              height: 240,
              child: Center(child: CircularProgressIndicator()),
            )
          : SingleChildScrollView(
              child: Column(
                key: const ValueKey('transaction-payment-sheet'),
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    _transaction.description,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  Text(
                    'R\$ ${_transaction.value.toStringAsFixed(2).replaceAll('.', ',')}',
                    style: Theme.of(context).textTheme.headlineSmall,
                  ),
                  const SizedBox(height: AppSpacing.lg),
                  const _StepTitle(index: 1, title: 'Contexto'),
                  Wrap(
                    spacing: 8,
                    children: [
                      for (final entry in const [
                        (FinancialSplitRules.purchaseForSelf, 'Eu'),
                        (FinancialSplitRules.purchaseForPartner, 'Parceiro'),
                        (FinancialSplitRules.purchaseForBoth, 'Nós'),
                      ])
                        ChoiceChip(
                          label: Text(entry.$2),
                          selected: _transaction.purchaseFor == entry.$1,
                          onSelected:
                              !_resources!.transactionWallet.isShared &&
                                  entry.$1 !=
                                      FinancialSplitRules.purchaseForSelf
                              ? null
                              : _processing
                              ? null
                              : (_) => _changePurchaseContext(entry.$1),
                        ),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.lg),
                  const _StepTitle(
                    index: 2,
                    title: 'Quem será responsável pelo pagamento?',
                  ),
                  if ((_transaction.plannedPayerMemberId ?? '').isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                      child: Text(
                        'Responsável previsto: ${_nameFor(_transaction.plannedPayerMemberId!)}',
                      ),
                    ),
                  Wrap(
                    spacing: 8,
                    children: [
                      for (final memberId
                          in _resources!.transactionWallet.memberIds)
                        ChoiceChip(
                          label: Text(_nameFor(memberId)),
                          selected: _payerId == memberId,
                          onSelected: _processing
                              ? null
                              : (_) => _changePayer(memberId),
                        ),
                    ],
                  ),
                  ...(_isPartnerRequest
                      ? _partnerRequestFields()
                      : _settlementFields()),
                  if (_submitError != null) ...[
                    const SizedBox(height: AppSpacing.sm),
                    Text(
                      _submitError!,
                      key: const ValueKey('payment-submit-error'),
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ],
                  TextButton(
                    onPressed: _processing
                        ? null
                        : () => Navigator.pop(context),
                    child: const Text('Cancelar'),
                  ),
                ],
              ),
            ),
    );
  }
}

class _StepTitle extends StatelessWidget {
  const _StepTitle({required this.index, required this.title});
  final int index;
  final String title;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: AppSpacing.sm),
    child: Text(
      title,
      style: Theme.of(
        context,
      ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
    ),
  );
}

class _PaymentError extends StatelessWidget {
  const _PaymentError({required this.message, required this.onRetry});
  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 260,
    child: Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Text(message, textAlign: TextAlign.center),
        const SizedBox(height: AppSpacing.md),
        OutlinedButton(
          onPressed: onRetry,
          child: const Text('Tentar novamente'),
        ),
      ],
    ),
  );
}
