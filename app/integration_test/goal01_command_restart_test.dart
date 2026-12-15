import 'dart:io';

import 'package:app/features/goals/data/repositories/savings_goal_movement_command_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _pidKey = 'orbit.goal.test.firstPid';
const _uid = 'goal01-restart-user';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const phase = String.fromEnvironment('ORBIT_GOAL01_PHASE');

  testWidgets('GOAL-01 pending command survives Android process restart: $phase',
      (tester) async {
    expect(Platform.isAndroid, true);
    expect(['write', 'recover'], contains(phase));
    final store = SharedPreferencesSavingsGoalMovementCommandStore();
    final prefs = await SharedPreferences.getInstance();

    if (phase == 'write') {
      expect(await store.read(_uid), isNull,
          reason: 'Fixture must not replace an existing financial command.');
      final command = PendingSavingsGoalMovement(
        userId: _uid,
        goalId: 'goal01-restart-goal',
        goalWalletId: 'goal01-restart-scope',
        walletId: 'goal01-restart-wallet',
        operationId: 'goal01-restart-operation',
        movementType: 'contribution',
        amount: 12.34,
        occurredAt: DateTime.utc(2026, 12, 11, 12),
      );
      expect((await store.saveIfVacant(command)).toMap(), command.toMap());
      expect(await prefs.setInt(_pidKey, pid), true);
      expect((await store.read(_uid))?.operationId, command.operationId);
      return;
    }

    final previousPid = prefs.getInt(_pidKey);
    expect(previousPid, isNotNull);
    expect(pid, isNot(previousPid), reason: 'A controller-only restart is insufficient.');
    final command = await store.read(_uid);
    expect(command, isNotNull);
    expect(command!.operationId, 'goal01-restart-operation');
    expect(command.amount, 12.34);
    expect(command.walletId, 'goal01-restart-wallet');
    expect(await store.read('goal01-other-user'), isNull);
    await store.removeIfMatches(command);
    expect(await store.read(_uid), isNull);
    expect(await prefs.remove(_pidKey), true);
  });
}
