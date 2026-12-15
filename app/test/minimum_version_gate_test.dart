import 'package:app/core/app_version/client_build.dart';
import 'package:app/core/app_version/minimum_version_gate.dart';
import 'package:app/features/household_routines/domain/models/household_list.dart';
import 'package:app/features/household_routines/domain/models/household_list_item.dart';
import 'package:app/features/household_routines/domain/models/household_routine.dart';
import 'package:app/features/household_routines/domain/models/household_task.dart';
import 'package:app/features/household_routines/domain/models/household_task_event.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// A02 / Etapa 1B — minimum client version (see app/docs/min_version_gate.md).
void main() {
  test('blocks only when minBuild is an int above the client build', () {
    expect(MinimumVersionConfig.blocks(null), isFalse);
    expect(MinimumVersionConfig.blocks('99'), isFalse);
    expect(MinimumVersionConfig.blocks(kOrbitClientBuild), isFalse);
    expect(MinimumVersionConfig.blocks(kOrbitClientBuild - 1), isFalse);
    expect(MinimumVersionConfig.blocks(kOrbitClientBuild + 1), isTrue);
  });

  test('every household document written by the app carries clientBuild', () {
    final at = DateTime.utc(2026, 12, 15);
    final task = HouseholdTask(
      id: 't',
      scopeId: 'user:aline',
      scope: HouseholdTaskScope.personal,
      title: 'Tarefa',
      status: HouseholdTaskStatus.completed,
      completedAt: at,
      completedByUserId: 'aline',
      createdAt: at,
      updatedAt: at,
    );
    final reopened = task.reopen(at: at, byUserId: 'aline');
    final maps = [
      task.toMap(),
      HouseholdRoutine(
        id: 'r',
        scopeId: 'user:aline',
        name: 'Rotina',
        steps: const [HouseholdRoutineStep(title: 'Passo')],
        createdAt: at,
        updatedAt: at,
      ).toMap(),
      HouseholdList(
        id: 'l',
        scopeId: 'user:aline',
        name: 'Lista',
        type: HouseholdListType.general,
        status: HouseholdListStatus.active,
        createdAt: at,
        updatedAt: at,
      ).toMap(),
      HouseholdListItem(
        id: 'i',
        listId: 'l',
        scopeId: 'user:aline',
        displayName: 'Item',
        identityKey: 'item',
        status: HouseholdListItemStatus.pending,
        createdAt: at,
        updatedAt: at,
      ).toMap(),
      HouseholdListItemPurchaseEvent(
        id: 'e',
        itemId: 'i',
        listId: 'l',
        scopeId: 'user:aline',
        displayName: 'Item',
        identityKey: 'item',
        purchasedAt: at,
      ).toMap(),
      HouseholdTaskEvent.reopened(completed: task, reopened: reopened).toMap(),
    ];
    for (final map in maps) {
      expect(map['clientBuild'], kOrbitClientBuild);
    }
  });

  Future<FakeFirebaseFirestore> pumpGate(
    WidgetTester tester, {
    Map<String, dynamic>? config,
  }) async {
    final firestore = FakeFirebaseFirestore();
    if (config != null) {
      await firestore.doc('appConfig/minimumVersion').set(config);
    }
    await tester.pumpWidget(
      MaterialApp(
        home: MinimumVersionGate(
          firestore: firestore,
          child: const Scaffold(body: Text('Orbit liberado')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return firestore;
  }

  testWidgets('without the config document the app is not blocked', (
    tester,
  ) async {
    await pumpGate(tester);
    expect(find.text('Orbit liberado'), findsOneWidget);
    expect(find.byType(UpdateRequiredScreen), findsNothing);
  });

  testWidgets('a minimum above this build shows the blocking screen', (
    tester,
  ) async {
    await pumpGate(tester, config: {'minBuild': kOrbitClientBuild + 1});
    expect(find.byType(UpdateRequiredScreen), findsOneWidget);
    expect(find.text('Atualize o Orbit'), findsOneWidget);
    expect(find.text('Orbit liberado'), findsNothing);
  });

  testWidgets('raising the minimum while the app is open blocks it at once', (
    tester,
  ) async {
    final firestore = await pumpGate(
      tester,
      config: {'minBuild': kOrbitClientBuild},
    );
    expect(find.text('Orbit liberado'), findsOneWidget);
    await firestore.doc('appConfig/minimumVersion').set({
      'minBuild': kOrbitClientBuild + 1,
    });
    await tester.pumpAndSettle();
    expect(find.byType(UpdateRequiredScreen), findsOneWidget);
  });
}
