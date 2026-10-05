import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:app/core/notifications/local_reminder_notification_service.dart';
import 'package:app/features/auth/data/repositories/user_repository.dart';
import 'package:app/features/household_routines/data/repositories/firestore_household_list_repository.dart';
import 'package:app/features/household_routines/data/repositories/firestore_household_routine_repository.dart';
import 'package:app/features/household_routines/data/repositories/firestore_household_task_repository.dart';
import 'package:app/features/household_routines/data/repositories/hybrid_household_task_reminder_repository.dart';
import 'package:app/features/household_routines/domain/models/household_routine.dart';
import 'package:app/features/household_routines/domain/models/household_task.dart';
import 'package:app/features/household_routines/domain/repositories/household_task_reminder_repository.dart';
import 'package:app/features/household_routines/domain/services/household_routine_service.dart';
import 'package:app/features/household_routines/domain/services/household_task_reminder_service.dart';
import 'package:app/features/household_routines/presentation/controllers/household_routines_controller.dart';

void main() {
  late FakeFirebaseFirestore firestore;
  late FirestoreHouseholdTaskRepository tasks;
  late FirestoreHouseholdRoutineRepository routines;
  late _Reminders reminders;
  late HouseholdRoutineService service;
  late HouseholdRoutinesController controller;

  setUp(() {
    firestore = FakeFirebaseFirestore();
    tasks = FirestoreHouseholdTaskRepository(firestore: firestore);
    routines = FirestoreHouseholdRoutineRepository(firestore: firestore);
    reminders = _Reminders();
    service = HouseholdRoutineService(
      taskRepository: tasks,
      routineRepository: routines,
    );
    controller = HouseholdRoutinesController(
      taskRepository: tasks,
      routineRepository: routines,
      listRepository: FirestoreHouseholdListRepository(firestore: firestore),
      routineService: service,
      reminderService: HouseholdTaskReminderService(repository: reminders),
      userRepository: UserRepository(firestore: firestore),
    );
  });

  tearDown(() => controller.dispose());

  test(
    'excluir tarefa pessoal remove apenas o alvo e cancela seu lembrete',
    () async {
      final solo = _task('solo');
      final shared = _task('shared', scopeId: 'household:aline|matheus');
      await tasks.saveTask(solo);
      await tasks.saveTask(shared);
      await controller.loadScopes([solo.scopeId, shared.scopeId]);

      expect(
        await controller.deleteTask(task: solo, currentUserId: 'aline'),
        isTrue,
      );

      expect(await tasks.getTaskById(solo.id), isNull);
      expect((await tasks.getTaskById(shared.id))?.toMap(), shared.toMap());
      expect(controller.tasks.map((task) => task.id), [shared.id]);
      expect(reminders.cancelled, [solo.id]);
    },
  );

  test(
    'tarefa compartilhada mantém autorização existente por membro, não responsável',
    () async {
      final task = _task('shared', scopeId: 'household:aline|matheus');
      await tasks.saveTask(task);

      expect(task.assigneeId, 'matheus');
      expect(
        await controller.deleteTask(task: task, currentUserId: 'aline'),
        isTrue,
      );
      expect(await tasks.getTaskById(task.id), isNull);
    },
  );

  test(
    'nega exclusão de tarefa pessoal alheia, compartilhada externa e usuário vazio',
    () async {
      for (final task in [
        _task('other', scopeId: 'user:matheus'),
        _task('external', scopeId: 'household:bia|matheus'),
      ]) {
        await tasks.saveTask(task);
        expect(
          await controller.deleteTask(task: task, currentUserId: 'aline'),
          isFalse,
        );
        expect((await tasks.getTaskById(task.id))?.toMap(), task.toMap());
      }
      expect(
        controller.canDeleteTask(task: _task('solo'), currentUserId: ''),
        isFalse,
      );
      expect(reminders.cancelled, isEmpty);
    },
  );

  test('revalida o escopo persistido da tarefa antes da exclusão', () async {
    final stale = _task('task');
    final saved = _task('task', scopeId: 'user:matheus');
    await tasks.saveTask(saved);

    expect(
      await controller.deleteTask(task: stale, currentUserId: 'aline'),
      isFalse,
    );
    expect((await tasks.getTaskById(saved.id))?.toMap(), saved.toMap());
    expect(reminders.cancelled, isEmpty);
  });

  test('falha ao cancelar lembrete impede remover a tarefa', () async {
    final task = _task('task');
    await tasks.saveTask(task);
    reminders.failCancellation = true;

    expect(
      await controller.deleteTask(task: task, currentUserId: 'aline'),
      isFalse,
    );
    expect((await tasks.getTaskById(task.id))?.toMap(), task.toMap());
    expect(controller.errorMessage, isNotNull);
  });

  test(
    'excluir rotina Solo cancela pendências e preserva histórico, outras rotinas e Nós',
    () async {
      final routine = _routine();
      final otherRoutine = _routine(id: 'other');
      final sharedRoutine = _routine(
        id: 'shared',
        scopeId: 'household:aline|matheus',
      );
      final completed = _task(
        'done',
        routineId: routine.id,
      ).complete(DateTime(2026, 10, 1, 12), completedByUserId: 'aline');
      final pending = _task(
        'pending',
        routineId: routine.id,
        previousTaskId: completed.id,
      );
      final cancelled = _task(
        'cancelled',
        routineId: routine.id,
      ).cancel(DateTime(2026, 10, 1));
      final otherTask = _task('other-task', routineId: otherRoutine.id);
      final sharedTask = _task(
        'shared-task',
        routineId: routine.id,
        scopeId: sharedRoutine.scopeId,
      );
      for (final saved in [routine, otherRoutine, sharedRoutine]) {
        await routines.saveRoutine(saved);
      }
      for (final task in [
        completed,
        pending,
        cancelled,
        otherTask,
        sharedTask,
      ]) {
        await tasks.saveTask(task);
      }
      await controller.loadScopes([routine.scopeId, sharedRoutine.scopeId]);

      expect(
        await controller.deleteRoutine(
          routine: routine,
          currentUserId: 'aline',
        ),
        isTrue,
      );

      expect(await routines.getRoutineById(routine.id), isNull);
      expect((await tasks.getTaskById(pending.id))?.isCancelled, isTrue);
      expect(
        (await tasks.getTaskById(pending.id))?.previousTaskId,
        completed.id,
      );
      expect((await tasks.getTaskById(pending.id))?.routineId, routine.id);
      for (final task in [completed, cancelled, otherTask, sharedTask]) {
        expect((await tasks.getTaskById(task.id))?.toMap(), task.toMap());
      }
      for (final saved in [otherRoutine, sharedRoutine]) {
        expect(
          (await routines.getRoutineById(saved.id))?.toMap(),
          saved.toMap(),
        );
      }
      expect(
        controller.routines.map((item) => item.id),
        isNot(contains(routine.id)),
      );
      expect(
        controller.pendingTasks.map((task) => task.id),
        isNot(contains(pending.id)),
      );
      expect(reminders.cancelled.toSet(), {
        completed.id,
        pending.id,
        cancelled.id,
      });
      expect(
        await service.completeTask(
          taskId: pending.id,
          completedAt: DateTime(2026, 10, 3),
        ),
        isNull,
      );
      expect((await tasks.getTasksByScope(routine.scopeId)), hasLength(4));
    },
  );

  test(
    'sem definição, o serviço existente não cria próxima etapa ou ciclo',
    () async {
      final orphanedPending = _task('late', routineId: 'removed-routine');
      await tasks.saveTask(orphanedPending);

      expect(
        await service.completeTask(
          taskId: orphanedPending.id,
          completedAt: DateTime(2026, 10, 3),
        ),
        isNull,
      );
      expect(
        await tasks.getTasksByScope(orphanedPending.scopeId),
        hasLength(1),
      );
    },
  );

  test(
    'exclusão de rotina é idempotente e não altera o histórico já cancelado',
    () async {
      final routine = _routine();
      final pending = _task('pending', routineId: routine.id);
      await routines.saveRoutine(routine);
      await tasks.saveTask(pending);

      expect(
        await controller.deleteRoutine(
          routine: routine,
          currentUserId: 'aline',
        ),
        isTrue,
      );
      final afterFirst = (await tasks.getTaskById(pending.id))!.toMap();
      expect(
        await controller.deleteRoutine(
          routine: routine,
          currentUserId: 'aline',
        ),
        isTrue,
      );
      expect((await tasks.getTaskById(pending.id))?.toMap(), afterFirst);
      expect(await routines.getRoutineById(routine.id), isNull);
    },
  );

  test(
    'rotina compartilhada não recebe política de exclusão inferida',
    () async {
      final routine = _routine(scopeId: 'household:aline|matheus');
      final pending = _task(
        'shared',
        routineId: routine.id,
        scopeId: routine.scopeId,
      );
      await routines.saveRoutine(routine);
      await tasks.saveTask(pending);

      expect(
        controller.canDeleteRoutine(routine: routine, currentUserId: 'aline'),
        isFalse,
      );
      expect(
        await controller.deleteRoutine(
          routine: routine,
          currentUserId: 'aline',
        ),
        isFalse,
      );
      expect(
        (await routines.getRoutineById(routine.id))?.toMap(),
        routine.toMap(),
      );
      expect((await tasks.getTaskById(pending.id))?.toMap(), pending.toMap());
      expect(reminders.cancelled, isEmpty);
    },
  );

  test(
    'nega rotina pessoal alheia e revalida rotina que mudou de escopo',
    () async {
      final own = _routine();
      final other = _routine(scopeId: 'user:matheus');
      await routines.saveRoutine(other);

      expect(
        await controller.deleteRoutine(routine: other, currentUserId: 'aline'),
        isFalse,
      );
      expect(
        await controller.deleteRoutine(routine: own, currentUserId: 'aline'),
        isFalse,
      );
      expect((await routines.getRoutineById(other.id))?.toMap(), other.toMap());
      expect(
        controller.canDeleteRoutine(routine: own, currentUserId: ''),
        isFalse,
      );
      expect(reminders.cancelled, isEmpty);
    },
  );

  test(
    'falha no cancelamento da rotina preserva definição e pendência',
    () async {
      final routine = _routine();
      final pending = _task('pending', routineId: routine.id);
      await routines.saveRoutine(routine);
      await tasks.saveTask(pending);
      reminders.failCancellation = true;

      expect(
        await controller.deleteRoutine(
          routine: routine,
          currentUserId: 'aline',
        ),
        isFalse,
      );
      expect(
        (await routines.getRoutineById(routine.id))?.toMap(),
        routine.toMap(),
      );
      expect((await tasks.getTaskById(pending.id))?.toMap(), pending.toMap());
    },
  );

  test(
    'cancelamento existente inclui UUIDs pelo payload exato e preserva outras tarefas',
    () async {
      final plugin = _NotificationPlugin([
        const PendingNotificationRequest(
          11,
          'Manual',
          'Alvo',
          'household_task:task',
        ),
        const PendingNotificationRequest(
          12,
          'Manual',
          'Alvo',
          'household_task:task',
        ),
        const PendingNotificationRequest(
          13,
          'Outra',
          'Outra',
          'household_task:task-extra',
        ),
        const PendingNotificationRequest(14, 'Outra', 'Outra', null),
      ]);
      final repository = HybridHouseholdTaskReminderRepository(
        taskRepository: tasks,
        auth: _Auth(),
        localNotifications: _ReadyNotifications(plugin),
      );

      await repository.cancelTaskReminder('task');

      expect(plugin.cancelled, ['task-due:task'.hashCode & 0x7fffffff, 11, 12]);
      expect(plugin.pending.map((item) => item.id), [13, 14]);
      await repository.cancelTaskReminder('task');
      expect(plugin.pending.map((item) => item.id), [13, 14]);
    },
  );
}

HouseholdTask _task(
  String id, {
  String scopeId = 'user:aline',
  String? routineId,
  String? previousTaskId,
}) => HouseholdTask(
  id: id,
  scopeId: scopeId,
  scope: scopeId.startsWith('household:')
      ? HouseholdTaskScope.shared
      : HouseholdTaskScope.personal,
  title: id,
  assigneeId: 'matheus',
  status: HouseholdTaskStatus.pending,
  dueAt: DateTime(2026, 10, 3, 12),
  createdAt: DateTime(2026, 10, 1),
  updatedAt: DateTime(2026, 10, 1),
  routineId: routineId,
  routineStepIndex: routineId == null ? null : 0,
  previousTaskId: previousTaskId,
);

HouseholdRoutine _routine({
  String id = 'routine',
  String scopeId = 'user:aline',
}) => HouseholdRoutine(
  id: id,
  scopeId: scopeId,
  name: 'Roupas',
  steps: const [
    HouseholdRoutineStep(title: 'Lavar'),
    HouseholdRoutineStep(title: 'Guardar'),
  ],
  repeatEveryDays: 7,
  createdAt: DateTime(2026, 10, 1),
  updatedAt: DateTime(2026, 10, 1),
);

class _Reminders extends Fake implements HouseholdTaskReminderRepository {
  final List<String> cancelled = [];
  bool failCancellation = false;

  @override
  Future<void> cancelTaskReminder(String taskId) async {
    if (failCancellation) {
      throw StateError('Local notification cancellation failed');
    }
    cancelled.add(taskId);
  }
}

class _Auth extends Fake implements FirebaseAuth {}

class _ReadyNotifications extends LocalReminderNotificationService {
  _ReadyNotifications(FlutterLocalNotificationsPlugin plugin)
    : super(plugin: plugin);

  @override
  Future<void> initialize() async {}
}

class _NotificationPlugin extends Fake
    implements FlutterLocalNotificationsPlugin {
  final List<PendingNotificationRequest> pending;
  final List<int> cancelled = [];

  _NotificationPlugin(this.pending);

  @override
  Future<List<PendingNotificationRequest>>
  pendingNotificationRequests() async => List.of(pending);

  @override
  Future<void> cancel({required int id, String? tag}) async {
    cancelled.add(id);
    pending.removeWhere((notification) => notification.id == id);
  }
}
