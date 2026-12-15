import 'package:app/features/auth/data/repositories/user_repository.dart';
import 'package:app/features/household_routines/data/repositories/firestore_household_list_repository.dart';
import 'package:app/features/household_routines/data/repositories/firestore_household_routine_repository.dart';
import 'package:app/features/household_routines/data/repositories/firestore_household_task_repository.dart';
import 'package:app/features/household_routines/domain/models/household_task.dart';
import 'package:app/features/household_routines/domain/models/household_task_reminder.dart';
import 'package:app/features/household_routines/domain/repositories/household_task_reminder_repository.dart';
import 'package:app/features/household_routines/domain/services/household_routine_service.dart';
import 'package:app/features/household_routines/domain/services/household_task_reminder_service.dart';
import 'package:app/features/household_routines/presentation/controllers/household_routines_controller.dart';
import 'package:app/features/household_routines/presentation/pages/household_task_detail_page.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final width in [320.0, 360.0]) {
    testWidgets('detail menu stays within ${width.toInt()}px with large text', (
      tester,
    ) async {
      _setViewport(tester, width);
      final harness = _Harness();
      addTearDown(harness.controller.dispose);
      var editCount = 0;
      await _openDetail(
        tester,
        harness,
        task: _task(),
        textScale: 1.6,
        onEdit: () async => editCount++,
        onCancel: () async {},
      );
      await tester.tap(find.byTooltip('Mais opções'));
      await tester.pumpAndSettle();
      for (final label in [
        'Editar tarefa',
        'Cancelar tarefa',
        'Excluir tarefa',
      ]) {
        final item = find.ancestor(
          of: find.text(label),
          matching: find.byType(PopupMenuItem<String>),
        );
        expect(item, findsOneWidget);
        final rect = tester.getRect(item);
        expect(rect.left, greaterThanOrEqualTo(0));
        expect(rect.right, lessThanOrEqualTo(width));
        expect(rect.top, greaterThanOrEqualTo(0));
        expect(rect.bottom, lessThanOrEqualTo(780));
      }
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Editar tarefa'));
      await tester.pumpAndSettle();
      expect(editCount, 1);
    });
  }

  testWidgets('cancelling deletion keeps task and reminder intact', (
    tester,
  ) async {
    final harness = _Harness();
    addTearDown(harness.controller.dispose);
    final task = _task();
    await harness.tasks.saveTask(task);
    await _openDetail(tester, harness, task: task);
    await _openDeleteConfirmation(tester);
    expect(await harness.tasks.getTaskById(task.id), isNotNull);
    expect(harness.reminders.cancelled, isEmpty);
    await tester.tap(find.widgetWithText(TextButton, 'Cancelar'));
    await tester.pumpAndSettle();
    expect(await harness.tasks.getTaskById(task.id), isNotNull);
    expect(harness.reminders.cancelled, isEmpty);
    expect(find.byType(HouseholdTaskDetailPage), findsOneWidget);
  });

  for (final shared in [false, true]) {
    testWidgets(
      'confirmed deletion respects ${shared ? 'shared' : 'Solo'} scope',
      (tester) async {
        final harness = _Harness();
        addTearDown(harness.controller.dispose);
        final task = _task(shared: shared);
        await harness.tasks.saveTask(task);
        await _openDetail(tester, harness, task: task);
        await _openDeleteConfirmation(tester);
        if (shared) {
          expect(
            find.text('A tarefa também será removida para os outros membros.'),
            findsOneWidget,
          );
        }
        await tester.tap(find.widgetWithText(FilledButton, 'Excluir'));
        await tester.pumpAndSettle();
        expect(await harness.tasks.getTaskById(task.id), isNull);
        expect(harness.reminders.cancelled, [task.id]);
        expect(find.byType(HouseholdTaskDetailPage), findsNothing);
        expect(find.text('Abrir tarefa'), findsOneWidget);
      },
    );
  }

  testWidgets('failed deletion keeps detail open and explains the failure', (
    tester,
  ) async {
    final harness = _Harness(failDeletion: true);
    addTearDown(harness.controller.dispose);
    final task = _task();
    await harness.tasks.saveTask(task);
    await _openDetail(tester, harness, task: task);
    await _openDeleteConfirmation(tester);
    await tester.tap(find.widgetWithText(FilledButton, 'Excluir'));
    await tester.pumpAndSettle();
    expect(find.text('Não foi possível remover a tarefa.'), findsOneWidget);
    expect(find.byType(HouseholdTaskDetailPage), findsOneWidget);
    expect(await harness.tasks.getTaskById(task.id), isNotNull);
    expect(tester.takeException(), isNull);
  });

  for (final shared in [false, true]) {
    testWidgets(
      'outsider never sees delete for ${shared ? 'shared' : 'personal'} task',
      (tester) async {
        final harness = _Harness();
        addTearDown(harness.controller.dispose);
        await _openDetail(
          tester,
          harness,
          task: _task(shared: shared),
          currentUserId: 'outsider',
          onEdit: () async {},
        );
        await tester.tap(find.byTooltip('Mais opções'));
        await tester.pumpAndSettle();
        expect(find.text('Editar tarefa'), findsOneWidget);
        expect(find.text('Excluir tarefa'), findsNothing);
      },
    );
  }

  testWidgets('reabrir tarefa concluída pede confirmação e registra histórico', (
    tester,
  ) async {
    final harness = _Harness();
    addTearDown(harness.controller.dispose);
    final completed = _task().copyWith(
      status: HouseholdTaskStatus.completed,
      completedAt: DateTime(2026, 10, 4, 21),
      completedByUserId: 'aline',
      repeatEveryDays: 0,
    );
    await harness.tasks.saveTask(completed);
    expect(
      harness.controller.canReopenTask(task: completed, currentUserId: 'aline'),
      isTrue,
    );
    await _openDetail(
      tester,
      harness,
      task: completed,
      onReopen: () async {
        await harness.controller.reopenTask(
          task: completed,
          currentUserId: 'aline',
        );
      },
    );
    await tester.tap(find.byTooltip('Mais opções'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Reabrir tarefa'));
    await tester.pumpAndSettle();
    expect(find.text('Reabrir tarefa?'), findsOneWidget);
    await tester.tap(find.text('Cancelar'));
    await tester.pumpAndSettle();
    expect((await harness.tasks.getTaskById('task'))!.isCompleted, isTrue);

    await tester.tap(find.byTooltip('Mais opções'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Reabrir tarefa'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Reabrir'));
    await tester.pumpAndSettle();
    final reopened = (await harness.tasks.getTaskById('task'))!;
    expect(reopened.isPending, isTrue);
    expect(reopened.reopenCount, 1);
    expect(find.text('Abrir tarefa'), findsOneWidget);

    await _openDetail(tester, harness, task: reopened);
    expect(find.text('Histórico de reaberturas'), findsOneWidget);
    expect(find.textContaining('Reaberta por'), findsOneWidget);
  });
}

void _setViewport(WidgetTester tester, double width) {
  tester.view.physicalSize = Size(width, 780);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _openDeleteConfirmation(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Mais opções'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Excluir tarefa'));
  await tester.pumpAndSettle();
  expect(find.text('Excluir tarefa?'), findsOneWidget);
}

Future<void> _openDetail(
  WidgetTester tester,
  _Harness harness, {
  required HouseholdTask task,
  String currentUserId = 'aline',
  double textScale = 1,
  Future<void> Function()? onEdit,
  Future<void> Function()? onCancel,
  Future<void> Function()? onReopen,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData.dark(useMaterial3: true),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => Navigator.push<void>(
              context,
              MaterialPageRoute(
                builder: (_) => HouseholdTaskDetailPage(
                  task: task,
                  controller: harness.controller,
                  currentUserId: currentUserId,
                  onEdit: onEdit,
                  onCancel: onCancel,
                  onReopen: onReopen,
                ),
              ),
            ),
            child: const Text('Abrir tarefa'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Abrir tarefa'));
  await tester.pumpAndSettle();
}

HouseholdTask _task({bool shared = false}) => HouseholdTask(
  id: 'task',
  scopeId: shared ? 'household:aline|matheus' : 'user:aline',
  scope: shared ? HouseholdTaskScope.shared : HouseholdTaskScope.personal,
  title: 'Organizar a casa',
  notes: 'Separar os materiais de limpeza.',
  assigneeId: shared ? 'matheus' : 'aline',
  status: HouseholdTaskStatus.pending,
  createdAt: DateTime(2026, 10, 3),
  updatedAt: DateTime(2026, 10, 3),
  dueAt: DateTime(2026, 10, 4, 22),
  repeatEveryDays: 7,
  reminderMinutesBefore: 15,
);

class _Harness {
  final _ReminderRepository reminders = _ReminderRepository();
  late final FirestoreHouseholdTaskRepository tasks;
  late final HouseholdRoutinesController controller;

  _Harness({bool failDeletion = false}) {
    final firestore = FakeFirebaseFirestore();
    tasks = failDeletion
        ? _FailingTaskRepository(firestore)
        : FirestoreHouseholdTaskRepository(firestore: firestore);
    final routines = FirestoreHouseholdRoutineRepository(firestore: firestore);
    controller = HouseholdRoutinesController(
      taskRepository: tasks,
      routineRepository: routines,
      listRepository: FirestoreHouseholdListRepository(firestore: firestore),
      routineService: HouseholdRoutineService(
        taskRepository: tasks,
        routineRepository: routines,
      ),
      reminderService: HouseholdTaskReminderService(repository: reminders),
      userRepository: UserRepository(firestore: firestore),
    );
  }
}

class _FailingTaskRepository extends FirestoreHouseholdTaskRepository {
  _FailingTaskRepository(FakeFirebaseFirestore firestore)
    : super(firestore: firestore);

  @override
  Future<void> deleteTask(String taskId) async =>
      throw StateError('write failed');
}

class _ReminderRepository implements HouseholdTaskReminderRepository {
  final List<String> cancelled = [];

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

  @override
  Future<void> scheduleTaskReminder({
    required HouseholdTask task,
    required DateTime remindAt,
  }) async {}
}
