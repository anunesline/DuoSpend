import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:firebase_auth/firebase_auth.dart';

import '../../../../core/design_system/duo_card.dart';
import '../../../../core/design_system/duo_colors.dart';
import '../../../../shared/knowledge/taxonomy/duo_taxonomy.dart';
import '../../../home/data/models/credit_card_invoice_model.dart';
import '../../../home/data/models/credit_card_model.dart';
import '../../../home/data/models/wallet_model.dart';
import '../../../home/data/repositories/wallet_repository.dart';
import '../../../auth/data/repositories/user_repository.dart';
import '../../../home/presentation/widgets/orbit_home_primitives.dart';
import '../../../transactions/data/models/transaction_model.dart';
import '../../../transactions/presentation/navigation/open_transaction_detail.dart';
import '../../../home/data/repositories/credit_card_repository.dart';
import '../controllers/credit_card_controller.dart';

class CreditCardsPage extends StatefulWidget {
  final List<WalletModel> individualWallets;
  final CreditCardController? controller;
  final Future<void> Function()? onNewTransaction;

  const CreditCardsPage({
    super.key,
    required this.individualWallets,
    this.controller,
    this.onNewTransaction,
  });

  @override
  State<CreditCardsPage> createState() => _CreditCardsPageState();
}

class _CreditCardsPageState extends State<CreditCardsPage> {
  late final CreditCardController _controller;

  @override
  void initState() {
    super.initState();
    _controller = widget.controller ?? CreditCardController();
    _controller.loadCards();
  }

  @override
  void dispose() {
    if (widget.controller == null) _controller.dispose();
    super.dispose();
  }

  String _money(double value) =>
      NumberFormat.currency(locale: 'pt_BR', symbol: 'R\$').format(value);

  String _walletName(String? walletId) {
    if (walletId == null || walletId.isEmpty) return 'Sem carteira';
    for (final wallet in widget.individualWallets) {
      if (wallet.id == walletId) return wallet.name;
    }
    return 'Carteira vinculada';
  }

  double? _parseMoney(String value) {
    return double.tryParse(
      value.trim().replaceAll('.', '').replaceAll(',', '.'),
    );
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(message), behavior: SnackBarBehavior.floating),
      );
  }

  Future<void> _openCreateCardDialog() async {
    if (_controller.isLoading) {
      _showMessage('Os cartões ainda estão carregando.');
      return;
    }
    final form = await showDialog<_NewCardDraft>(
      context: context,
      builder: (_) =>
          _NewCardDialog(individualWallets: widget.individualWallets),
    );

    if (form == null || !mounted) return;

    final amount = _parseMoney(form.amount);
    final closingDay = int.tryParse(form.closingDay.trim());
    final dueDay = int.tryParse(form.dueDay.trim());
    if (form.name.isEmpty ||
        amount == null ||
        (form.modality == CardModality.credit &&
            (amount <= 0 ||
                closingDay == null ||
                closingDay < 1 ||
                closingDay > 31 ||
                dueDay == null ||
                dueDay < 1 ||
                dueDay > 31)) ||
        (form.modality == CardModality.balance && amount < 0)) {
      _showMessage(
        form.modality == CardModality.credit
            ? 'Confira nome, limite, fechamento e vencimento do cartão.'
            : 'Confira nome e saldo do cartão.',
      );
      return;
    }

    final card = await _controller.createCard(
      name: form.name,
      walletId: form.walletId,
      modality: form.modality,
      creditLimit: form.modality == CardModality.credit ? amount : null,
      closingDay: form.modality == CardModality.credit ? closingDay : null,
      dueDay: form.modality == CardModality.credit ? dueDay : null,
      balanceAmount: form.modality == CardModality.balance ? amount : null,
      lastFourDigits: form.digits.isEmpty ? null : form.digits,
      sharedWithHousehold: false,
    );
    if (!mounted) return;
    if (card != null && form.sharedWithHousehold) {
      final walletId = await _selectHouseholdWallet();
      if (walletId == null) {
        _showMessage(
          'O cartão foi criado como privado: nenhuma carteira Nós foi selecionada.',
        );
      } else if (!await _controller.setHouseholdSharing(
        cardId: card.id,
        householdWalletId: walletId,
        enabled: true,
      )) {
        _showMessage(
          _controller.errorMessage ??
              'Não foi possível ativar o compartilhamento.',
        );
      }
    }
    if (!mounted) return;
    _showMessage(
      card == null
          ? _controller.errorMessage ?? 'Não foi possível criar o cartão.'
          : 'Cartão criado.',
    );
  }

  Future<void> _openDetail(CreditCardModel card) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => _CreditCardDetailPage(
          card: card,
          controller: _controller,
          wallets: widget.individualWallets,
          money: _money,
          onPayInvoice: _payInvoice,
          onNewTransaction: widget.onNewTransaction,
          onEdit: _updateCard,
          onArchive: () => _controller.setCardActive(card, false),
          onReactivate: () => _controller.setCardActive(card, true),
          onDelete: () => _controller.deleteCard(card),
        ),
      ),
    );
    if (mounted) setState(() {});
  }

  Future<String?> _selectHouseholdWallet() async {
    final wallets = await WalletRepository().getSharedWallets();
    if (!mounted || wallets.isEmpty) return null;
    if (wallets.length == 1) return wallets.single.id;
    return showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Compartilhar em qual carteira Nós?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: wallets
              .map(
                (wallet) => ListTile(
                  title: Text(wallet.name),
                  onTap: () => Navigator.pop(context, wallet.id),
                ),
              )
              .toList(growable: false),
        ),
      ),
    );
  }

  Future<CreditCardModel?> _updateCard(CreditCardModel requested) async {
    final current = _controller.cards
        .where((card) => card.id == requested.id)
        .firstOrNull;
    if (current == null) return null;
    final updated = await _controller.updateCard(
      requested.copyWith(sharedWithHousehold: current.sharedWithHousehold),
    );
    if (updated == null || !mounted) return updated;
    if (requested.sharedWithHousehold != current.sharedWithHousehold) {
      final walletId = requested.sharedWithHousehold
          ? await _selectHouseholdWallet()
          : '';
      if (requested.sharedWithHousehold && walletId == null) {
        _showMessage(
          'O cartão permanece privado: nenhuma carteira Nós foi selecionada.',
        );
      } else if (!await _controller.setHouseholdSharing(
        cardId: requested.id,
        householdWalletId: walletId ?? '',
        enabled: requested.sharedWithHousehold,
      )) {
        _showMessage(
          _controller.errorMessage ??
              'Não foi possível atualizar o compartilhamento.',
        );
      }
    }
    return updated;
  }

  Future<void> _payInvoice(
    CreditCardModel card,
    CreditCardInvoiceModel invoice,
  ) async {
    String? selectedWalletId = card.walletId;
    final confirmedWalletId = await showDialog<String>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Pagar fatura'),
          content: DropdownButtonFormField<String>(
            initialValue: selectedWalletId,
            decoration: const InputDecoration(labelText: 'Pagar com'),
            items: widget.individualWallets
                .map(
                  (wallet) => DropdownMenuItem<String>(
                    value: wallet.id,
                    child: Text(wallet.name),
                  ),
                )
                .toList(growable: false),
            onChanged: (value) {
              if (value != null) {
                setDialogState(() => selectedWalletId = value);
              }
            },
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Cancelar'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, selectedWalletId),
              child: const Text('Pagar'),
            ),
          ],
        ),
      ),
    );
    if (confirmedWalletId == null || !mounted) return;
    final success = await _controller.payInvoice(
      card: card,
      invoice: invoice,
      walletId: confirmedWalletId,
    );
    if (!mounted) return;
    _showMessage(
      success
          ? 'Fatura paga e limite liberado.'
          : _controller.errorMessage ?? 'Não foi possível pagar a fatura.',
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) => Scaffold(
        backgroundColor: DuoColors.background,
        appBar: AppBar(
          title: const Text('Cartões'),
          actions: [
            IconButton(
              tooltip: 'Novo cartão',
              onPressed: _openCreateCardDialog,
              icon: const Icon(Icons.add_rounded),
            ),
          ],
        ),
        floatingActionButton: FloatingActionButton.extended(
          onPressed: _openCreateCardDialog,
          icon: const Icon(Icons.add_card_rounded),
          label: const Text('Novo cartão'),
        ),
        body: _controller.isLoading && !_controller.hasCards
            ? const Center(child: CircularProgressIndicator())
            : !_controller.hasCards
            ? const _EmptyCardsState()
            : RefreshIndicator(
                onRefresh: _controller.loadCards,
                child: ListView.separated(
                  padding: const EdgeInsets.fromLTRB(20, 16, 20, 110),
                  itemCount: _controller.cards.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 16),
                  itemBuilder: (context, index) {
                    final card = _controller.cards[index];
                    return _OrbitCreditCard(
                      card: card,
                      isOwner: card.ownerMemberId == _controller.currentUserId,
                      walletName: _walletName(card.walletId),
                      money: _money,
                      onTap: () => _openDetail(card),
                    );
                  },
                ),
              ),
      ),
    );
  }
}

class _OrbitCreditCard extends StatelessWidget {
  final CreditCardModel card;
  final bool isOwner;
  final String walletName;
  final String Function(double) money;
  final VoidCallback onTap;

  const _OrbitCreditCard({
    required this.card,
    required this.isOwner,
    required this.walletName,
    required this.money,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final available = ((card.creditLimit ?? 0) - card.usedLimit).clamp(
      0,
      double.infinity,
    );
    final progress = (card.creditLimit ?? 0) <= 0
        ? 0.0
        : (card.usedLimit / (card.creditLimit ?? 1)).clamp(0, 1).toDouble();

    return DuoCard(
      borderRadius: 26,
      gradient: DuoColors.cardGradient,
      padding: EdgeInsets.zero,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(26),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(
                      color: DuoColors.primary.withValues(alpha: .16),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: const Icon(
                      Icons.credit_card_rounded,
                      color: DuoColors.primaryLight,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          card.name,
                          style: const TextStyle(
                            color: DuoColors.textPrimary,
                            fontSize: 18,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        Text(
                          card.lastFourDigits == null
                              ? walletName
                              : '•••• ${card.lastFourDigits} • $walletName',
                          style: const TextStyle(
                            color: DuoColors.textSecondary,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const Icon(
                    Icons.chevron_right_rounded,
                    color: DuoColors.textHint,
                  ),
                ],
              ),
              const SizedBox(height: 24),
              if (!isOwner)
                const Text(
                  'Cartão compartilhado • resumo da fatura disponível no detalhe',
                  style: TextStyle(color: DuoColors.textSecondary, fontSize: 12),
                )
              else ...[
              Text(
                card.isCredit ? 'Fatura atual' : 'Saldo disponível',
                style: TextStyle(color: DuoColors.textSecondary, fontSize: 12),
              ),
              const SizedBox(height: 4),
              Text(
                money(card.isCredit ? card.usedLimit : card.availableBalance),
                style: TextStyle(
                  color: OrbitHomeTokens.balanceColor(
                    card.isCredit ? -card.usedLimit : card.availableBalance,
                  ),
                  fontSize: 26,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 16),
              if (card.isCredit)
                ClipRRect(
                  borderRadius: BorderRadius.circular(999),
                  child: LinearProgressIndicator(
                    value: progress,
                    minHeight: 7,
                    backgroundColor: DuoColors.surfaceLight,
                  ),
                ),
              if (card.isCredit) const SizedBox(height: 12),
              if (card.isCredit)
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Disponível ${money(available.toDouble())}',
                        style: TextStyle(
                          color: OrbitHomeTokens.balanceColor(
                            available.toDouble(),
                          ),
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    Text(
                      'Limite ${money(card.creditLimit ?? 0)}',
                      style: const TextStyle(
                        color: DuoColors.textSecondary,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              if (card.isCredit) const SizedBox(height: 16),
              if (card.isCredit)
                Text(
                  card.closingDay == null || card.dueDay == null
                      ? 'Ciclo de fatura não informado'
                      : 'Fecha dia ${card.closingDay} • vence dia ${card.dueDay}',
                  style: const TextStyle(
                    color: DuoColors.textHint,
                    fontSize: 12,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _CreditCardDetailPage extends StatefulWidget {
  final CreditCardModel card;
  final CreditCardController controller;
  final List<WalletModel> wallets;
  final String Function(double) money;
  final Future<void> Function(CreditCardModel, CreditCardInvoiceModel)
  onPayInvoice;
  final Future<CreditCardModel?> Function(CreditCardModel) onEdit;
  final Future<void> Function()? onNewTransaction;
  final Future<bool> Function() onArchive;
  final Future<bool> Function() onReactivate;
  final Future<bool> Function() onDelete;

  const _CreditCardDetailPage({
    required this.card,
    required this.controller,
    required this.wallets,
    required this.money,
    required this.onPayInvoice,
    required this.onEdit,
    this.onNewTransaction,
    required this.onArchive,
    required this.onReactivate,
    required this.onDelete,
  });

  @override
  State<_CreditCardDetailPage> createState() => _CreditCardDetailPageState();
}

class _CreditCardDetailPageState extends State<_CreditCardDetailPage> {
  int _tab = 0;
  late CreditCardModel _card;

  String _summaryStatus(String value) => switch (value) {
    'paid' => 'Paga',
    'open' => 'Em aberto',
    'closed' => 'Fechada',
    'reopened' => 'Reaberta',
    _ => value,
  };

  @override
  void initState() {
    super.initState();
    _card = widget.card;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_card.ownerMemberId == widget.controller.currentUserId) {
        widget.controller.loadInvoices(_card.id);
        widget.controller.loadPurchases(_card.id);
      } else {
        widget.controller.loadSharedInvoiceSummaries(_card.id);
      }
    });
  }

  Widget _sharedInvoiceView() => AnimatedBuilder(
    animation: widget.controller,
    builder: (context, _) {
      final summaries = widget.controller.sharedSummariesFor(_card.id);
      return Scaffold(
        backgroundColor: DuoColors.orbitBackground,
        appBar: AppBar(
          backgroundColor: DuoColors.orbitBackground,
          title: const Text('Resumo do cartão compartilhado'),
        ),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Text(_card.name, style: const TextStyle(
                color: DuoColors.orbitTextPrimary, fontSize: 20,
                fontWeight: FontWeight.w700)),
              const SizedBox(height: 8),
              const Text('Visão resumida. Compras e histórico completo da fatura não são exibidos.',
                style: TextStyle(color: DuoColors.orbitTextSecondary)),
              const SizedBox(height: 16),
              _DetailCard(
                title: 'Resumo das faturas',
                child: summaries.isEmpty
                    ? const _DetailEmpty(text: 'Nenhum resumo de fatura disponível.')
                    : Column(children: [
                        for (final summary in summaries)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 14),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text('Total: ${widget.money(summary.total)}'),
                                Text('Vencimento: ${DateFormat("dd/MM/yyyy").format(summary.dueDate)}'),
                                Text('Status: ${_summaryStatus(summary.status)}'),
                              ],
                            ),
                          ),
                      ]),
              ),
            ],
          ),
        ),
      );
    },
  );

  String _walletName(String? id) {
    if (id == null || id.isEmpty) return 'Sem carteira';
    for (final wallet in widget.wallets) {
      if (wallet.id == id) return wallet.name;
    }
    return 'Carteira vinculada';
  }

  Future<void> _edit() async {
    final updated = await showDialog<CreditCardModel>(
      context: context,
      builder: (_) => _EditCardDialog(card: _card, wallets: widget.wallets),
    );
    if (updated == null || !mounted) return;
    final persisted = await widget.onEdit(updated);
    if (!mounted) return;
    if (persisted == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            widget.controller.errorMessage ??
                'Não foi possível atualizar o cartão.',
          ),
        ),
      );
      return;
    }
    setState(() => _card = persisted);
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('Cartão atualizado.')));
  }

  Future<void> _toggleActive() async {
    final success = _card.isActive
        ? await widget.onArchive()
        : await widget.onReactivate();
    if (!success || !mounted) return;
    setState(() => _card = _card.copyWith(isActive: !_card.isActive));
  }

  Future<void> _delete() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Excluir cartão?'),
        content: const Text(
          'A exclusão é definitiva e só é permitida quando não há faturas ou compras vinculadas.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Excluir'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final success = await widget.onDelete();
    if (!mounted) return;
    if (success) {
      Navigator.pop(context);
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Este cartão possui histórico financeiro. Arquive-o para preservar o histórico.',
          ),
        ),
      );
    }
  }

  bool _showAllPurchases = false;
  int _categoryRevision = 0;
  bool _openingTransaction = false;

  Future<void> _newTransaction() async {
    if (_openingTransaction || widget.onNewTransaction == null) return;
    setState(() => _openingTransaction = true);
    try {
      await widget.onNewTransaction!();
      if (!mounted) return;
      await widget.controller.loadCards();
      if (!mounted) return;
      for (final card in widget.controller.cards) {
        if (card.id == _card.id) _card = card;
      }
      await Future.wait([
        widget.controller.loadInvoices(_card.id),
        widget.controller.loadPurchases(_card.id),
      ]);
    } finally {
      if (mounted) {
        setState(() {
          _openingTransaction = false;
          _categoryRevision++;
        });
      }
    }
  }

  void _openPurchase(TransactionModel purchase) {
    openTransactionDetail(context, transaction: purchase);
  }

  @override
  Widget build(BuildContext context) =>
      _card.ownerMemberId != widget.controller.currentUserId
          ? _sharedInvoiceView()
          : AnimatedBuilder(
    animation: widget.controller,
    builder: (context, _) {
      final invoices = widget.controller.invoicesFor(_card.id);
      final purchases = widget.controller.purchasesFor(_card.id);
      final current = invoices.isEmpty
          ? null
          : invoices.firstWhere((i) => !i.isPaid, orElse: () => invoices.first);
      final usage = (_card.creditLimit ?? 0) <= 0
          ? 0.0
          : (_card.usedLimit / (_card.creditLimit ?? 1)).clamp(0, 1).toDouble();
      return Scaffold(
        backgroundColor: DuoColors.orbitBackground,
        appBar: AppBar(
          backgroundColor: DuoColors.orbitBackground,
          toolbarHeight: 48,
          title: const Text('Cartão', style: TextStyle(fontSize: 19)),
          actions: [
            PopupMenuButton<String>(
              tooltip: 'Ações do cartão',
              onSelected: (value) {
                if (value == 'edit') _edit();
                if (value == 'toggle') _toggleActive();
                if (value == 'delete') _delete();
              },
              itemBuilder: (_) => [
                const PopupMenuItem(
                  value: 'edit',
                  child: Text('Editar cartão'),
                ),
                PopupMenuItem(
                  value: 'toggle',
                  child: Text(
                    _card.isActive ? 'Arquivar cartão' : 'Reativar cartão',
                  ),
                ),
                const PopupMenuItem(
                  value: 'delete',
                  child: Text('Excluir cartão'),
                ),
              ],
            ),
          ],
        ),
        body: SafeArea(
          top: false,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
            children: [
              _CardHero(
                card: _card,
                walletName: _walletName(_card.walletId),
                money: widget.money,
              ),
              if (_card.isBalance) ...[
                const SizedBox(height: 16),
                _DetailCard(
                  title: 'Saldo disponível',
                  child: Text(
                    widget.money(_card.availableBalance),
                    style: TextStyle(
                      fontSize: 27,
                      fontWeight: FontWeight.w700,
                      color: OrbitHomeTokens.balanceColor(
                        _card.availableBalance,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                if (purchases is CardPurchaseHistory && purchases.hasUnresolvedLinks)
                  const _DetailEmpty(text: 'Alguns vínculos do histórico não puderam ser comprovados.'),
                _DetailCard(
                  title: 'Compras recentes',
                  child: _PurchaseGroups(
                    purchases: _showAllPurchases
                        ? purchases
                        : purchases.take(8).toList(),
                    money: widget.money,
                    onTap: _openPurchase,
                  ),
                ),
              ] else ...[
                const SizedBox(height: 16),
                Container(
                  decoration: BoxDecoration(
                    color: DuoColors.orbitSurface,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: DuoColors.orbitBorder),
                  ),
                  child: Row(
                    children: [
                      for (var i = 0; i < 2; i++)
                        Expanded(
                          child: Semantics(
                            selected: _tab == i,
                            child: Material(
                              color: Colors.transparent,
                              child: InkWell(
                                borderRadius: BorderRadius.circular(15),
                                onTap: () => setState(() => _tab = i),
                                child: AnimatedContainer(
                                  duration: const Duration(milliseconds: 180),
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 10,
                                    horizontal: 8,
                                  ),
                                  decoration: BoxDecoration(
                                    color: _tab == i
                                        ? DuoColors.primary.withValues(
                                            alpha: .32,
                                          )
                                        : Colors.transparent,
                                    borderRadius: BorderRadius.circular(15),
                                    border: Border.all(
                                      color: _tab == i
                                          ? DuoColors.orbitAccent
                                          : Colors.transparent,
                                    ),
                                  ),
                                  child: Text(
                                    i == 0 ? 'Visão geral' : 'Faturas',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      fontSize: 13,
                                      color: _tab == i
                                          ? DuoColors.orbitTextPrimary
                                          : DuoColors.orbitTextSecondary,
                                      fontWeight: _tab == i
                                          ? FontWeight.w600
                                          : FontWeight.w400,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                if (_tab == 0) ...[
                  _DetailCard(
                    title: 'Fatura atual',
                    trailing: current == null
                        ? null
                        : _InvoiceBadge(invoice: current),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (current == null)
                          const _DetailEmpty(text: 'Nenhuma fatura em aberto.')
                        else ...[
                          Text(
                            widget.money(current.total),
                            style: TextStyle(
                              fontSize: 27,
                              fontWeight: FontWeight.w700,
                              color: OrbitHomeTokens.balanceColor(
                                -current.total,
                              ),
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            'Vence em ${DateFormat("dd/MM/yyyy").format(current.dueDate)}',
                            style: const TextStyle(
                              fontSize: 12,
                              color: DuoColors.orbitTextSecondary,
                            ),
                          ),
                        ],
                        const SizedBox(height: 14),
                        const Text(
                          'Limite disponível',
                          style: TextStyle(
                            fontSize: 12,
                            color: DuoColors.orbitTextSecondary,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Wrap(
                          crossAxisAlignment: WrapCrossAlignment.center,
                          spacing: 5,
                          children: [
                            Text(
                              widget.money(_card.availableLimit),
                              style: TextStyle(
                                fontSize: 17,
                                fontWeight: FontWeight.w600,
                                color: OrbitHomeTokens.balanceColor(
                                  _card.availableLimit,
                                ),
                              ),
                            ),
                            Text(
                              'de ${widget.money(_card.creditLimit ?? 0)}',
                              style: const TextStyle(
                                fontSize: 11,
                                color: DuoColors.orbitTextSecondary,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(20),
                          child: LinearProgressIndicator(
                            value: usage,
                            minHeight: 7,
                            color: DuoColors.primary,
                            backgroundColor: const Color(0xFF343B4D),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          '${NumberFormat('0.#', 'pt_BR').format(usage * 100)}% utilizado • ${widget.money(_card.usedLimit)}',
                          style: const TextStyle(
                            fontSize: 12,
                            color: DuoColors.orbitTextSecondary,
                          ),
                        ),
                        const SizedBox(height: 6),
                        const Divider(height: 8, color: DuoColors.orbitBorder),
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                child: _CalendarValue(
                                  label: 'Fecha dia',
                                  day: _card.closingDay,
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: _CalendarValue(
                                  label: 'Vence dia',
                                  day: _card.dueDay,
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (current != null)
                          _DetailAction(
                            label: 'Ver detalhes da fatura',
                            onTap: () => _showInvoice(current, purchases),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  _DetailCard(
                    title: 'Gastos por categoria (fatura atual)',
                    child: _CategorySpending(
                      key: ValueKey(
                        '${current?.id}:${current?.updatedAt}:$_categoryRevision',
                      ),
                      invoice: current,
                      controller: widget.controller,
                      money: widget.money,
                    ),
                  ),
                  const SizedBox(height: 12),
                  _DetailCard(
                    title: 'Compras recentes',
                    child: Column(
                      children: [
                        if (purchases is CardPurchaseHistory && purchases.hasUnresolvedLinks)
                          const _DetailEmpty(text: 'Alguns vínculos do histórico não puderam ser comprovados.'),
                        _PurchaseGroups(
                          purchases: _showAllPurchases
                              ? purchases
                              : purchases.take(8).toList(),
                          money: widget.money,
                          onTap: _openPurchase,
                        ),
                        if (!_showAllPurchases && purchases.length > 8) ...[
                          const SizedBox(height: 16),
                          _DetailAction(
                            label: 'Ver todas as compras',
                            onTap: () =>
                                setState(() => _showAllPurchases = true),
                          ),
                        ],
                      ],
                    ),
                  ),
                ] else
                  _DetailCard(
                    title: 'Histórico de faturas',
                    child: invoices.isEmpty
                        ? const _DetailEmpty(text: 'Nenhuma fatura encontrada.')
                        : Column(
                            children: [
                              for (final invoice in invoices)
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 10),
                                  child: _InvoiceTile(
                                    invoice: invoice,
                                    money: widget.money,
                                    onTap: () =>
                                        _showInvoice(invoice, purchases),
                                  ),
                                ),
                            ],
                          ),
                  ),
                const SizedBox(height: 16),
                OutlinedButton.icon(
                  onPressed: _setInitialInvoice,
                  icon: const Icon(Icons.edit_note_outlined, size: 19),
                  label: const Text('Informar valor atual da fatura'),
                ),
              ],
              if (widget.onNewTransaction != null) ...[
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: _openingTransaction ? null : _newTransaction,
                  icon: const Icon(Icons.add_shopping_cart_outlined, size: 19),
                  label: const Text('Nova transação'),
                  style: FilledButton.styleFrom(
                    backgroundColor: DuoColors.primary,
                    foregroundColor: Colors.white,
                    minimumSize: const Size.fromHeight(48),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      );
    },
  );

  Future<void> _showInvoice(
    CreditCardInvoiceModel invoice,
    List<TransactionModel> _,
  ) async {
    final purchases = await widget.controller.loadInvoicePurchases(
      cardId: _card.id,
      invoiceId: invoice.id,
    );
    final history = await widget.controller.loadInvoiceHistory(
      cardId: _card.id,
      invoiceId: invoice.id,
    );
    final creditLedger = await widget.controller.loadCardCreditLedger(_card.id);
    if (!mounted) return;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: DuoColors.orbitSurface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (context) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * .85,
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    margin: const EdgeInsets.only(bottom: 24),
                    decoration: BoxDecoration(
                      color: DuoColors.orbitBorder,
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ),
                ),
                Text(
                  'Fatura ${invoice.referenceMonth}/${invoice.referenceYear}',
                  style: const TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 12),
                _InvoiceBadge(invoice: invoice),
                const SizedBox(height: 16),
                Text(
                  widget.money(invoice.obligationAmount),
                  style: TextStyle(
                    fontSize: 30,
                    fontWeight: FontWeight.w700,
                    color: OrbitHomeTokens.balanceColor(-invoice.total),
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'Vence em ${DateFormat("dd/MM/yyyy").format(invoice.dueDate)}',
                  style: const TextStyle(color: DuoColors.orbitTextSecondary),
                ),
                const SizedBox(height: 24),
                if (invoice.isPaid)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: _DetailAction(
                      label: 'Reabrir fatura',
                      onTap: () {
                        Navigator.pop(context);
                        _reopenInvoice(invoice);
                      },
                    ),
                  ),
                if (invoice.isReopened)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: _DetailAction(
                      label: 'Fechar fatura corrigida',
                      onTap: () {
                        Navigator.pop(context);
                        _closeInvoice(invoice);
                      },
                    ),
                  ),
                if (!invoice.isPaid &&
                    !invoice.isReopened &&
                    invoice.residualAmountCents > 0 &&
                    widget.wallets.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 20),
                    child: _DetailAction(
                      label: 'Pagar fatura',
                      onTap: () {
                        Navigator.pop(context);
                        widget.onPayInvoice(_card, invoice);
                      },
                    ),
                  ),
                if (invoice.paymentsAppliedCents > 0)
                  _InvoiceAmountLine(
                    label: 'Pagamentos preservados',
                    value: widget.money(invoice.paymentsApplied),
                  ),
                if (invoice.creditAmountCents > 0)
                  _InvoiceAmountLine(
                    label: 'Crédito excedente no cartão',
                    value: widget.money(invoice.creditAmount),
                    positive: true,
                  )
                else
                  _InvoiceAmountLine(
                    label: 'Saldo residual',
                    value: widget.money(invoice.residualAmount),
                  ),
                if (creditLedger.availableAmountCents > 0)
                  _InvoiceAmountLine(
                    label: 'Créditos disponíveis (FIFO)',
                    value: widget.money(creditLedger.availableAmount),
                    positive: true,
                  ),
                const SizedBox(height: 20),
                _InvoiceHistory(history: history, money: widget.money),
                if (creditLedger.credits.isNotEmpty) ...[
                  const SizedBox(height: 20),
                  _CardCreditHistory(
                    ledger: creditLedger,
                    money: widget.money,
                    canManage:
                        FirebaseAuth.instance.currentUser?.uid ==
                        _card.ownerMemberId,
                    onPayRecovery: _payRecovery,
                    onReverseApplication: _reverseCreditApplication,
                  ),
                ],
                const SizedBox(height: 20),
                if (purchases is CardPurchaseHistory && purchases.hasUnresolvedLinks)
                  const _DetailEmpty(text: 'Alguns vínculos do histórico não puderam ser comprovados.'),
                if (purchases.isEmpty)
                  const _DetailEmpty(
                    text: 'Nenhuma compra vinculada a esta fatura.',
                  )
                else
                  _PurchaseGroups(
                    purchases: purchases,
                    money: widget.money,
                    onTap: _openPurchase,
                    onDefineResponsibilities:
                        FirebaseAuth.instance.currentUser?.uid ==
                            _card.ownerMemberId
                        ? _defineResponsibilities
                        : null,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(message), behavior: SnackBarBehavior.floating),
      );
  }

  Future<void> _reopenInvoice(CreditCardInvoiceModel invoice) async {
    final reasonController = TextEditingController();
    var confirmed = false;
    final reason = await showDialog<String>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Reabrir fatura paga?'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'O pagamento anterior será preservado. Depois das correções, '
                'a fatura precisará ser fechada novamente.',
              ),
              const SizedBox(height: 16),
              TextField(
                controller: reasonController,
                autofocus: true,
                minLines: 2,
                maxLines: 4,
                decoration: const InputDecoration(
                  labelText: 'Justificativa obrigatória',
                  hintText: 'Explique por que a fatura precisa ser corrigida',
                ),
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: confirmed,
                onChanged: (value) =>
                    setDialogState(() => confirmed = value == true),
                title: const Text('Confirmo a reabertura desta fatura paga'),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Cancelar'),
            ),
            FilledButton(
              onPressed: confirmed && reasonController.text.trim().isNotEmpty
                  ? () => Navigator.pop(
                      dialogContext,
                      reasonController.text.trim(),
                    )
                  : null,
              child: const Text('Reabrir'),
            ),
          ],
        ),
      ),
    );
    reasonController.dispose();
    if (reason == null || !mounted) return;
    final success = await widget.controller.reopenInvoice(
      card: _card,
      invoice: invoice,
      reason: reason,
    );
    if (!mounted) return;
    _showMessage(
      success
          ? 'Fatura reaberta. O pagamento anterior foi preservado.'
          : widget.controller.errorMessage ??
                'Não foi possível reabrir a fatura.',
    );
  }

  Future<void> _closeInvoice(CreditCardInvoiceModel invoice) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Fechar fatura corrigida?'),
        content: const Text(
          'O Orbit calculará o saldo considerando todos os pagamentos já feitos.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Fechar'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final success = await widget.controller.closeInvoice(
      card: _card,
      invoice: invoice,
    );
    if (!mounted) return;
    _showMessage(
      success
          ? 'Fatura fechada com o saldo atualizado.'
          : widget.controller.errorMessage ??
                'Não foi possível fechar a fatura.',
    );
  }

  Future<void> _payRecovery(Map<String, dynamic> recovery) async {
    final pendingCents = (recovery['pendingCents'] as num?)?.toInt() ?? 0;
    if (pendingCents <= 0) return;
    final controller = TextEditingController(
      text: (pendingCents / 100).toStringAsFixed(2).replaceAll('.', ','),
    );
    final amount = await showDialog<double>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Registrar recuperação'),
        content: TextField(
          controller: controller,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(
            labelText: 'Valor recuperado',
            helperText: 'Pendente: ${widget.money(pendingCents / 100)}',
            prefixText: r'R$ ',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(
              dialogContext,
              double.tryParse(
                controller.text.trim().replaceAll('.', '').replaceAll(',', '.'),
              ),
            ),
            child: const Text('Confirmar'),
          ),
        ],
      ),
    );
    controller.dispose();
    final amountCents = amount == null ? 0 : (amount * 100).round();
    if (!mounted || amountCents <= 0 || amountCents > pendingCents) {
      if (amount != null) {
        _showMessage('Informe um valor dentro do saldo pendente.');
      }
      return;
    }
    final success = await widget.controller.payCreditRecovery(
      cardId: _card.id,
      recoveryId: recovery['recoveryId']?.toString() ?? '',
      amountCents: amountCents,
      expectedRevision: await _currentRecoveryRevision(),
    );
    if (!mounted) return;
    _showMessage(
      success
          ? 'Recuperação registrada no histórico.'
          : widget.controller.errorMessage ??
                'Não foi possível registrar a recuperação.',
    );
  }

  Future<void> _reverseCreditApplication(
    Map<String, dynamic> application,
  ) async {
    final activeCents =
        (application['activeAmountCents'] as num?)?.toInt() ?? 0;
    if (activeCents <= 0) return;
    final reasonController = TextEditingController();
    final reason = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Reverter aplicação de crédito?'),
        content: TextField(
          controller: reasonController,
          autofocus: true,
          minLines: 2,
          maxLines: 4,
          decoration: const InputDecoration(
            labelText: 'Justificativa obrigatória',
            helperText: 'O evento original continuará no histórico.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.pop(dialogContext, reasonController.text.trim()),
            child: const Text('Reverter'),
          ),
        ],
      ),
    );
    reasonController.dispose();
    if (!mounted || reason == null || reason.isEmpty) return;
    final success = await widget.controller.reverseCreditApplication(
      cardId: _card.id,
      applicationId: application['applicationId']?.toString() ?? '',
      amountCents: activeCents,
      expectedRevision: await _currentRecoveryRevision(),
      reason: reason,
    );
    if (!mounted) return;
    _showMessage(
      success
          ? 'Aplicação revertida sem apagar o evento original.'
          : widget.controller.errorMessage ??
                'Não foi possível reverter a aplicação.',
    );
  }

  Future<int> _currentRecoveryRevision() async =>
      (await widget.controller.loadCardCreditLedger(_card.id)).recoveryRevision;

  Future<void> _defineResponsibilities(TransactionModel purchase) async {
    final wallet = await WalletRepository().getWalletById(purchase.walletId);
    if (!mounted || wallet == null || wallet.memberIds.isEmpty) {
      _showMessage('Não foi possível carregar os membros de Nós.');
      return;
    }
    final profiles = await UserRepository().getWalletProfileSummaries(
      wallet, wallet.memberIds,
    );
    if (!mounted) return;
    final controllers = <String, TextEditingController>{
      for (final memberId in wallet.memberIds)
        memberId: TextEditingController(
          text:
              purchase.memberShares[memberId]
                  ?.toStringAsFixed(2)
                  .replaceAll('.', ',') ??
              '',
        ),
    };
    final reasonController = TextEditingController();
    final result = await showDialog<(Map<String, double>, String)?>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Responsabilidades da compra'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'Defina manualmente quem responde por cada parte. O Orbit não divide automaticamente.',
              ),
              const SizedBox(height: 16),
              for (final memberId in wallet.memberIds) ...[
                TextField(
                  controller: controllers[memberId],
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: InputDecoration(
                    labelText:
                        profiles[memberId]?.displayName ?? 'Membro de Nós',
                    prefixText: r'R$ ',
                  ),
                ),
                const SizedBox(height: 10),
              ],
              TextField(
                controller: reasonController,
                minLines: 2,
                maxLines: 3,
                decoration: const InputDecoration(
                  labelText: 'Justificativa obrigatória',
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
          FilledButton(
            onPressed: () {
              final shares = <String, double>{};
              for (final entry in controllers.entries) {
                final value = double.tryParse(
                  entry.value.text
                      .trim()
                      .replaceAll('.', '')
                      .replaceAll(',', '.'),
                );
                if (value != null && value >= 0) shares[entry.key] = value;
              }
              Navigator.pop(dialogContext, (
                shares,
                reasonController.text.trim(),
              ));
            },
            child: const Text('Salvar'),
          ),
        ],
      ),
    );
    for (final controller in controllers.values) {
      controller.dispose();
    }
    reasonController.dispose();
    if (!mounted || result == null || result.$2.isEmpty) return;
    final totalCents = result.$1.values.fold<int>(
      0,
      (sum, value) => sum + (value * 100).round(),
    );
    if (totalCents != (purchase.value * 100).round()) {
      _showMessage(
        'As responsabilidades precisam somar exatamente ${widget.money(purchase.value)}.',
      );
      return;
    }
    final updated = await widget.controller.definePurchaseResponsibilities(
      card: _card,
      purchase: purchase,
      memberShares: result.$1,
      reason: result.$2,
    );
    if (!mounted) return;
    _showMessage(
      updated == null
          ? widget.controller.errorMessage ??
                'Não foi possível salvar as responsabilidades.'
          : 'Responsabilidades registradas. A reconciliação permanece pendente até confirmação.',
    );
  }

  Future<void> _setInitialInvoice() async {
    final controller = TextEditingController();
    final amount = await showDialog<double>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Valor atual da fatura'),
        content: TextField(
          controller: controller,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: const InputDecoration(
            prefixText: r'R$ ',
            hintText: '0,00',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () {
              final value = double.tryParse(
                controller.text.trim().replaceAll('.', '').replaceAll(',', '.'),
              );
              if (value != null && value >= 0) Navigator.pop(context, value);
            },
            child: const Text('Salvar'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (amount == null || !mounted) return;
    final invoice = await widget.controller.initializeCurrentInvoice(
      card: _card,
      amount: amount,
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          invoice == null
              ? (widget.controller.errorMessage ?? 'Não foi possível salvar.')
              : 'Valor atual da fatura salvo.',
        ),
      ),
    );
    if (invoice != null) setState(() {});
  }
}

class _CardHero extends StatefulWidget {
  final CreditCardModel card;
  final String walletName;
  final String Function(double) money;
  const _CardHero({
    required this.card,
    required this.walletName,
    required this.money,
  });

  @override
  State<_CardHero> createState() => _CardHeroState();
}

class _CardHeroState extends State<_CardHero> {
  bool _showLimit = false;

  @override
  Widget build(BuildContext context) {
    final card = widget.card;
    return Column(
      children: [
        FractionallySizedBox(
          widthFactor: .80,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 290),
            child: Semantics(
              button: true,
              label: _showLimit
                  ? 'Mostrar frente do cartão'
                  : 'Mostrar resumo do limite',
              child: Material(
                borderRadius: BorderRadius.circular(14),
                clipBehavior: Clip.antiAlias,
                color: const Color(0xFF101119),
                child: Ink(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: const Color(0xFF363443)),
                    gradient: const LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [
                        Color(0xFF343440),
                        Color(0xFF101119),
                        Color(0xFF292042),
                      ],
                    ),
                  ),
                  child: InkWell(
                    onTap: () => setState(() => _showLimit = !_showLimit),
                    child: AspectRatio(
                      aspectRatio:
                          MediaQuery.textScalerOf(context).scale(14) > 18
                          ? 1.05
                          : 1.68,
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: AnimatedSwitcher(
                          duration: const Duration(milliseconds: 200),
                          child: _showLimit
                              ? Column(
                                  key: const ValueKey('limit-back'),
                                  mainAxisAlignment:
                                      MainAxisAlignment.spaceBetween,
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    const Text(
                                      'Resumo do limite',
                                      style: TextStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w600,
                                        color: DuoColors.orbitTextPrimary,
                                      ),
                                    ),
                                    for (final entry in {
                                      'Limite total': card.creditLimit ?? 0,
                                      'Utilizado': card.usedLimit,
                                      'Disponível': card.availableLimit,
                                    }.entries)
                                      Row(
                                        children: [
                                          Expanded(
                                            child: Text(
                                              entry.key,
                                              style: const TextStyle(
                                                fontSize: 11,
                                                color: DuoColors
                                                    .orbitTextSecondary,
                                              ),
                                            ),
                                          ),
                                          Flexible(
                                            child: Text(
                                              widget.money(entry.value),
                                              textAlign: TextAlign.right,
                                              style: const TextStyle(
                                                fontSize: 12,
                                                color:
                                                    DuoColors.orbitTextPrimary,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                  ],
                                )
                              : Column(
                                  key: const ValueKey('card-front'),
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  mainAxisAlignment:
                                      MainAxisAlignment.spaceBetween,
                                  children: [
                                    const Row(
                                      children: [
                                        Expanded(
                                          child: Text(
                                            'CRÉDITO',
                                            style: TextStyle(
                                              fontSize: 8,
                                              letterSpacing: 1.2,
                                              color:
                                                  DuoColors.orbitTextSecondary,
                                            ),
                                          ),
                                        ),
                                        Icon(
                                          Icons.flip_outlined,
                                          size: 15,
                                          color: DuoColors.orbitTextSecondary,
                                        ),
                                      ],
                                    ),
                                    Text(
                                      card.name,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 25,
                                        fontWeight: FontWeight.w700,
                                        color: DuoColors.orbitTextPrimary,
                                      ),
                                    ),
                                    if (card.lastFourDigits?.isNotEmpty == true)
                                      Text(
                                        '•••• •••• ${card.lastFourDigits}',
                                        style: const TextStyle(
                                          fontSize: 13,
                                          letterSpacing: 1,
                                          color: DuoColors.orbitTextPrimary,
                                        ),
                                      )
                                    else
                                      const SizedBox(height: 8),
                                  ],
                                ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 10),
        Text(
          card.name,
          textAlign: TextAlign.center,
          style: const TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w600,
            color: DuoColors.orbitTextPrimary,
          ),
        ),
        if (card.lastFourDigits?.isNotEmpty == true)
          Text(
            '•••• ${card.lastFourDigits}',
            style: const TextStyle(
              fontSize: 12,
              color: DuoColors.orbitTextSecondary,
            ),
          ),
        const SizedBox(height: 8),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 8,
          runSpacing: 6,
          children: [
            const _VisualBadge(
              text: 'Cartão de crédito',
              color: DuoColors.orbitAccent,
            ),
            _VisualBadge(
              text: widget.walletName,
              color: DuoColors.orbitTextSecondary,
              icon: Icons.account_balance_wallet_outlined,
            ),
            if (!card.isActive)
              const _VisualBadge(
                text: 'Arquivado',
                color: DuoColors.orbitTextSecondary,
              ),
          ],
        ),
      ],
    );
  }
}

// Presentation-only aggregation of the repository's invoice purchase relation.
// No date heuristics: installments remain in their actual invoice.
class _CategorySpending extends StatefulWidget {
  final CreditCardInvoiceModel? invoice;
  final CreditCardController controller;
  final String Function(double) money;
  const _CategorySpending({
    super.key,
    required this.invoice,
    required this.controller,
    required this.money,
  });

  @override
  State<_CategorySpending> createState() => _CategorySpendingState();
}

class _CategorySpendingState extends State<_CategorySpending> {
  late Future<List<TransactionModel>> _purchases;

  @override
  void initState() {
    super.initState();
    _purchases = _load();
  }

  Future<List<TransactionModel>> _load() {
    final invoice = widget.invoice;
    return invoice == null
        ? Future.value(const <TransactionModel>[])
        : widget.controller.loadInvoicePurchases(
            cardId: invoice.cardId,
            invoiceId: invoice.id,
          );
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<List<TransactionModel>>(
    future: _purchases,
    builder: (context, snapshot) {
      if (snapshot.hasError) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const _DetailEmpty(text: 'Não foi possível carregar os gastos.'),
            TextButton(
              onPressed: () {
                final purchases = _load();
                setState(() {
                  _purchases = purchases;
                });
              },
              child: const Text('Tentar novamente'),
            ),
          ],
        );
      }
      if (snapshot.connectionState != ConnectionState.done) {
        return const Padding(
          padding: EdgeInsets.symmetric(vertical: 8),
          child: LinearProgressIndicator(minHeight: 2),
        );
      }
      final totals = <String, double>{};
      for (final purchase in snapshot.data ?? const <TransactionModel>[]) {
        final category = DuoTaxonomy.canonicalCategory(purchase.category);
        if (purchase.type != 'expense' ||
            !purchase.value.isFinite ||
            purchase.value <= 0 ||
            category.isEmpty ||
            category.toLowerCase() == 'sem categoria') {
          continue;
        }
        totals.update(
          category,
          (value) => value + purchase.value,
          ifAbsent: () => purchase.value,
        );
      }
      if (totals.isEmpty) {
        final purchases = snapshot.data;
        if (purchases is CardPurchaseHistory && purchases.hasUnresolvedLinks) {
          return const _DetailEmpty(text: 'Os vínculos do histórico não puderam ser comprovados.');
        }
        return const _DetailEmpty(
          text: 'Nenhum gasto categorizado nesta fatura.',
        );
      }
      final entries = totals.entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value));
      final total = entries.fold<double>(0, (sum, entry) => sum + entry.value);
      final legend = Column(
        children: [
          for (var i = 0; i < entries.length; i++)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                children: [
                  Icon(
                    Icons.circle,
                    size: 9,
                    color: _categoryColors[i % _categoryColors.length],
                  ),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      entries[i].key,
                      style: const TextStyle(
                        fontSize: 11,
                        color: DuoColors.orbitTextSecondary,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Tooltip(
                    message: widget.money(entries[i].value),
                    child: Text(
                      '${NumberFormat('0.#', 'pt_BR').format(entries[i].value / total * 100)}%',
                      style: const TextStyle(
                        fontSize: 11,
                        color: DuoColors.orbitTextPrimary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      );
      final chart = Semantics(
        label: entries
            .map((entry) => '${entry.key}: ${widget.money(entry.value)}')
            .join(', '),
        child: CustomPaint(
          size: const Size.square(96),
          painter: _CategoryRing(
            entries.map((entry) => entry.value / total).toList(),
          ),
        ),
      );
      return LayoutBuilder(
        builder: (context, constraints) {
          if (constraints.maxWidth < 260 ||
              MediaQuery.textScalerOf(context).scale(14) > 20) {
            return Column(
              children: [chart, const SizedBox(height: 12), legend],
            );
          }
          return Row(
            children: [
              chart,
              const SizedBox(width: 18),
              Expanded(child: legend),
            ],
          );
        },
      );
    },
  );
}

const _categoryColors = [
  DuoColors.primary,
  Color(0xFF529BFF),
  Color(0xFFEF7DA4),
  Color(0xFF959BB1),
  Color(0xFF31B6C7),
  Color(0xFFD97F58),
];

class _CategoryRing extends CustomPainter {
  final List<double> fractions;
  const _CategoryRing(this.fractions);

  @override
  void paint(Canvas canvas, Size size) {
    final rect = (Offset.zero & size).deflate(9);
    var start = -math.pi / 2;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 18;
    for (var i = 0; i < fractions.length; i++) {
      final sweep = fractions[i] * math.pi * 2;
      paint.color = _categoryColors[i % _categoryColors.length];
      canvas.drawArc(rect, start, sweep, false, paint);
      start += sweep;
    }
  }

  @override
  bool shouldRepaint(covariant _CategoryRing oldDelegate) =>
      oldDelegate.fractions != fractions;
}

class _VisualBadge extends StatelessWidget {
  final String text;
  final Color color;
  final IconData? icon;
  const _VisualBadge({required this.text, required this.color, this.icon});
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
    decoration: BoxDecoration(
      color: color.withValues(alpha: .13),
      borderRadius: BorderRadius.circular(14),
    ),
    child: Text.rich(
      TextSpan(
        children: [
          if (icon != null)
            WidgetSpan(
              alignment: PlaceholderAlignment.middle,
              child: Padding(
                padding: const EdgeInsets.only(right: 6),
                child: Icon(icon, size: 14, color: color),
              ),
            ),
          TextSpan(text: text),
        ],
      ),
      style: TextStyle(color: color, fontSize: 11),
    ),
  );
}

class _InvoiceBadge extends StatelessWidget {
  final CreditCardInvoiceModel invoice;
  const _InvoiceBadge({required this.invoice});
  @override
  Widget build(BuildContext context) => _VisualBadge(
    text: invoice.isPaid
        ? 'Paga'
        : invoice.isReopened
        ? 'Reaberta'
        : invoice.isClosed
        ? 'Fechada'
        : 'Aberta',
    color: invoice.isPaid
        ? OrbitHomeTokens.green
        : invoice.isReopened
        ? OrbitHomeTokens.amber
        : invoice.isClosed
        ? DuoColors.orbitAccent
        : OrbitHomeTokens.amber,
  );
}

class _InvoiceAmountLine extends StatelessWidget {
  const _InvoiceAmountLine({
    required this.label,
    required this.value,
    this.positive = false,
  });

  final String label;
  final String value;
  final bool positive;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Row(
      children: [
        Expanded(
          child: Text(
            label,
            style: const TextStyle(color: DuoColors.orbitTextSecondary),
          ),
        ),
        Text(
          value,
          style: TextStyle(
            color: positive
                ? OrbitHomeTokens.green
                : DuoColors.orbitTextPrimary,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    ),
  );
}

class _InvoiceHistory extends StatelessWidget {
  const _InvoiceHistory({required this.history, required this.money});

  final CreditCardInvoiceHistory history;
  final String Function(double) money;

  @override
  Widget build(BuildContext context) {
    final items =
        <Map<String, dynamic>>[
          ...history.payments.map((item) => {...item, '_kind': 'payment'}),
          ...history.operations.map((item) => {...item, '_kind': 'operation'}),
        ]..sort(
          (left, right) => (right['createdAt']?.toString() ?? '').compareTo(
            left['createdAt']?.toString() ?? '',
          ),
        );
    return _DetailCard(
      title: 'Histórico financeiro',
      child: items.isEmpty
          ? const _DetailEmpty(text: 'Nenhum evento registrado ainda.')
          : Column(
              children: [
                for (final item in items.take(12))
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(
                      item['_kind'] == 'payment'
                          ? Icons.payments_outlined
                          : Icons.history_outlined,
                      color: DuoColors.orbitAccent,
                    ),
                    title: Text(_title(item)),
                    subtitle: Text(_subtitle(item)),
                    trailing: _amount(item),
                  ),
              ],
            ),
    );
  }

  String _title(Map<String, dynamic> item) {
    if (item['_kind'] == 'payment') return 'Pagamento preservado';
    return switch (item['operationType']?.toString()) {
      'invoiceReopened' => 'Fatura reaberta',
      'invoicePurchaseAmended' => 'Compra corrigida',
      'invoiceClosed' => 'Fatura fechada',
      'invoicePayment' || 'creditCardInvoicePayment' => 'Pagamento',
      _ => 'Evento financeiro',
    };
  }

  String _subtitle(Map<String, dynamic> item) {
    final reason = item['reason']?.toString().trim() ?? '';
    final date = DateTime.tryParse(
      item['createdAt']?.toString() ?? item['paidAt']?.toString() ?? '',
    );
    final formatted = date == null
        ? ''
        : DateFormat('dd/MM/yyyy HH:mm').format(date);
    return [
      if (reason.isNotEmpty) reason,
      if (formatted.isNotEmpty) formatted,
    ].join(' • ');
  }

  Widget? _amount(Map<String, dynamic> item) {
    final raw = item['amountAppliedCents'] ?? item['amountCents'];
    final cents = raw is num
        ? raw.toInt()
        : int.tryParse(raw?.toString() ?? '');
    return cents == null ? null : Text(money(cents / 100));
  }
}

class _CardCreditHistory extends StatelessWidget {
  const _CardCreditHistory({
    required this.ledger,
    required this.money,
    required this.canManage,
    required this.onPayRecovery,
    required this.onReverseApplication,
  });

  final CreditCardCreditLedger ledger;
  final String Function(double) money;
  final bool canManage;
  final ValueChanged<Map<String, dynamic>> onPayRecovery;
  final ValueChanged<Map<String, dynamic>> onReverseApplication;

  @override
  Widget build(BuildContext context) => _DetailCard(
    title: 'Créditos do cartão',
    child: Column(
      children: [
        for (final credit in ledger.credits)
          ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: const Icon(
              Icons.savings_outlined,
              color: DuoColors.orbitAccent,
            ),
            title: Text(
              credit['creditKind'] == 'complementary'
                  ? 'Crédito complementar'
                  : 'Crédito por excedente',
            ),
            subtitle: Text(
              '${credit['sourceInvoiceId'] ?? ''} • '
              '${money((credit['availableAmountCents'] as num? ?? 0) / 100)} disponível',
            ),
            trailing: Text(
              money((credit['originalAmountCents'] as num? ?? 0) / 100),
            ),
          ),
        if (ledger.applications.isNotEmpty) const Divider(),
        for (final application in ledger.applications)
          ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.arrow_forward, size: 18),
            title: Text(
              'Aplicado na fatura ${application['destinationInvoiceId'] ?? ''}',
            ),
            subtitle: Text(
              (application['activeAmountCents'] as num? ?? 0) > 0
                  ? '${money((application['activeAmountCents'] as num) / 100)} ainda aplicado'
                  : 'Aplicação revertida · evento preservado',
            ),
            trailing:
                canManage && (application['activeAmountCents'] as num? ?? 0) > 0
                ? TextButton(
                    onPressed: () => onReverseApplication(application),
                    child: const Text('Reverter'),
                  )
                : Text(money((application['amountCents'] as num? ?? 0) / 100)),
          ),
        if (ledger.recoveries.isNotEmpty) const Divider(),
        for (final recovery in ledger.recoveries)
          ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.restore_outlined, size: 18),
            title: const Text('Recuperação de crédito'),
            subtitle: Text(
              '${money((recovery['pendingCents'] as num? ?? 0) / 100)} pendente',
            ),
            trailing: canManage && (recovery['pendingCents'] as num? ?? 0) > 0
                ? TextButton(
                    onPressed: () => onPayRecovery(recovery),
                    child: const Text('Registrar'),
                  )
                : Text(money((recovery['dueCents'] as num? ?? 0) / 100)),
          ),
        if (ledger.restrictedCompensationCents > 0)
          ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.lock_outline, size: 18),
            title: const Text('Compensação restrita'),
            subtitle: const Text('Não disponível para compras ou faturas'),
            trailing: Text(money(ledger.restrictedCompensationCents / 100)),
          ),
      ],
    ),
  );
}

class _DetailCard extends StatelessWidget {
  final String title;
  final Widget child;
  final Widget? trailing;
  const _DetailCard({required this.title, required this.child, this.trailing});
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: DuoColors.orbitSurface,
      borderRadius: BorderRadius.circular(15),
      border: Border.all(color: DuoColors.orbitBorder),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          runSpacing: 8,
          children: [
            Text(
              title,
              style: const TextStyle(
                color: DuoColors.orbitTextPrimary,
                fontSize: 15,
                fontWeight: FontWeight.w600,
              ),
            ),
            ?trailing,
          ],
        ),
        const SizedBox(height: 10),
        child,
      ],
    ),
  );
}

class _DetailEmpty extends StatelessWidget {
  final String text;
  const _DetailEmpty({required this.text});
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 6),
    child: Row(
      children: [
        const Icon(
          Icons.receipt_long_outlined,
          size: 20,
          color: DuoColors.orbitAccent,
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            text,
            style: const TextStyle(
              fontSize: 12,
              color: DuoColors.orbitTextSecondary,
            ),
          ),
        ),
      ],
    ),
  );
}

class _CalendarValue extends StatelessWidget {
  final String label;
  final int? day;
  const _CalendarValue({required this.label, required this.day});
  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      const Icon(
        Icons.calendar_today_outlined,
        size: 17,
        color: DuoColors.orbitAccent,
      ),
      const SizedBox(width: 10),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              style: const TextStyle(
                fontSize: 12,
                color: DuoColors.orbitTextSecondary,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              day?.toString() ?? 'Não informado',
              style: const TextStyle(
                fontSize: 19,
                color: DuoColors.orbitTextPrimary,
              ),
            ),
          ],
        ),
      ),
    ],
  );
}

class _DetailAction extends StatelessWidget {
  final String label;
  final VoidCallback onTap;
  const _DetailAction({required this.label, required this.onTap});
  @override
  Widget build(BuildContext context) => Material(
    color: DuoColors.surfaceLight,
    borderRadius: BorderRadius.circular(14),
    child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(
          children: [
            Expanded(
              child: Text(
                label,
                style: const TextStyle(
                  fontSize: 13,
                  color: DuoColors.orbitTextPrimary,
                ),
              ),
            ),
            const Icon(
              Icons.chevron_right,
              color: DuoColors.orbitTextSecondary,
            ),
          ],
        ),
      ),
    ),
  );
}

class _InvoiceTile extends StatelessWidget {
  final CreditCardInvoiceModel invoice;
  final String Function(double) money;
  final VoidCallback onTap;
  const _InvoiceTile({
    required this.invoice,
    required this.money,
    required this.onTap,
  });
  @override
  Widget build(BuildContext context) => Material(
    color: DuoColors.surfaceLight,
    borderRadius: BorderRadius.circular(14),
    child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '${invoice.referenceMonth.toString().padLeft(2, '0')}/${invoice.referenceYear}',
                    style: const TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const Icon(
                  Icons.chevron_right,
                  color: DuoColors.orbitTextSecondary,
                ),
              ],
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 12,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  money(invoice.total),
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w600,
                    color: OrbitHomeTokens.balanceColor(-invoice.total),
                  ),
                ),
                _InvoiceBadge(invoice: invoice),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              'Vence em ${DateFormat("dd/MM/yyyy").format(invoice.dueDate)}',
              style: const TextStyle(
                color: DuoColors.orbitTextSecondary,
                fontSize: 13,
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class _PurchaseGroups extends StatelessWidget {
  final List<TransactionModel> purchases;
  final String Function(double) money;
  final ValueChanged<TransactionModel> onTap;
  final ValueChanged<TransactionModel>? onDefineResponsibilities;
  const _PurchaseGroups({
    required this.purchases,
    required this.money,
    required this.onTap,
    this.onDefineResponsibilities,
  });
  @override
  Widget build(BuildContext context) {
    if (purchases.isEmpty) {
      return const _DetailEmpty(text: 'Nenhuma compra encontrada.');
    }
    final sorted = [...purchases]..sort((a, b) => b.date.compareTo(a.date));
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final yesterday = DateTime(now.year, now.month, now.day - 1);
    final groups = <String, List<TransactionModel>>{};
    for (final purchase in sorted) {
      final date = purchase.date;
      final day = DateTime(date.year, date.month, date.day);
      final label = day == today
          ? 'Hoje'
          : day == yesterday
          ? 'Ontem'
          : DateFormat('dd/MM/yyyy').format(date);
      groups.putIfAbsent(label, () => []).add(purchase);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final group in groups.entries) ...[
          Padding(
            padding: const EdgeInsets.only(top: 6, bottom: 6),
            child: Text(
              group.key,
              style: const TextStyle(
                fontSize: 12,
                color: DuoColors.orbitTextSecondary,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          for (final purchase in group.value)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Column(
                children: [
                  _PurchaseTile(
                    transaction: purchase,
                    money: money,
                    onTap: () => onTap(purchase),
                  ),
                  if (purchase.responsibilityStatus ==
                          'pendingOwnerDefinition' &&
                      onDefineResponsibilities != null)
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton.icon(
                        onPressed: () => onDefineResponsibilities!(purchase),
                        icon: const Icon(Icons.group_outlined, size: 18),
                        label: const Text('Definir responsabilidades'),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ],
    );
  }
}

class _PurchaseTile extends StatelessWidget {
  final TransactionModel transaction;
  final String Function(double) money;
  final VoidCallback onTap;
  const _PurchaseTile({
    required this.transaction,
    required this.money,
    required this.onTap,
  });
  @override
  Widget build(BuildContext context) {
    final details = [
      transaction.category,
      if (transaction.subcategory.isNotEmpty) transaction.subcategory,
      if (transaction.items.isNotEmpty) '${transaction.items.length} itens',
      if (transaction.isInstallment &&
          transaction.installmentNumber != null &&
          transaction.installmentCount != null)
        'Parcela ${transaction.installmentNumber}/${transaction.installmentCount}',
    ].where((s) => s.isNotEmpty).join(' • ');
    final category = transaction.category.toLowerCase();
    final IconData icon;
    final Color color;
    if (category.contains('alimenta')) {
      icon = Icons.restaurant_outlined;
      color = const Color(0xFFE783A1);
    } else if (category.contains('transport')) {
      icon = Icons.directions_car_outlined;
      color = DuoColors.orbitAccent;
    } else if (category.contains('saúde') || category.contains('saude')) {
      icon = Icons.local_pharmacy_outlined;
      color = const Color(0xFFE783A1);
    } else if (category.contains('pet')) {
      icon = Icons.pets_outlined;
      color = const Color(0xFF63A7EF);
    } else {
      icon = Icons.shopping_bag_outlined;
      color = DuoColors.orbitAccent;
    }
    final description = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          transaction.description,
          style: const TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: DuoColors.orbitTextPrimary,
          ),
        ),
        if (details.isNotEmpty) ...[
          const SizedBox(height: 4),
          Text(
            details,
            style: const TextStyle(
              fontSize: 11,
              color: DuoColors.orbitTextSecondary,
            ),
          ),
        ],
      ],
    );
    final amount = Text(
      money(transaction.value),
      style: TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w600,
        color: transaction.type == 'income'
            ? OrbitHomeTokens.income
            : OrbitHomeTokens.red,
      ),
    );
    final date = Text(
      DateFormat('dd/MM/yyyy').format(transaction.date),
      style: const TextStyle(fontSize: 11, color: DuoColors.orbitTextSecondary),
    );
    return Material(
      color: DuoColors.surfaceLight,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.all(9),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final compact =
                  constraints.maxWidth < 250 ||
                  MediaQuery.textScalerOf(context).scale(14) > 18;
              return Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Container(
                    padding: const EdgeInsets.all(7),
                    decoration: BoxDecoration(
                      color: color.withValues(alpha: .13),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(icon, size: 20, color: color),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: compact
                        ? Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              description,
                              const SizedBox(height: 8),
                              Wrap(
                                spacing: 12,
                                runSpacing: 4,
                                children: [amount, date],
                              ),
                            ],
                          )
                        : description,
                  ),
                  if (!compact) ...[
                    const SizedBox(width: 8),
                    Flexible(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [date, const SizedBox(height: 6), amount],
                      ),
                    ),
                  ],
                  const SizedBox(width: 4),
                  const Icon(
                    Icons.chevron_right,
                    size: 20,
                    color: DuoColors.orbitTextSecondary,
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

class _EditCardDialog extends StatefulWidget {
  final CreditCardModel card;
  final List<WalletModel> wallets;
  const _EditCardDialog({required this.card, required this.wallets});
  @override
  State<_EditCardDialog> createState() => _EditCardDialogState();
}

class _EditCardDialogState extends State<_EditCardDialog> {
  late final TextEditingController _name;
  late final TextEditingController _digits;
  late final TextEditingController _limit;
  late final TextEditingController _closing;
  late final TextEditingController _due;
  late String? _walletId;
  late bool _sharedWithHousehold;

  @override
  void initState() {
    super.initState();
    final card = widget.card;
    _name = TextEditingController(text: card.name);
    _digits = TextEditingController(text: card.lastFourDigits ?? '');
    _limit = TextEditingController(
      text: (card.creditLimit ?? card.availableBalance).toStringAsFixed(2),
    );
    _closing = TextEditingController(text: card.closingDay?.toString() ?? '');
    _due = TextEditingController(text: card.dueDay?.toString() ?? '');
    _walletId = card.walletId;
    _sharedWithHousehold = card.sharedWithHousehold;
  }

  @override
  void dispose() {
    _name.dispose();
    _digits.dispose();
    _limit.dispose();
    _closing.dispose();
    _due.dispose();
    super.dispose();
  }

  void _submit() {
    final limit = _parseLimit(_limit.text);
    final closing = int.tryParse(_closing.text.trim());
    final due = int.tryParse(_due.text.trim());
    if (_name.text.trim().isEmpty ||
        limit == null ||
        (widget.card.isCredit && (closing == null || due == null))) {
      return;
    }
    Navigator.pop(
      context,
      widget.card.copyWith(
        name: _name.text.trim(),
        lastFourDigits: _digits.text.trim(),
        clearLastFourDigits: _digits.text.trim().isEmpty,
        creditLimit: widget.card.isCredit ? limit : null,
        closingDay: widget.card.isCredit ? closing : null,
        dueDay: widget.card.isCredit ? due : null,
        balanceAmount: widget.card.isBalance ? limit : null,
        walletId: _walletId,
        sharedWithHousehold: _sharedWithHousehold,
      ),
    );
  }

  double? _parseLimit(String value) {
    final normalized = value.trim();
    if (normalized.isEmpty) return null;

    if (normalized.contains(',')) {
      return double.tryParse(
        normalized.replaceAll('.', '').replaceAll(',', '.'),
      );
    }

    return double.tryParse(normalized);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Editar cartão'),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _name,
            decoration: const InputDecoration(labelText: 'Nome/apelido'),
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
            initialValue: _walletId ?? '',
            decoration: const InputDecoration(labelText: 'Carteira vinculada'),
            items: [
              const DropdownMenuItem(value: '', child: Text('Sem carteira')),
              ...widget.wallets.map(
                (wallet) => DropdownMenuItem(
                  value: wallet.id,
                  child: Text(wallet.name),
                ),
              ),
            ],
            onChanged: (value) => setState(
              () => _walletId = value == null || value.isEmpty ? null : value,
            ),
          ),
          const SizedBox(height: 12),
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            title: const Text('Disponibilidade'),
            subtitle: Text(
              _sharedWithHousehold
                  ? 'Nós · titularidade permanece sua'
                  : 'Só eu · cartão privado',
            ),
            value: _sharedWithHousehold,
            onChanged: (value) => setState(() => _sharedWithHousehold = value),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _digits,
            keyboardType: TextInputType.number,
            maxLength: 4,
            decoration: const InputDecoration(labelText: 'Últimos 4 dígitos'),
          ),
          TextField(
            controller: _limit,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(
              labelText: widget.card.isCredit ? 'Limite' : 'Saldo atual',
              prefixText: 'R\$ ',
            ),
          ),
          if (widget.card.isCredit)
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _closing,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: 'Fechamento'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    controller: _due,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: 'Vencimento'),
                  ),
                ),
              ],
            ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancelar'),
      ),
      FilledButton(onPressed: _submit, child: const Text('Salvar')),
    ],
  );
}

class _EmptyCardsState extends StatelessWidget {
  const _EmptyCardsState();

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(24),
      children: const [
        SizedBox(height: 80),
        Icon(
          Icons.credit_card_off_rounded,
          size: 56,
          color: DuoColors.textHint,
        ),
        SizedBox(height: 16),
        Text(
          'Nenhum cartão cadastrado',
          textAlign: TextAlign.center,
          style: TextStyle(
            color: DuoColors.textPrimary,
            fontSize: 18,
            fontWeight: FontWeight.w800,
          ),
        ),
        SizedBox(height: 8),
        Text(
          'Cadastre um cartão para organizar limites e faturas.',
          textAlign: TextAlign.center,
          style: TextStyle(color: DuoColors.textSecondary),
        ),
      ],
    );
  }
}

class _NewCardDialog extends StatefulWidget {
  final List<WalletModel> individualWallets;

  const _NewCardDialog({required this.individualWallets});

  @override
  State<_NewCardDialog> createState() => _NewCardDialogState();
}

class _NewCardDialogState extends State<_NewCardDialog> {
  late final TextEditingController _nameController;
  late final TextEditingController _digitsController;
  late final TextEditingController _limitController;
  late final TextEditingController _closingController;
  late final TextEditingController _dueController;
  String? _selectedWalletId;
  CardModality _modality = CardModality.credit;
  bool _sharedWithHousehold = false;

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController();
    _digitsController = TextEditingController();
    _limitController = TextEditingController();
    _closingController = TextEditingController();
    _dueController = TextEditingController();
  }

  @override
  void dispose() {
    _nameController.dispose();
    _digitsController.dispose();
    _limitController.dispose();
    _closingController.dispose();
    _dueController.dispose();
    super.dispose();
  }

  void _submit() {
    Navigator.pop(
      context,
      _NewCardDraft(
        name: _nameController.text.trim(),
        digits: _digitsController.text.trim(),
        amount: _limitController.text,
        closingDay: _closingController.text,
        dueDay: _dueController.text,
        walletId: _selectedWalletId,
        modality: _modality,
        sharedWithHousehold: _sharedWithHousehold,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Novo cartão'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _nameController,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: 'Nome do cartão',
                hintText: 'Ex.: Inter Gold',
              ),
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<CardModality>(
              initialValue: _modality,
              decoration: const InputDecoration(labelText: 'Tipo de cartão'),
              items: const [
                DropdownMenuItem(
                  value: CardModality.credit,
                  child: Text('Cartão de crédito'),
                ),
                DropdownMenuItem(
                  value: CardModality.balance,
                  child: Text('Cartão de saldo/benefício'),
                ),
              ],
              onChanged: (value) {
                if (value != null) setState(() => _modality = value);
              },
            ),
            const SizedBox(height: 12),
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              title: const Text('Disponibilidade'),
              subtitle: Text(
                _sharedWithHousehold
                    ? 'Nós · titularidade permanece sua'
                    : 'Só eu · cartão privado',
              ),
              value: _sharedWithHousehold,
              onChanged: (value) =>
                  setState(() => _sharedWithHousehold = value),
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              initialValue: _selectedWalletId ?? '',
              decoration: const InputDecoration(
                labelText: 'Carteira vinculada',
              ),
              items: [
                const DropdownMenuItem<String>(
                  value: '',
                  child: Text('Sem carteira'),
                ),
                ...widget.individualWallets.map(
                  (wallet) => DropdownMenuItem<String>(
                    value: wallet.id,
                    child: Text(wallet.name),
                  ),
                ),
              ].toList(growable: false),
              onChanged: (value) {
                setState(
                  () => _selectedWalletId = value == null || value.isEmpty
                      ? null
                      : value,
                );
              },
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _digitsController,
              keyboardType: TextInputType.number,
              maxLength: 4,
              decoration: const InputDecoration(
                labelText: 'Últimos 4 dígitos (opcional)',
                counterText: '',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _limitController,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: InputDecoration(
                labelText: _modality == CardModality.credit
                    ? 'Limite total'
                    : 'Saldo atual',
                prefixText: 'R\$ ',
              ),
            ),
            if (_modality == CardModality.credit) const SizedBox(height: 12),
            if (_modality == CardModality.credit)
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _closingController,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(labelText: 'Fecha dia'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextField(
                      controller: _dueController,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(labelText: 'Vence dia'),
                    ),
                  ),
                ],
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancelar'),
        ),
        FilledButton(onPressed: _submit, child: const Text('Criar')),
      ],
    );
  }
}

class _NewCardDraft {
  final String name;
  final String digits;
  final String amount;
  final String closingDay;
  final String dueDay;
  final String? walletId;
  final CardModality modality;
  final bool sharedWithHousehold;

  const _NewCardDraft({
    required this.name,
    required this.digits,
    required this.amount,
    required this.closingDay,
    required this.dueDay,
    required this.walletId,
    required this.modality,
    required this.sharedWithHousehold,
  });
}
