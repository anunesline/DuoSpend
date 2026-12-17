import 'package:flutter/material.dart';
import 'package:firebase_auth/firebase_auth.dart';

import '../../../../core/design_system/duo_colors.dart';
import '../../application/orbit_appearance_controller.dart';
import '../../data/orbit_reset_service.dart';
import '../../../orbit_intelligence/data/orbit_personality_preferences.dart';
import '../../../orbit_intelligence/domain/orbit_personality.dart';
import '../../../home/data/models/wallet_model.dart';
import '../../../home/data/repositories/wallet_repository.dart';

class OrbitSettingsPage extends StatefulWidget {
  final String? sharedWalletId;
  final List<String> sharedMemberIds;
  final WalletModel? sharedWallet;

  const OrbitSettingsPage({
    super.key,
    required this.sharedWalletId,
    required this.sharedMemberIds,
    this.sharedWallet,
  });

  @override
  State<OrbitSettingsPage> createState() => _OrbitSettingsPageState();
}

class _OrbitSettingsPageState extends State<OrbitSettingsPage> {
  late bool _divideExpensesEnabled;
  OrbitPersonality? _personality;

  @override
  void initState() {
    super.initState();
    _divideExpensesEnabled = widget.sharedWallet?.divideExpensesEnabled ?? true;
    _load();
  }

  Future<void> _load() async {
    await OrbitAppearanceController.instance.loadForCurrentUser();
    final userId = FirebaseAuth.instance.currentUser?.uid;
    if (userId != null) {
      _personality = await OrbitPersonalityPreferences.instance.loadPersonality(
        userId,
      );
    }
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: DuoColors.background,
      appBar: AppBar(title: const Text('Configurações')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
        children: [
          _sectionTitle('Aparência'),
          const SizedBox(height: 8),
          AnimatedBuilder(
            animation: OrbitAppearanceController.instance,
            builder: (context, _) {
              final current = OrbitAppearanceController.instance.themeMode;
              return _card([
                _themeTile('Escuro', ThemeMode.dark, current),
                _themeTile('Claro', ThemeMode.light, current),
                _themeTile(
                  'Usar configuração do sistema',
                  ThemeMode.system,
                  current,
                ),
              ]);
            },
          ),
          const SizedBox(height: 26),
          _sectionTitle('Personalidade do Orbit'),
          const SizedBox(height: 8),
          _card([
            for (final personality in OrbitPersonality.values)
              ListTile(
                title: Text(personality.label),
                trailing: Icon(
                  _personality == personality
                      ? Icons.radio_button_checked_rounded
                      : Icons.radio_button_unchecked_rounded,
                ),
                onTap: () => _selectPersonality(personality),
              ),
          ]),
          if (widget.sharedWalletId != null) ...[
            const SizedBox(height: 26),
            _sectionTitle('Orbit a Dois'),
            const SizedBox(height: 8),
            _card([
              SwitchListTile(
                title: const Text('Dividir despesas'),
                subtitle: const Text(
                  'Permite registrar a participação de cada membro e gerar acertos derivados.',
                ),
                value: _divideExpensesEnabled,
                onChanged: _setDivideExpenses,
              ),
            ]),
          ],
          const SizedBox(height: 26),
          _sectionTitle('Dados do Orbit'),
          const SizedBox(height: 8),
          _card([
            ListTile(
              leading: const Icon(Icons.restart_alt_rounded),
              title: const Text('Zerar meus dados'),
              subtitle: const Text(
                'Apaga somente seus dados individuais. Sua conta e o Orbit a Dois são preservados.',
              ),
              onTap: _resetMine,
            ),
            if (widget.sharedWalletId != null) ...[
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.people_outline_rounded),
                title: const Text('Reiniciar nosso Orbit'),
                subtitle: const Text(
                  'Temporariamente indisponível para preservar os dados financeiros.',
                ),
                onTap: _sharedReset,
              ),
            ],
          ]),
        ],
      ),
    );
  }

  Future<void> _selectPersonality(OrbitPersonality personality) async {
    final userId = FirebaseAuth.instance.currentUser?.uid;
    if (userId == null) return;
    await OrbitPersonalityPreferences.instance.savePersonality(
      userId,
      personality,
    );
    if (mounted) setState(() => _personality = personality);
  }

  Future<void> _setDivideExpenses(bool enabled) async {
    final wallet = widget.sharedWallet;
    if (wallet == null) return;
    setState(() => _divideExpensesEnabled = enabled);
    try {
      await WalletRepository().updateWallet(
        wallet.copyWith(divideExpensesEnabled: enabled),
      );
    } catch (_) {
      if (mounted) setState(() => _divideExpensesEnabled = !enabled);
      _message('Não foi possível salvar essa preferência.');
    }
  }

  Widget _themeTile(String title, ThemeMode value, ThemeMode current) {
    final selected = value == current;
    return ListTile(
      title: Text(title),
      trailing: Icon(
        selected
            ? Icons.radio_button_checked_rounded
            : Icons.radio_button_unchecked_rounded,
      ),
      onTap: () => OrbitAppearanceController.instance.setThemeMode(value),
    );
  }

  void _resetMine() {
    // Do not start the legacy sequence until the backend can resume it safely.
    _message(
      'O reset pessoal está indisponível para preservar seus dados financeiros.',
    );
  }

  void _sharedReset() {
    _message(OrbitResetService.sharedResetUnavailableMessage);
  }

  void _message(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Widget _sectionTitle(String text) => Text(
    text,
    style: const TextStyle(
      fontSize: 13,
      fontWeight: FontWeight.w700,
      color: DuoColors.textSecondary,
    ),
  );

  Widget _card(List<Widget> children) => Material(
    color: DuoColors.surface,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(18),
      side: const BorderSide(color: DuoColors.divider),
    ),
    child: Column(children: children),
  );
}
