import 'package:flutter/material.dart';

import '../../../../core/design_system/duo_colors.dart';
import '../../../home/presentation/widgets/orbit_home_chrome.dart';
import '../../../home/presentation/widgets/orbit_home_primitives.dart';
import '../widgets/routines_context_menu.dart';
import '../../domain/models/household_list.dart';
import '../../domain/models/household_task.dart';
import '../../domain/services/household_scope_id.dart';
import '../controllers/household_routines_controller.dart';
import 'household_lists_page.dart';
import 'household_routines_page.dart';

class HouseholdRoutinesHubPage extends StatefulWidget {
  final HouseholdRoutinesController controller;
  final String currentUserId;

  /// Kept temporarily for call-site compatibility. Household identity is no
  /// longer derived from a financial wallet id.
  final String? sharedHouseholdId;
  final List<String> sharedMemberIds;
  final VoidCallback? onHome;
  final VoidCallback? onFinance;
  final VoidCallback? onAi;
  final VoidCallback? onCreate;

  const HouseholdRoutinesHubPage({
    super.key,
    required this.controller,
    required this.currentUserId,
    this.sharedHouseholdId,
    this.sharedMemberIds = const [],
    this.onHome,
    this.onFinance,
    this.onAi,
    this.onCreate,
  });

  bool get hasSharedHousehold {
    final members = sharedMemberIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toSet();
    return members.length >= 2 && members.contains(currentUserId.trim());
  }

  @override
  State<HouseholdRoutinesHubPage> createState() =>
      _HouseholdRoutinesHubPageState();
}

class _HouseholdRoutinesHubPageState extends State<HouseholdRoutinesHubPage> {
  _HubSection _section = _HubSection.personal;

  bool get _showLists => _section == _HubSection.lists;
  final GlobalKey<HouseholdRoutinesPageState> _tasksPageKey = GlobalKey();

  String get _personalScopeId =>
      HouseholdScopeId.personal(widget.currentUserId);

  void _showUnavailable(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(message), behavior: SnackBarBehavior.floating),
      );
  }

  Future<void> _runOnTasksPage(
    Future<void> Function(HouseholdRoutinesPageState page) action, {
    required String unavailableMessage,
  }) async {
    if (_showLists) {
      setState(() => _section = _HubSection.personal);
      await WidgetsBinding.instance.endOfFrame;
    }

    // The task page is intentionally kept behind the Lists view. Wait for its
    // state to be mounted before routing an action through the GlobalKey;
    // invoking a nullable currentState used to turn this into a silent no-op.
    var page = _tasksPageKey.currentState;
    if (page == null || !page.mounted) {
      await WidgetsBinding.instance.endOfFrame;
      page = _tasksPageKey.currentState;
    }
    if (page == null || !page.mounted) {
      if (mounted) _showUnavailable(unavailableMessage);
      return;
    }

    try {
      await action(page);
    } catch (_) {
      if (mounted) {
        _showUnavailable('Não foi possível abrir esta ação. Tente novamente.');
      }
    }
  }

  bool get _canCreateInSelectedScope =>
      _section != _HubSection.shared || widget.hasSharedHousehold;

  void _createListForSelectedScope({bool shopping = false}) {
    if (!_canCreateInSelectedScope) {
      _showUnavailable(
        'Conecte seu parceiro para criar no espaço compartilhado.',
      );
      return;
    }
    _createList(
      _section == _HubSection.shared && widget.hasSharedHousehold
          ? HouseholdScopeId.shared(widget.sharedMemberIds)
          : _personalScopeId,
      initialType: shopping ? HouseholdListType.shopping : null,
    );
  }

  Future<void> _createList(
    String scopeId, {
    HouseholdListType? initialType,
  }) async {
    final name = TextEditingController();
    var type = initialType ?? HouseholdListType.general;
    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          backgroundColor: DuoColors.orbitCardSurface,
          surfaceTintColor: Colors.transparent,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: BorderSide(
              color: DuoColors.orbitBorder.withValues(alpha: .55),
            ),
          ),
          title: Text(
            type == HouseholdListType.shopping
                ? 'Nova lista de compras'
                : 'Nova lista',
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: name,
                autofocus: true,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(labelText: 'Nome da lista'),
              ),
              const SizedBox(height: 14),
              SegmentedButton<HouseholdListType>(
                segments: const [
                  ButtonSegment(
                    value: HouseholdListType.general,
                    icon: Icon(Icons.list_alt_rounded),
                    label: Text('Geral'),
                  ),
                  ButtonSegment(
                    value: HouseholdListType.shopping,
                    icon: Icon(Icons.shopping_cart_outlined),
                    label: Text('Compras'),
                  ),
                ],
                selected: {type},
                onSelectionChanged: initialType == null
                    ? (selection) =>
                          setDialogState(() => type = selection.first)
                    : null,
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Cancelar'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Criar'),
            ),
          ],
        ),
      ),
    );
    if (saved == true) {
      final created = await widget.controller.createList(
        scopeId: scopeId,
        name: name.text,
        type: type,
      );
      if (created != null && mounted) {
        setState(() => _section = _HubSection.lists);
      } else if (mounted) {
        _showUnavailable('Não foi possível criar a lista. Tente novamente.');
      }
    }
    await Future<void>.delayed(const Duration(milliseconds: 250));
    name.dispose();
  }


  @override
  Widget build(BuildContext context) {
    final sharedScopeId = widget.hasSharedHousehold
        ? HouseholdScopeId.shared(widget.sharedMemberIds)
        : null;
    final loadScopeIds = <String>[_personalScopeId, ?sharedScopeId];
    final members = <String>{
      widget.currentUserId,
      if (sharedScopeId != null) ...HouseholdScopeId.members(sharedScopeId),
    }.toList(growable: false);
    final shared = _section == _HubSection.shared;
    final selectedScopeId = shared ? sharedScopeId : _personalScopeId;

    return Scaffold(
      backgroundColor: DuoColors.orbitBackground,
      appBar: AppBar(
        automaticallyImplyLeading: false,
        toolbarHeight: 64,
        backgroundColor: DuoColors.orbitBackground,
        foregroundColor: DuoColors.orbitTextPrimary,
        surfaceTintColor: Colors.transparent,
        title: const Text(
          'Rotinas',
          style: TextStyle(
            fontSize: 24,
            fontWeight: FontWeight.w600,
            letterSpacing: -.5,
          ),
        ),
        actions: [
          RoutinesContextMenu(
            tooltip: 'Mais opções de Rotinas',
            items: const [
              PopupMenuItem(value: 'refresh', child: Text('Atualizar')),
            ],
            onSelected: (value) {
              if (value == 'refresh') {
                widget.controller.loadScopes(loadScopeIds);
              }
            },
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
            child: Container(
              padding: const EdgeInsets.all(4),
              decoration: BoxDecoration(
                color: DuoColors.orbitSurface,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: DuoColors.orbitBorder),
              ),
              child: Row(
                children: [
                  for (final section in _HubSection.values)
                    Expanded(
                      child: _ScopeTab(
                        section: section,
                        selected: _section == section,
                        onTap: () => setState(() => _section = section),
                      ),
                    ),
                ],
              ),
            ),
          ),
          Expanded(
            child: IndexedStack(
              index: _showLists ? 1 : 0,
              children: [
                HouseholdRoutinesPage(
                  key: _tasksPageKey,
                  controller: widget.controller,
                  scopeId: selectedScopeId ?? _personalScopeId,
                  scope: shared && sharedScopeId != null
                      ? HouseholdTaskScope.shared
                      : HouseholdTaskScope.personal,
                  visibleScopeId: shared && sharedScopeId == null
                      ? 'unconnected-shared-scope'
                      : selectedScopeId,
                  sharedUnavailable: shared && sharedScopeId == null,
                  memberIds: members,
                  currentUserId: widget.currentUserId,
                  loadScopeIds: loadScopeIds,
                  sharedScopeId: sharedScopeId,
                  onCreateList: () => _createList(
                    selectedScopeId ?? _personalScopeId,
                  ),
                  onCreateShoppingList: () => _createList(
                    selectedScopeId ?? _personalScopeId,
                    initialType: HouseholdListType.shopping,
                  ),
                ),
                HouseholdListsPage(
                  key: const ValueKey('lists-unified'),
                  controller: widget.controller,
                  scopeId: _personalScopeId,
                  sharedScopeId: sharedScopeId,
                  currentUserId: widget.currentUserId,
                  showFloatingAction: false,
                ),
              ],
            ),
          ),
        ],
      ),
      bottomNavigationBar: widget.onCreate == null
          ? null
          : OrbitHomeNavigation(
              routinesActive: true,
              onHome: widget.onHome ?? () {},
              onFinance: widget.onFinance ?? () {},
              onRoutines: () {},
              onAi: widget.onAi ?? () {},
              onCreate: widget.onCreate,
            ),
    );
  }
}

enum _HubSection { personal, shared, lists }

class _ScopeTab extends StatelessWidget {
  final _HubSection section;
  final bool selected;
  final VoidCallback onTap;
  const _ScopeTab({
    required this.section,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final label = switch (section) {
      _HubSection.personal => 'Minhas',
      _HubSection.shared => 'Compartilhadas',
      _HubSection.lists => 'Listas',
    };
    return Semantics(
      selected: selected,
      button: true,
      label: section == _HubSection.personal ? 'Minhas, espaço pessoal' : label,
      child: Material(
        color: selected
            ? DuoColors.orbitAccent.withValues(alpha: .15)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(10),
          child: Container(
            constraints: const BoxConstraints(minHeight: 44),
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 8),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              border: selected
                  ? Border.all(
                      color: DuoColors.orbitAccent.withValues(alpha: .4),
                    )
                  : null,
            ),
            child: Text(
              label,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                color: selected
                    ? DuoColors.orbitTextPrimary
                    : DuoColors.orbitTextSecondary,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
