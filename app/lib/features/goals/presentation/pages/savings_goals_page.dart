import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../../core/design_system/duo_colors.dart';
import '../../../../core/utils/money_parser.dart';
import '../../../home/data/models/wallet_model.dart';
import '../../../home/presentation/widgets/orbit_home_primitives.dart';
import '../../data/repositories/savings_goal_repository.dart';
import '../../domain/models/savings_goal.dart';
import '../../domain/models/savings_goal_movement.dart';
import '../controllers/savings_goals_controller.dart';
import '../widgets/goal_category_visuals.dart';
import '../widgets/orbit_goals_overview.dart';

enum _GoalListFilter { active, completed, archived }

enum _GoalsSection { overview, all }

enum _GoalCardAction { history, edit, share, archive, withdraw }

class SavingsGoalsPage extends StatefulWidget {
  final WalletModel contextWallet;
  final List<WalletModel> individualWallets;
  final List<WalletModel> scopeWallets;
  final String currentUserId;
  final SavingsGoalRepository? repository;

  const SavingsGoalsPage({
    super.key,
    required this.contextWallet,
    required this.individualWallets,
    this.scopeWallets = const [],
    required this.currentUserId,
    this.repository,
  });

  @override
  State<SavingsGoalsPage> createState() => _SavingsGoalsPageState();
}

class _SavingsGoalsPageState extends State<SavingsGoalsPage> {
  late final SavingsGoalsController controller;
  _GoalsSection selectedSection = _GoalsSection.overview;
  _GoalListFilter selectedFilter = _GoalListFilter.active;
  String? selectedGoalId;
  final Set<String> _movementRequests = {};

  @override
  void initState() {
    super.initState();
    controller = SavingsGoalsController(
      contextWallet: widget.contextWallet,
      scopeWallets: widget.scopeWallets,
      financialWallets: widget.individualWallets,
      currentUserId: widget.currentUserId,
      repository: widget.repository,
    );
    controller.loadGoals();
    unawaited(controller.loadPendingMovement());
  }

  String _money(double value) => NumberFormat.currency(
    locale: 'pt_BR',
    symbol: 'R\$',
    decimalDigits: 2,
  ).format(value);

  String _date(DateTime value) => DateFormat('dd/MM/yyyy').format(value);

  void _message(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(message), behavior: SnackBarBehavior.floating),
      );
  }

  Future<_GoalFormInput?> _goalForm({SavingsGoal? goal}) async {
    final name = TextEditingController(text: goal?.name ?? '');
    final target = TextEditingController(
      text: goal == null
          ? ''
          : goal.targetAmount.toStringAsFixed(2).replaceAll('.', ','),
    );
    DateTime? deadline = goal?.deadline;
    var category = goal?.category ?? SavingsGoalCategory.others;

    final result = await showModalBottomSheet<_GoalFormInput>(
      context: context,
      isScrollControlled: true,
      backgroundColor: DuoColors.orbitSurface,
      showDragHandle: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, setSheetState) => Padding(
          padding: EdgeInsets.fromLTRB(
            20,
            4,
            20,
            20 + MediaQuery.viewInsetsOf(context).bottom,
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  goal == null ? 'Novo sonho' : 'Editar sonho',
                  style: const TextStyle(
                    color: DuoColors.orbitTextPrimary,
                    fontSize: 21,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                const SizedBox(height: 6),
                const Text(
                  'Transforme um plano em uma meta que você pode acompanhar.',
                  style: TextStyle(
                    color: DuoColors.orbitTextSecondary,
                    fontSize: 12,
                  ),
                ),
                const SizedBox(height: 22),
                TextField(
                  controller: name,
                  autofocus: goal == null,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: const InputDecoration(
                    labelText: 'Nome da meta',
                    hintText: 'Ex.: Viagem dos sonhos',
                  ),
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: target,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: InputDecoration(
                    labelText: 'Quanto você quer guardar?',
                    prefixText: 'R\$ ',
                    helperText: goal == null
                        ? null
                        : 'Já guardado: ${_money(goal.savedAmount)}',
                  ),
                ),
                const SizedBox(height: 14),
                DropdownButtonFormField<SavingsGoalCategory>(
                  initialValue: category,
                  decoration: const InputDecoration(labelText: 'Categoria'),
                  items: SavingsGoalCategory.values
                      .map(
                        (item) => DropdownMenuItem(
                          value: item,
                          child: Row(
                            children: [
                              Icon(item.icon, color: item.accent, size: 18),
                              const SizedBox(width: 10),
                              Text(item.label),
                            ],
                          ),
                        ),
                      )
                      .toList(),
                  onChanged: (value) {
                    if (value != null) {
                      setSheetState(() => category = value);
                    }
                  },
                ),
                const SizedBox(height: 14),
                InkWell(
                  borderRadius: BorderRadius.circular(16),
                  onTap: () async {
                    final now = DateTime.now();
                    final today = DateTime(now.year, now.month, now.day);
                    final initial =
                        deadline != null && !deadline!.isBefore(today)
                        ? deadline!
                        : today.add(const Duration(days: 30));
                    final picked = await showDatePicker(
                      context: sheetContext,
                      initialDate: initial,
                      firstDate: today,
                      lastDate: DateTime(now.year + 30),
                      helpText: 'Prazo da meta',
                    );
                    if (picked != null && sheetContext.mounted) {
                      setSheetState(() => deadline = picked);
                    }
                  },
                  child: Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: DuoColors.orbitSurface,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: DuoColors.orbitBorder),
                    ),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.calendar_today_rounded,
                          color: DuoColors.orbitAccent,
                          size: 18,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            deadline == null
                                ? 'Adicionar prazo'
                                : 'Até ${_date(deadline!)}',
                            style: const TextStyle(
                              color: DuoColors.orbitTextPrimary,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        if (deadline != null)
                          IconButton(
                            onPressed: () =>
                                setSheetState(() => deadline = null),
                            icon: const Icon(Icons.close_rounded, size: 18),
                          ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 22),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: () {
                      final amount = parseMoneyInput(target.text);
                      if (name.text.trim().isEmpty ||
                          amount == null ||
                          amount <= 0) {
                        return;
                      }
                      Navigator.pop(
                        sheetContext,
                        _GoalFormInput(
                          name: name.text.trim(),
                          targetAmount: amount,
                          deadline: deadline,
                          category: category,
                        ),
                      );
                    },
                    icon: Icon(
                      goal == null ? Icons.add_rounded : Icons.check_rounded,
                    ),
                    label: Text(
                      goal == null ? 'Criar meta' : 'Salvar alterações',
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    // A rota do bottom sheet ainda pode estar executando a animação
    // de saída quando o Future de showModalBottomSheet é concluído.
    // Mantém os controllers vivos até o fechamento visual do formulário,
    // evitando que os TextFields usem controllers já descartados.
    await Future<void>.delayed(const Duration(milliseconds: 300));
    name.dispose();
    target.dispose();
    return result;
  }

  Future<void> _createGoal() async {
    final targetWallet = await _chooseGoalScope();
    if (targetWallet == null || !mounted) return;
    final input = await _goalForm();
    if (input == null || !mounted) return;
    final result = await controller.createGoal(
      name: input.name,
      targetAmount: input.targetAmount,
      deadline: input.deadline,
      category: input.category,
      targetWallet: targetWallet,
    );
    if (!mounted) return;
    _message(
      result == null
          ? controller.errorMessage ?? 'Não foi possível criar a meta.'
          : 'Meta criada. Um sonho a caminho ✨',
    );
  }

  Future<WalletModel?> _chooseGoalScope() {
    final solo = widget.scopeWallets
        .where((wallet) => wallet.isIndividual)
        .firstOrNull;
    final shared = widget.scopeWallets
        .where((wallet) => wallet.isShared)
        .firstOrNull;
    if (shared == null) return Future.value(solo ?? widget.contextWallet);
    return showModalBottomSheet<WalletModel>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: const Text('Eu'),
              onTap: () => Navigator.pop(context, solo ?? widget.contextWallet),
            ),
            ListTile(
              title: const Text('Nós'),
              onTap: () => Navigator.pop(context, shared),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _share(SavingsGoal goal) async {
    final shared = widget.scopeWallets
        .where((wallet) => wallet.isShared)
        .firstOrNull;
    if (shared == null) {
      _message('Não há carteira compartilhada disponível.');
      return;
    }
    final result = await controller.shareGoal(goal, shared);
    if (mounted)
      _message(
        result == null
            ? controller.errorMessage ?? 'Não foi possível compartilhar a meta.'
            : 'Meta compartilhada com Nós.',
      );
  }

  Future<void> _editGoal(SavingsGoal goal) async {
    final input = await _goalForm(goal: goal);
    if (input == null || !mounted) return;
    final result = await controller.updateGoal(
      goal: goal,
      name: input.name,
      targetAmount: input.targetAmount,
      deadline: input.deadline,
      category: input.category,
    );
    if (!mounted) return;
    _message(
      result == null
          ? controller.errorMessage ?? 'Não foi possível editar a meta.'
          : 'Meta atualizada.',
    );
  }

  Future<void> _showGoalActions(SavingsGoal goal) async {
    if (controller.isProcessing) return;
    final canEdit =
        !goal.isArchived && goal.createdByUserId == widget.currentUserId;
    final canArchive =
        !goal.isArchived && goal.createdByUserId == widget.currentUserId;
    final canShare =
        !widget.contextWallet.isShared &&
        goal.memberIds.length <= 1 &&
        goal.createdByUserId == widget.currentUserId &&
        widget.scopeWallets.any((wallet) => wallet.isShared);
    final canWithdraw = goal.savedAmount > 0 && !goal.isArchived;

    final action = await showModalBottomSheet<_GoalCardAction>(
      context: context,
      backgroundColor: DuoColors.orbitSurface,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.history_rounded),
              title: const Text('Histórico'),
              onTap: () => Navigator.pop(sheetContext, _GoalCardAction.history),
            ),
            if (canEdit)
              ListTile(
                leading: const Icon(Icons.edit_outlined),
                title: const Text('Editar'),
                onTap: () => Navigator.pop(sheetContext, _GoalCardAction.edit),
              ),
            if (canShare)
              ListTile(
                leading: const Icon(Icons.group_add_outlined),
                title: const Text('Compartilhar com Nós'),
                onTap: () => Navigator.pop(sheetContext, _GoalCardAction.share),
              ),
            if (canArchive)
              ListTile(
                leading: const Icon(Icons.archive_outlined),
                title: const Text('Arquivar'),
                onTap: () =>
                    Navigator.pop(sheetContext, _GoalCardAction.archive),
              ),
            if (canWithdraw)
              ListTile(
                leading: const Icon(Icons.remove_circle_outline_rounded),
                title: const Text('Retirar'),
                onTap: () =>
                    Navigator.pop(sheetContext, _GoalCardAction.withdraw),
              ),
          ],
        ),
      ),
    );

    if (!mounted || action == null) return;
    switch (action) {
      case _GoalCardAction.history:
        await _history(goal);
      case _GoalCardAction.edit:
        await _editGoal(goal);
      case _GoalCardAction.share:
        await _share(goal);
      case _GoalCardAction.archive:
        await _archive(goal);
      case _GoalCardAction.withdraw:
        await _move(goal, contribution: false);
    }
  }

  Future<void> _move(SavingsGoal goal, {required bool contribution}) async {
    if (controller.financialWallets.isEmpty) {
      _message('Crie uma carteira individual para movimentar esta meta.');
      return;
    }
    final amount = TextEditingController();
    var wallet = controller.financialWallets.first;
    final input = await showModalBottomSheet<_MovementInput>(
      context: context,
      isScrollControlled: true,
      backgroundColor: DuoColors.orbitSurface,
      showDragHandle: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, setSheetState) => Padding(
          padding: EdgeInsets.fromLTRB(
            20,
            4,
            20,
            20 + MediaQuery.viewInsetsOf(context).bottom,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                contribution ? 'Guardar neste sonho' : 'Retirar deste sonho',
                style: const TextStyle(
                  color: DuoColors.orbitTextPrimary,
                  fontSize: 20,
                  fontWeight: FontWeight.w900,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                contribution
                    ? 'Faltam ${_money(goal.remainingAmount)} para ${goal.name}.'
                    : 'Você tem ${_money(goal.savedAmount)} reservado.',
                style: const TextStyle(
                  color: DuoColors.orbitTextSecondary,
                  fontSize: 12,
                ),
              ),
              const SizedBox(height: 20),
              DropdownButtonFormField<String>(
                initialValue: wallet.id,
                decoration: InputDecoration(
                  labelText: contribution
                      ? 'Carteira de origem'
                      : 'Carteira de destino',
                ),
                items: controller.financialWallets
                    .map(
                      (item) => DropdownMenuItem(
                        value: item.id,
                        child: Text('${item.name} • ${_money(item.balance)}'),
                      ),
                    )
                    .toList(),
                onChanged: (id) {
                  if (id == null) return;
                  setSheetState(() {
                    wallet = controller.financialWallets.firstWhere(
                      (item) => item.id == id,
                    );
                  });
                },
              ),
              const SizedBox(height: 14),
              TextField(
                controller: amount,
                autofocus: true,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: const InputDecoration(
                  labelText: 'Valor',
                  prefixText: 'R\$ ',
                ),
              ),
              const SizedBox(height: 20),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: () {
                    final value = parseMoneyInput(amount.text);
                    if (value == null || value <= 0) return;
                    Navigator.pop(sheetContext, _MovementInput(wallet, value));
                  },
                  child: Text(contribution ? 'Guardar' : 'Retirar'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    amount.dispose();
    if (input == null || !mounted) return;
    final result = contribution
        ? await controller.contribute(
            goal: goal,
            sourceWallet: input.wallet,
            amount: input.amount,
          )
        : await controller.withdraw(
            goal: goal,
            destinationWallet: input.wallet,
            amount: input.amount,
          );
    if (!mounted) return;
    if (result != null) {
      await controller.loadMovements(result);
      if (!mounted) return;
    }
    _message(
      result == null
          ? controller.errorMessage ?? 'Não foi possível movimentar a meta.'
          : contribution
          ? 'Valor guardado ✨'
          : 'Valor devolvido à carteira.',
    );
  }

  Future<void> _recoverPendingMovement() async {
    final result = await controller.recoverPendingMovement();
    if (!mounted) return;
    if (result != null) {
      await controller.loadMovements(result);
      if (!mounted) return;
      _message(controller.pendingMovementNotice ?? 'Movimentação confirmada no servidor.');
    } else {
      _message(controller.errorMessage ?? controller.pendingMovementNotice ??
          'Ainda não foi possível verificar a movimentação.');
    }
  }

  Future<void> _history(SavingsGoal goal) async {
    final movements = await controller.loadMovements(goal);
    if (!mounted) return;
    if (movements == null) {
      _message(
        controller.errorMessage ?? 'Não foi possível carregar o histórico.',
      );
      return;
    }
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: DuoColors.orbitSurface,
      showDragHandle: true,
      builder: (context) => _HistorySheet(
        goal: goal,
        movements: movements,
        wallets: controller.financialWallets,
        currentUserId: widget.currentUserId,
        money: _money,
      ),
    );
  }

  Future<void> _archive(SavingsGoal goal) async {
    if (goal.savedAmount > 0) {
      _message('Retire todo o valor reservado antes de arquivar.');
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Arquivar meta?'),
        content: Text('“${goal.name}” ficará disponível no histórico.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Arquivar'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final result = await controller.archiveGoal(goal);
    if (!mounted) return;
    _message(
      result == null
          ? controller.errorMessage ?? 'Não foi possível arquivar a meta.'
          : 'Meta arquivada.',
    );
  }

  Future<void> _startContribution(SavingsGoal contextGoal) async {
    final activeGoals = controller.goals
        .where((goal) => goal.isActive)
        .toList();
    if (activeGoals.isEmpty) {
      _message('Não há uma meta ativa disponível para aporte.');
      return;
    }

    SavingsGoal? targetGoal;
    if (activeGoals.length == 1) {
      targetGoal = activeGoals.single;
    } else {
      targetGoal = await _chooseContributionGoal(
        activeGoals,
        contextGoal: contextGoal,
      );
    }
    if (targetGoal == null || !mounted) return;
    await _move(targetGoal, contribution: true);
  }

  Future<SavingsGoal?> _chooseContributionGoal(
    List<SavingsGoal> activeGoals, {
    required SavingsGoal contextGoal,
  }) {
    final ordered = [...activeGoals]
      ..sort((first, second) {
        if (first.id == contextGoal.id) return -1;
        if (second.id == contextGoal.id) return 1;
        return second.updatedAt.compareTo(first.updatedAt);
      });

    return showModalBottomSheet<SavingsGoal>(
      context: context,
      backgroundColor: DuoColors.orbitSurface,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: SizedBox(
          height: MediaQuery.sizeOf(sheetContext).height * .58,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(20, 2, 20, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Para qual meta?',
                      style: TextStyle(
                        color: DuoColors.orbitTextPrimary,
                        fontSize: 19,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    SizedBox(height: 4),
                    Text(
                      'Escolha onde o valor será guardado.',
                      style: TextStyle(
                        color: DuoColors.orbitTextSecondary,
                        fontSize: 11,
                      ),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1, color: DuoColors.divider),
              Expanded(
                child: ListView.separated(
                  padding: const EdgeInsets.all(16),
                  itemCount: ordered.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 9),
                  itemBuilder: (context, index) {
                    final goal = ordered[index];
                    return _ContributionGoalOption(
                      goal: goal,
                      isCurrent: goal.id == contextGoal.id,
                      money: _money,
                      onTap: () => Navigator.pop(sheetContext, goal),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _selectGoal(String goalId) {
    if (selectedGoalId == goalId) return;
    setState(() => selectedGoalId = goalId);
    SavingsGoal? goal;
    for (final item in controller.goals) {
      if (item.id == goalId) {
        goal = item;
        break;
      }
    }
    if (goal != null) {
      _movementRequests.add(goal.id);
      controller.loadMovements(goal);
    }
  }

  void _ensureMovementsLoaded(SavingsGoal goal) {
    if (_movementRequests.contains(goal.id) ||
        controller.movementsByGoal.containsKey(goal.id) ||
        controller.isLoadingHistoryFor(goal.id)) {
      return;
    }
    _movementRequests.add(goal.id);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !controller.movementsByGoal.containsKey(goal.id)) {
        controller.loadMovements(goal);
      }
    });
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final filteredGoals = controller.goals.where((goal) {
          return switch (selectedFilter) {
            _GoalListFilter.active => goal.isActive,
            _GoalListFilter.completed => goal.isCompleted && !goal.isArchived,
            _GoalListFilter.archived => goal.isArchived,
          };
        }).toList();

        SavingsGoal? selectedGoal;
        for (final goal in controller.goals) {
          if (goal.id == selectedGoalId) {
            selectedGoal = goal;
            break;
          }
        }
        if (selectedGoal == null) {
          for (final goal in controller.goals) {
            if (goal.isActive) {
              selectedGoal = goal;
              break;
            }
          }
        }
        if (selectedGoal == null) {
          for (final goal in controller.goals) {
            if (!goal.isArchived) {
              selectedGoal = goal;
              break;
            }
          }
        }
        if (selectedGoal == null && controller.goals.isNotEmpty) {
          selectedGoal = controller.goals.first;
        }
        if (selectedSection == _GoalsSection.overview && selectedGoal != null) {
          _ensureMovementsLoaded(selectedGoal);
        }

        return Scaffold(
          backgroundColor: DuoColors.orbitBackground,
          appBar: AppBar(
            backgroundColor: DuoColors.orbitBackground,
            foregroundColor: DuoColors.orbitTextPrimary,
            surfaceTintColor: Colors.transparent,
            title: const Text(
              'Metas e sonhos',
              style: TextStyle(fontWeight: FontWeight.w900, letterSpacing: -.4),
            ),
            actions: [
              IconButton(
                onPressed: controller.isProcessing ? null : _createGoal,
                tooltip: 'Nova meta',
                icon: const Icon(
                  Icons.add_circle_rounded,
                  color: DuoColors.orbitAccent,
                ),
              ),
              const SizedBox(width: 8),
            ],
          ),
          body: controller.isLoading
              ? const Center(
                  child: CircularProgressIndicator(
                    color: DuoColors.orbitAccent,
                  ),
                )
              : RefreshIndicator(
                  color: DuoColors.orbitAccent,
                  onRefresh: controller.loadGoals,
                  child: ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.fromLTRB(18, 10, 18, 44),
                    children: [
                      _GoalsSectionTabs(
                        selected: selectedSection,
                        onSelected: (value) => setState(() {
                          selectedSection = value;
                        }),
                      ),
                      const SizedBox(height: 14),
                      if (controller.pendingMovementNotice case final notice?) ...[
                        Container(
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: DuoColors.orbitSurface,
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(color: DuoColors.orbitAccent.withValues(alpha: .4)),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(notice, style: const TextStyle(color: DuoColors.orbitTextPrimary)),
                              if (controller.canRecoverPendingHere)
                                TextButton.icon(
                                  onPressed: controller.isProcessing ? null : _recoverPendingMovement,
                                  icon: const Icon(Icons.sync_rounded),
                                  label: const Text('Verificar ou retomar movimentação'),
                                ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 14),
                      ],
                      if (selectedSection == _GoalsSection.overview) ...[
                        if (selectedGoal == null)
                          _Empty(
                            filter: _GoalListFilter.active,
                            onCreate: _createGoal,
                          )
                        else if (selectedGoal case final goal) ...[
                          OrbitGoalHeroCard(
                            goal: goal,
                            formatMoney: _money,
                            formatDate: _date,
                            movements: controller.movementsByGoal[goal.id],
                            onActions: controller.isProcessing
                                ? null
                                : () => _showGoalActions(goal),
                          ),
                          if (goal.isActive) ...[
                            const SizedBox(height: 10),
                            SizedBox(
                              width: double.infinity,
                              height: 42,
                              child: FilledButton.icon(
                                onPressed: controller.isProcessing
                                    ? null
                                    : () => _startContribution(goal),
                                icon: const Icon(Icons.add_rounded, size: 18),
                                label: const Text(
                                  'Guardar',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                                style: FilledButton.styleFrom(
                                  backgroundColor: DuoColors.orbitAccent
                                      .withValues(alpha: .28),
                                  foregroundColor: DuoColors.orbitAccent,
                                  side: BorderSide(
                                    color: DuoColors.orbitAccent.withValues(
                                      alpha: .4,
                                    ),
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                ),
                              ),
                            ),
                          ],
                          const SizedBox(height: 12),
                          OrbitGoalMetrics(
                            goal: goal,
                            movements: controller.movementsByGoal[goal.id],
                            formatMoney: _money,
                          ),
                          const SizedBox(height: 18),
                          OrbitGoalProgressSection(
                            goal: goal,
                            movements: controller.movementsByGoal[goal.id],
                            isLoading: controller.isLoadingHistoryFor(goal.id),
                            formatMoney: _money,
                          ),
                          const SizedBox(height: 18),
                          OrbitGoalMovementsSection(
                            movements: controller.movementsByGoal[goal.id],
                            isLoading: controller.isLoadingHistoryFor(goal.id),
                            formatMoney: _money,
                            formatDate: _date,
                            onSeeAll: () => _history(goal),
                          ),
                          const SizedBox(height: 18),
                          OrbitGoalGuidanceSection(
                            goal: goal,
                            movements: controller.movementsByGoal[goal.id],
                          ),
                        ],
                      ] else ...[
                        const OrbitGoalsIntroCard(),
                        const SizedBox(height: 14),
                        _Filters(
                          selected: selectedFilter,
                          active: controller.goals
                              .where((g) => g.isActive)
                              .length,
                          completed: controller.goals
                              .where((g) => g.isCompleted && !g.isArchived)
                              .length,
                          archived: controller.goals
                              .where((g) => g.isArchived)
                              .length,
                          onSelected: (value) => setState(() {
                            selectedFilter = value;
                          }),
                        ),
                        const SizedBox(height: 14),
                        OrbitGoalsPortfolioOverview(
                          goals: controller.goals,
                          listGoals: filteredGoals,
                          selectedGoalId: selectedGoal?.id ?? '',
                          formatMoney: _money,
                          onGoalSelected: (goalId) {
                            _selectGoal(goalId);
                            setState(() {
                              selectedSection = _GoalsSection.overview;
                            });
                          },
                        ),
                      ],
                    ],
                  ),
                ),
        );
      },
    );
  }
}

class _GoalsSectionTabs extends StatelessWidget {
  final _GoalsSection selected;
  final ValueChanged<_GoalsSection> onSelected;

  const _GoalsSectionTabs({required this.selected, required this.onSelected});

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 43,
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: DuoColors.orbitCardSurface,
        borderRadius: BorderRadius.circular(13),
        border: Border.all(color: DuoColors.orbitBorder.withValues(alpha: .68)),
      ),
      child: Row(
        children: [
          _tab(_GoalsSection.overview, 'Visão geral'),
          _tab(_GoalsSection.all, 'Todas as metas'),
        ],
      ),
    );
  }

  Widget _tab(_GoalsSection section, String label) {
    final active = selected == section;
    return Expanded(
      child: InkWell(
        onTap: () => onSelected(section),
        borderRadius: BorderRadius.circular(10),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: active
                ? DuoColors.orbitAccent.withValues(alpha: .14)
                : Colors.transparent,
            border: active
                ? Border.all(
                    color: DuoColors.orbitAccent.withValues(alpha: .24),
                  )
                : null,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Text(
            label,
            style: TextStyle(
              color: active
                  ? DuoColors.orbitTextPrimary
                  : DuoColors.orbitTextSecondary,
              fontSize: 12,
              fontWeight: active ? FontWeight.w800 : FontWeight.w600,
            ),
          ),
        ),
      ),
    );
  }
}

class _ContributionGoalOption extends StatelessWidget {
  final SavingsGoal goal;
  final bool isCurrent;
  final String Function(double) money;
  final VoidCallback onTap;

  const _ContributionGoalOption({
    required this.goal,
    required this.isCurrent,
    required this.money,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: DuoColors.orbitSurface,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: isCurrent
                  ? DuoColors.orbitAccent.withValues(alpha: .55)
                  : DuoColors.orbitBorder,
            ),
          ),
          child: Row(
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: goal.category.accent.withValues(alpha: .15),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  goal.category.icon,
                  color: goal.category.accent,
                  size: 19,
                ),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            goal.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: DuoColors.orbitTextPrimary,
                              fontSize: 13,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                        if (isCurrent)
                          const Text(
                            'Atual',
                            style: TextStyle(
                              color: DuoColors.orbitAccent,
                              fontSize: 9,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${goal.progressPercentage.toStringAsFixed(0)}% • faltam ${money(goal.remainingAmount)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: DuoColors.orbitTextSecondary,
                        fontSize: 10.5,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              const Icon(
                Icons.chevron_right_rounded,
                color: DuoColors.textHint,
                size: 20,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Filters extends StatelessWidget {
  final _GoalListFilter selected;
  final int active;
  final int completed;
  final int archived;
  final ValueChanged<_GoalListFilter> onSelected;

  const _Filters({
    required this.selected,
    required this.active,
    required this.completed,
    required this.archived,
    required this.onSelected,
  });

  @override
  Widget build(BuildContext context) {
    Widget chip(_GoalListFilter value, String label, int count) => ChoiceChip(
      selected: selected == value,
      onSelected: (_) => onSelected(value),
      label: Text('$label ($count)'),
      backgroundColor: DuoColors.orbitSurface,
      selectedColor: DuoColors.orbitAccent.withValues(alpha: .12),
      side: BorderSide(color: DuoColors.orbitBorder.withValues(alpha: .68)),
      labelStyle: TextStyle(
        color: selected == value
            ? DuoColors.orbitAccent
            : DuoColors.orbitTextSecondary,
        fontSize: 11,
        fontWeight: FontWeight.w700,
      ),
    );
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          chip(_GoalListFilter.active, 'Ativas', active),
          const SizedBox(width: 8),
          chip(_GoalListFilter.completed, 'Realizadas', completed),
          const SizedBox(width: 8),
          chip(_GoalListFilter.archived, 'Arquivadas', archived),
        ],
      ),
    );
  }
}

class _Empty extends StatelessWidget {
  final _GoalListFilter filter;
  final VoidCallback onCreate;

  const _Empty({required this.filter, required this.onCreate});

  @override
  Widget build(BuildContext context) {
    final title = switch (filter) {
      _GoalListFilter.active => 'Qual é o próximo sonho?',
      _GoalListFilter.completed => 'Nenhum sonho realizado ainda',
      _GoalListFilter.archived => 'Nenhuma meta arquivada',
    };
    return Container(
      padding: const EdgeInsets.all(28),
      decoration: BoxDecoration(
        color: DuoColors.orbitSurface,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: DuoColors.orbitBorder),
      ),
      child: Column(
        children: [
          const Icon(
            Icons.auto_awesome_rounded,
            color: DuoColors.orbitAccent,
            size: 38,
          ),
          const SizedBox(height: 12),
          Text(
            title,
            style: const TextStyle(
              color: DuoColors.orbitTextPrimary,
              fontWeight: FontWeight.w800,
            ),
          ),
          if (filter == _GoalListFilter.active) ...[
            const SizedBox(height: 14),
            FilledButton.icon(
              onPressed: onCreate,
              icon: const Icon(Icons.add_rounded),
              label: const Text('Criar primeira meta'),
            ),
          ],
        ],
      ),
    );
  }
}

class _HistorySheet extends StatelessWidget {
  final SavingsGoal goal;
  final List<SavingsGoalMovement> movements;
  final List<WalletModel> wallets;
  final String currentUserId;
  final String Function(double) money;

  const _HistorySheet({
    required this.goal,
    required this.movements,
    required this.wallets,
    required this.currentUserId,
    required this.money,
  });

  String _wallet(String id) {
    for (final wallet in wallets) {
      if (wallet.id == id) return wallet.name;
    }
    return 'Carteira anterior';
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * .7,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Histórico do sonho',
                    style: TextStyle(
                      color: DuoColors.orbitTextPrimary,
                      fontSize: 19,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    goal.name,
                    style: const TextStyle(
                      color: DuoColors.orbitTextSecondary,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
            const Divider(height: 1, color: DuoColors.divider),
            Expanded(
              child: movements.isEmpty
                  ? const Center(
                      child: Text(
                        'Nenhuma movimentação ainda.',
                        style: TextStyle(color: DuoColors.orbitTextSecondary),
                      ),
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.all(20),
                      itemCount: movements.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 10),
                      itemBuilder: (context, index) {
                        final movement = movements[index];
                        final contribution = movement.isContribution;
                        final color = contribution
                            ? OrbitHomeTokens.income
                            : OrbitHomeTokens.red;
                        return Container(
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: DuoColors.orbitSurface,
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(color: DuoColors.orbitBorder),
                          ),
                          child: Row(
                            children: [
                              Container(
                                width: 40,
                                height: 40,
                                decoration: BoxDecoration(
                                  color: color.withValues(alpha: .14),
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                child: Icon(
                                  contribution
                                      ? Icons.add_rounded
                                      : Icons.remove_rounded,
                                  color: color,
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      contribution ? 'Guardado' : 'Retirado',
                                      style: const TextStyle(
                                        color: DuoColors.orbitTextPrimary,
                                        fontWeight: FontWeight.w800,
                                      ),
                                    ),
                                    const SizedBox(height: 3),
                                    Text(
                                      '${DateFormat('dd/MM/yyyy • HH:mm').format(movement.occurredAt)} • ${_wallet(movement.walletId)} • ${movement.createdByUserId == currentUserId ? 'Você' : 'Outro membro'}',
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: DuoColors.orbitTextSecondary,
                                        fontSize: 10,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              Text(
                                '${contribution ? '+' : '-'} ${money(movement.amount)}',
                                style: TextStyle(
                                  color: color,
                                  fontWeight: FontWeight.w900,
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _GoalFormInput {
  final String name;
  final double targetAmount;
  final DateTime? deadline;
  final SavingsGoalCategory category;

  const _GoalFormInput({
    required this.name,
    required this.targetAmount,
    required this.deadline,
    required this.category,
  });
}

class _MovementInput {
  final WalletModel wallet;
  final double amount;

  const _MovementInput(this.wallet, this.amount);
}
