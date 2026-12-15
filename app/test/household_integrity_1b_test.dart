import 'package:app/features/auth/data/repositories/user_repository.dart';
import 'package:app/features/household_routines/data/repositories/firestore_household_list_repository.dart';
import 'package:app/features/household_routines/data/repositories/firestore_household_routine_repository.dart';
import 'package:app/features/household_routines/data/repositories/firestore_household_task_repository.dart';
import 'package:app/features/household_routines/domain/models/household_list.dart';
import 'package:app/features/household_routines/domain/models/household_list_item.dart';
import 'package:app/features/household_routines/domain/models/household_routine.dart';
import 'package:app/features/household_routines/domain/models/household_task.dart';
import 'package:app/features/household_routines/domain/models/household_task_reminder.dart';
import 'package:app/features/household_routines/domain/repositories/household_task_reminder_repository.dart';
import 'package:app/features/household_routines/domain/services/household_routine_service.dart';
import 'package:app/features/household_routines/domain/services/household_task_reminder_service.dart';
import 'package:app/features/household_routines/domain/services/shopping_list_transaction_synchronizer.dart';
import 'package:app/features/household_routines/presentation/controllers/household_routines_controller.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

/// A02 / Etapa 1B — integrity of tasks, routines, lists and items.
void main() {
  late FakeFirebaseFirestore firestore;
  late FirestoreHouseholdTaskRepository tasks;
  late FirestoreHouseholdRoutineRepository routines;
  late FirestoreHouseholdListRepository lists;
  late HouseholdRoutineService service;
  late HouseholdRoutinesController controller;
  late _ReminderRepository reminders;

  const shared = 'household:aline|matheus';

  setUp(() {
    firestore = FakeFirebaseFirestore();
    reminders = _ReminderRepository();
    tasks = FirestoreHouseholdTaskRepository(firestore: firestore);
    routines = FirestoreHouseholdRoutineRepository(firestore: firestore);
    lists = FirestoreHouseholdListRepository(firestore: firestore);
    service = HouseholdRoutineService(
      taskRepository: tasks,
      routineRepository: routines,
    );
    controller = HouseholdRoutinesController(
      taskRepository: tasks,
      routineRepository: routines,
      listRepository: lists,
      routineService: service,
      reminderService: HouseholdTaskReminderService(repository: reminders),
      userRepository: UserRepository(firestore: firestore),
    );
  });

  Future<List<Map<String, dynamic>>> storedTasks() async =>
      (await firestore.collection('household_tasks').get()).docs
          .map((doc) => doc.data())
          .toList();

  HouseholdRoutine routine({int? repeatEveryDays, int steps = 2}) =>
      HouseholdRoutine(
        id: 'routine-1',
        scopeId: shared,
        name: 'Roupa',
        steps: [
          for (var i = 0; i < steps; i++)
            HouseholdRoutineStep(
              title: 'Etapa $i',
              delayAfterPrevious: const Duration(hours: 1),
              assigneeId: 'matheus',
            ),
        ],
        repeatEveryDays: repeatEveryDays,
        createdAt: DateTime.utc(2026, 12, 1),
        updatedAt: DateTime.utc(2026, 12, 1),
      );

  group('step 6 — completion and follow-up are atomic', () {
    test('routine and first step are written together', () async {
      final first = await service.createRoutine(
        routine: routine(),
        scope: HouseholdTaskScope.shared,
        startsAt: DateTime(2026, 12, 15, 9),
      );
      expect(await routines.getRoutineById('routine-1'), isNotNull);
      expect(await tasks.getTaskById(first.id), isNotNull);
      expect(first.routineStepIndex, 0);
    });

    test('next routine step has a stable id and is never duplicated', () async {
      final first = await service.createRoutine(
        routine: routine(),
        scope: HouseholdTaskScope.shared,
        startsAt: DateTime(2026, 12, 15, 9),
      );
      final completedAt = DateTime(2026, 12, 15, 10);
      final results = await Future.wait([
        service.completeTask(
          taskId: first.id,
          completedAt: completedAt,
          completedByUserId: 'aline',
        ),
        service.completeTask(
          taskId: first.id,
          completedAt: completedAt,
          completedByUserId: 'matheus',
        ),
      ]);
      final next = results.whereType<HouseholdTask>().first;
      expect(next.id, service.followUpTaskId(first.id));
      expect(next.routineStepIndex, 1);
      expect(next.previousTaskId, first.id);

      final stored = await storedTasks();
      expect(stored, hasLength(2));
      expect(
        stored.where((task) => task['routineStepIndex'] == 1),
        hasLength(1),
      );
      final completed = await tasks.getTaskById(first.id);
      expect(completed!.isCompleted, isTrue);

      // Completing again is a no-op: no third task.
      expect(
        await service.completeTask(taskId: first.id, completedAt: completedAt),
        isNull,
      );
      expect(await storedTasks(), hasLength(2));
    });

    test('single-step recurring routine starts its next cycle', () async {
      final first = await service.createRoutine(
        routine: routine(repeatEveryDays: 7, steps: 1),
        scope: HouseholdTaskScope.shared,
        startsAt: DateTime(2026, 12, 15, 9),
      );
      final nextCycle = await service.completeTask(
        taskId: first.id,
        completedAt: DateTime(2026, 12, 15, 10),
      );
      expect(nextCycle?.id, service.followUpTaskId(first.id));
      expect(nextCycle?.routineStepIndex, 0);
      expect(nextCycle?.dueAt, DateTime(2026, 12, 22, 10));
    });

    test('recurring task creates one next occurrence', () async {
      final task = HouseholdTask(
        id: 'recurring',
        scopeId: shared,
        scope: HouseholdTaskScope.shared,
        title: 'Lixo',
        status: HouseholdTaskStatus.pending,
        repeatEveryDays: 2,
        createdAt: DateTime.utc(2026, 12, 1),
        updatedAt: DateTime.utc(2026, 12, 1),
      );
      await tasks.saveTask(task);
      final next = await service.completeTask(
        taskId: task.id,
        completedAt: DateTime(2026, 12, 15, 8),
        completedByUserId: 'aline',
      );
      expect(next?.id, service.followUpTaskId(task.id));
      expect(next?.dueAt, DateTime(2026, 12, 17, 8));
      expect(
        service.followUpTaskId(next!.id),
        isNot(service.followUpTaskId(task.id)),
      );
      expect(await storedTasks(), hasLength(2));
      final completed = await tasks.getTaskById(task.id);
      expect(completed?.completedByUserId, 'aline');
    });

    test('follow-up ids keep a fixed length across many cycles', () {
      var id = 'f0b0c5d4-0000-4000-8000-000000000000';
      for (var i = 0; i < 50; i++) {
        id = service.followUpTaskId(id);
      }
      expect(id.length, 36);
    });
  });

  group('step 7 — a saved task keeps its context', () {
    test('moving a task between Pessoal and Compartilhada is refused', () async {
      final created = await controller.createTask(
        scopeId: 'user:aline',
        scope: HouseholdTaskScope.personal,
        title: 'Farmácia',
        assigneeId: 'aline',
      );
      final moved = await controller.updateTask(
        task: created!,
        scopeId: shared,
        scope: HouseholdTaskScope.shared,
        title: 'Farmácia',
      );
      expect(moved, isNull);
      expect(controller.errorMessage, contains('não muda depois de criada'));
      final stored = await tasks.getTaskById(created.id);
      expect(stored?.scopeId, 'user:aline');
      expect(stored?.scope, HouseholdTaskScope.personal);
    });
  });

  group('decision a — un-checking appends a reverted event', () {
    Future<(HouseholdList, HouseholdListItem)> purchasedItem() async {
      final list = await controller.createList(
        scopeId: shared,
        name: 'Mercado',
        type: HouseholdListType.shopping,
      );
      final item = await controller.createListItem(
        list: list!,
        displayName: 'Leite',
        createdBy: 'aline',
      );
      await controller.setListItemPurchased(
        item: item!,
        purchased: true,
        completedBy: 'aline',
      );
      return (list, controller.itemsForList(list.id).single);
    }

    Future<List<Map<String, dynamic>>> rawEvents() async =>
        (await firestore.collection('household_list_purchase_events').get())
            .docs
            .map((doc) => doc.data())
            .toList();

    test('the reversal cancels the purchase in history and counts', () async {
      final (list, item) = await purchasedItem();
      expect(item.isPurchased, isTrue);
      expect(await lists.getPurchaseEvents(scopeId: shared), hasLength(1));

      final ok = await controller.setListItemPurchased(
        item: item,
        purchased: false,
        completedBy: 'matheus',
      );
      expect(ok, isTrue);

      final raw = await rawEvents();
      expect(raw, hasLength(2), reason: 'history stays append-only');
      final purchase = raw.singleWhere((event) => event['source'] == null);
      final reversal = raw.singleWhere((event) => event['source'] == 'reverted');
      expect(reversal['revertsEventId'], purchase['id']);
      expect(reversal['purchasedBy'], 'matheus');
      expect(reversal['itemId'], item.id);
      expect(purchase.containsKey('revertsEventId'), isFalse);

      expect(await lists.getPurchaseEvents(scopeId: shared), isEmpty);
      expect(await controller.loadListPurchaseHistory(list), isEmpty);
      final restored = (await lists.getItemsByList(list.id)).single;
      expect(restored.isPurchased, isFalse);
      expect(restored.completedBy, isNull);

      // Buying it again counts once more.
      await controller.setListItemPurchased(
        item: restored,
        purchased: true,
        completedBy: 'aline',
      );
      expect(await lists.getPurchaseEvents(scopeId: shared), hasLength(1));
      expect(await rawEvents(), hasLength(3));
    });

    test('two devices un-checking the same purchase write one reversal', () async {
      final (list, item) = await purchasedItem();
      final results = await Future.wait([
        controller.setListItemPurchased(
          item: item,
          purchased: false,
          completedBy: 'aline',
        ),
        controller.setListItemPurchased(
          item: item,
          purchased: false,
          completedBy: 'matheus',
        ),
      ]);
      expect(results, everyElement(isTrue));
      final raw = await rawEvents();
      final purchase = raw.singleWhere((event) => event['source'] == null);
      final reversals = raw.where((event) => event['source'] == 'reverted');
      expect(reversals, hasLength(1));
      expect(reversals.single['id'], 'reverted_${purchase['id']}');
      expect(await lists.getPurchaseEvents(scopeId: shared), isEmpty);
      expect((await lists.getItemsByList(list.id)).single.isPurchased, isFalse);
    });

    test('un-checking an item without a recorded purchase writes no event', () async {
      final list = await controller.createList(
        scopeId: 'user:aline',
        name: 'Casa',
        type: HouseholdListType.general,
      );
      final item = await controller.createListItem(
        list: list!,
        displayName: 'Lâmpada',
        createdBy: 'aline',
      );
      // Legacy purchase: item marked purchased with no history event.
      await lists.saveItem(
        item!.markPurchased(at: DateTime(2026, 12, 1), by: 'aline'),
      );
      final legacy = (await lists.getItemsByList(list.id)).single;
      expect(
        await controller.setListItemPurchased(
          item: legacy,
          purchased: false,
          completedBy: 'aline',
        ),
        isTrue,
      );
      expect(await rawEvents(), isEmpty);
      expect((await lists.getItemsByList(list.id)).single.isPurchased, isFalse);
    });

    test('effective history drops reversals and what they revert', () {
      HouseholdListItemPurchaseEvent event(
        String id, {
        String? source,
        String? reverts,
      }) => HouseholdListItemPurchaseEvent(
        id: id,
        itemId: 'item',
        listId: 'list',
        scopeId: shared,
        displayName: 'Leite',
        identityKey: 'leite',
        purchasedAt: DateTime.utc(2026, 12, 1),
        source: source,
        revertsEventId: reverts,
      );
      final effective = HouseholdListItemPurchaseEvent.effective([
        event('p1'),
        event('r1', source: 'reverted', reverts: 'p1'),
        event('p2', source: 'financialTransaction'),
        event('p3'),
      ]);
      expect(effective.map((event) => event.id), ['p2', 'p3']);
    });
  });

  group('item 4 — purchase attributed to the paying partner', () {
    test('financial purchase events use the rule-derivable id', () async {
      final list = await controller.createList(
        scopeId: shared,
        name: 'Mercado',
        type: HouseholdListType.shopping,
      );
      final item = await controller.createListItem(
        list: list!,
        displayName: 'Leite',
        createdBy: 'aline',
      );
      final report = await ShoppingListTransactionSynchronizer(
        repository: lists,
      ).synchronize(
        scopeId: shared,
        transactionId: 'tx-123',
        purchasedAt: DateTime(2026, 12, 15, 10),
        purchasedBy: 'matheus',
        items: const [
          PurchasedTransactionItem(id: 'line-1', displayName: 'Leite'),
        ],
      );
      expect(report.matchedItems, 1);
      final events = (await firestore
              .collection('household_list_purchase_events')
              .get())
          .docs;
      expect(events.single.id, 'financial:tx-123:${item!.id}');
      expect(events.single.data()['sourceReferenceId'], 'tx-123:line-1');
      expect(events.single.data()['purchasedBy'], 'matheus');
      final stored = (await lists.getItemsByList(list.id)).single;
      expect(stored.completedBy, 'matheus');
      expect(stored.financialReferenceId, 'tx-123:line-1');
    });
  });

  group('decision c — deleting a list requires it to be empty', () {
    test('a list with items is refused and nothing is removed', () async {
      final list = await controller.createList(
        scopeId: shared,
        name: 'Mercado',
        type: HouseholdListType.shopping,
      );
      final item = await controller.createListItem(
        list: list!,
        displayName: 'Café',
        createdBy: 'aline',
      );
      expect(await controller.deleteEmptyList(list), isFalse);
      expect(
        controller.errorMessage,
        'Arquive esta lista para preservar seus itens e histórico.',
      );
      expect(await lists.getListById(list.id), isNotNull);
      expect((await lists.getItemsByList(list.id)).single.id, item!.id);
      expect(controller.lists.map((saved) => saved.id), contains(list.id));
    });

    test('an empty list is removed', () async {
      final list = await controller.createList(
        scopeId: 'user:aline',
        name: 'Viagem',
        type: HouseholdListType.general,
      );
      expect(await controller.deleteEmptyList(list!), isTrue);
      expect(controller.errorMessage, isNull);
      expect(await lists.getListById(list.id), isNull);
      expect(controller.lists.map((saved) => saved.id), isNot(contains(list.id)));
    });

    test('an archived list keeps its items and stays listable', () async {
      final list = await controller.createList(
        scopeId: shared,
        name: 'Feira',
        type: HouseholdListType.shopping,
      );
      await controller.createListItem(
        list: list!,
        displayName: 'Banana',
        createdBy: 'matheus',
      );
      expect(await controller.archiveList(list), isTrue);
      final archived = await lists.getListsByScope(shared, includeArchived: true);
      expect(archived.single.status, HouseholdListStatus.archived);
      expect(await lists.getListsByScope(shared), isEmpty);
      expect(await lists.getItemsByList(list.id), hasLength(1));
    });
  });

  group('decision d — reopening completed tasks', () {
    Future<List<Map<String, dynamic>>> history() async =>
        (await firestore.collection('household_task_events').get()).docs
            .map((doc) => doc.data())
            .toList()
          ..sort(
            (a, b) => (a['sequence'] as int).compareTo(b['sequence'] as int),
          );

    test('reopen removes the pending next step and records the completion', () async {
      final first = await service.createRoutine(
        routine: routine(),
        scope: HouseholdTaskScope.shared,
        startsAt: DateTime(2026, 12, 15, 9),
      );
      final next = await controller.completeTask(
        first.id,
        completedByUserId: 'matheus',
      );
      expect(next?.id, service.followUpTaskId(first.id));
      final completed = (await tasks.getTaskById(first.id))!;

      final reopened = await controller.reopenTask(
        task: completed,
        currentUserId: 'aline',
      );
      expect(reopened?.isPending, isTrue);
      expect(reopened?.completedAt, isNull);
      expect(reopened?.completedByUserId, isNull);
      expect(reopened?.reopenCount, 1);
      expect(reopened?.reopenedByUserId, 'aline');
      expect(await tasks.getTaskById(next!.id), isNull);
      expect(reminders.cancelled, contains(next.id));
      expect(controller.tasks.map((task) => task.id), isNot(contains(next.id)));

      final events = await history();
      expect(events, hasLength(1));
      expect(events.single['id'], 'reopen_${first.id}_1');
      expect(events.single['type'], 'reopened');
      expect(events.single['previousCompletedByUserId'], 'matheus');
      expect(
        events.single['previousCompletedAt'],
        completed.toMap()['completedAt'],
      );
      expect(events.single['actorUserId'], 'aline');
      expect(events.single['createdAt'], reopened!.toMap()['reopenedAt']);

      // Completing again recreates the same follow-up, without duplicates.
      final again = await controller.completeTask(
        first.id,
        completedByUserId: 'aline',
      );
      expect(again?.id, next.id);
      expect(
        (await storedTasks()).where((task) => task['routineStepIndex'] == 1),
        hasLength(1),
      );
    });

    test('every reopen appends its own entry without overwriting', () async {
      final task = HouseholdTask(
        id: 'chore',
        scopeId: shared,
        scope: HouseholdTaskScope.shared,
        title: 'Varrer',
        status: HouseholdTaskStatus.pending,
        createdAt: DateTime.utc(2026, 12, 1),
        updatedAt: DateTime.utc(2026, 12, 1),
      );
      await tasks.saveTask(task);
      for (final (completer, reopener) in [
        ('aline', 'matheus'),
        ('matheus', 'aline'),
        ('aline', 'aline'),
      ]) {
        await controller.completeTask(task.id, completedByUserId: completer);
        final done = (await tasks.getTaskById(task.id))!;
        expect(
          await controller.reopenTask(task: done, currentUserId: reopener),
          isNotNull,
        );
      }
      final events = await history();
      expect(events.map((event) => event['sequence']), [1, 2, 3]);
      expect(
        events.map((event) => event['previousCompletedByUserId']),
        ['aline', 'matheus', 'aline'],
      );
      expect(
        events.map((event) => event['actorUserId']),
        ['matheus', 'aline', 'aline'],
      );
      expect(
        (await controller.loadTaskHistory(task)).map((event) => event.sequence),
        [1, 2, 3],
      );
      expect((await tasks.getTaskById(task.id))!.reopenCount, 3);
    });

    test('reopen is refused when the next step already advanced', () async {
      final first = await service.createRoutine(
        routine: routine(steps: 3),
        scope: HouseholdTaskScope.shared,
        startsAt: DateTime(2026, 12, 15, 9),
      );
      final second = await controller.completeTask(first.id);
      await controller.completeTask(second!.id);
      final completedFirst = (await tasks.getTaskById(first.id))!;
      expect(
        await controller.reopenTask(task: completedFirst, currentUserId: 'aline'),
        isNull,
      );
      expect(controller.errorMessage, contains('próxima etapa'));
      expect((await tasks.getTaskById(first.id))!.isCompleted, isTrue);
      expect((await tasks.getTaskById(second.id))!.isCompleted, isTrue);
      expect(await history(), isEmpty);
    });

    test('only completed tasks of the caller scope can be reopened', () async {
      final pending = await controller.createTask(
        scopeId: 'user:aline',
        scope: HouseholdTaskScope.personal,
        title: 'Banco',
      );
      expect(
        controller.canReopenTask(task: pending!, currentUserId: 'aline'),
        isFalse,
      );
      expect(
        await controller.reopenTask(task: pending, currentUserId: 'aline'),
        isNull,
      );
      await controller.completeTask(pending.id, completedByUserId: 'aline');
      final done = (await tasks.getTaskById(pending.id))!;
      expect(
        controller.canReopenTask(task: done, currentUserId: 'matheus'),
        isFalse,
      );
      expect(
        controller.canReopenTask(task: done, currentUserId: 'aline'),
        isTrue,
      );
      final cancelled = await controller.createTask(
        scopeId: shared,
        scope: HouseholdTaskScope.shared,
        title: 'Cancelada',
      );
      await controller.cancelTask(cancelled!.id);
      expect(
        controller.canReopenTask(
          task: (await tasks.getTaskById(cancelled.id))!,
          currentUserId: 'aline',
        ),
        isFalse,
      );
    });

    test('a legacy follow-up linked by previousTaskId is also removed', () async {
      final task = HouseholdTask(
        id: 'legacy-recurring',
        scopeId: shared,
        scope: HouseholdTaskScope.shared,
        title: 'Regar plantas',
        status: HouseholdTaskStatus.completed,
        repeatEveryDays: 3,
        completedAt: DateTime(2026, 12, 10, 8),
        completedByUserId: 'matheus',
        createdAt: DateTime(2026, 12, 7),
        updatedAt: DateTime(2026, 12, 10, 8),
      );
      final legacyNext = HouseholdTask(
        id: 'f3a1c2d4-legacy-v4',
        scopeId: shared,
        scope: HouseholdTaskScope.shared,
        title: 'Regar plantas',
        status: HouseholdTaskStatus.pending,
        repeatEveryDays: 3,
        dueAt: DateTime.now().add(const Duration(days: 2)),
        createdAt: DateTime(2026, 12, 10, 8),
        updatedAt: DateTime(2026, 12, 10, 8),
        previousTaskId: task.id,
      );
      await tasks.saveTask(task);
      await tasks.saveTask(legacyNext);
      final reopened = await controller.reopenTask(
        task: task,
        currentUserId: 'aline',
      );
      expect(reopened?.isPending, isTrue);
      expect(await tasks.getTaskById(legacyNext.id), isNull);
      expect(reminders.cancelled, contains(legacyNext.id));
    });

    test('a reopened task with a future date gets its reminder back', () async {
      final dueAt = DateTime.now().add(const Duration(days: 1));
      final task = await controller.createTask(
        scopeId: 'user:aline',
        scope: HouseholdTaskScope.personal,
        title: 'Consulta',
        dueAt: dueAt,
      );
      await controller.completeTask(task!.id, completedByUserId: 'aline');
      reminders.scheduled.clear();
      await controller.reopenTask(
        task: (await tasks.getTaskById(task.id))!,
        currentUserId: 'aline',
      );
      expect(reminders.scheduled, [task.id]);
    });
  });

  group('step 1/3 — legacy documents stay coherent when rewritten', () {
    test('a legacy shared task without scope is read as shared', () async {
      await firestore.collection('household_tasks').doc('legacy').set({
        'id': 'legacy',
        'scopeId': shared,
        'title': 'Antiga',
        'status': 'pending',
        'createdAt': '2026-11-20T21:05:13.512',
        'updatedAt': '2026-11-20T21:05:13.512',
      });
      final legacy = await tasks.getTaskById('legacy');
      expect(legacy?.scope, HouseholdTaskScope.shared);
      final next = await service.completeTask(
        taskId: 'legacy',
        completedAt: DateTime(2026, 12, 15, 8),
      );
      expect(next, isNull);
      final stored = (await firestore
              .collection('household_tasks')
              .doc('legacy')
              .get())
          .data()!;
      expect(stored['scope'], 'shared');
      expect(stored['createdAt'], '2026-11-20T21:05:13.512');
      expect(stored['updatedAt'], endsWith('Z'));
      expect(stored['status'], 'completed');
    });
  });
}

class _ReminderRepository implements HouseholdTaskReminderRepository {
  final scheduled = <String>[];
  final cancelled = <String>[];

  @override
  Future<void> scheduleTaskReminder({
    required HouseholdTask task,
    required DateTime remindAt,
  }) async => scheduled.add(task.id);
  @override
  Future<void> cancelTaskReminder(String taskId) async => cancelled.add(taskId);
  @override
  Future<HouseholdTaskReminder?> getLatestReminder({
    required String taskId,
    required String senderUserId,
    required String recipientUserId,
  }) async => null;

  @override
  Future<void> saveReminder(HouseholdTaskReminder reminder) async {}
}
