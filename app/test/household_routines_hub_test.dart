import 'dart:io';
import 'dart:ui' as ui;

import 'package:app/core/design_system/duo_colors.dart';
import 'package:app/features/auth/data/repositories/user_repository.dart';
import 'package:app/features/home/presentation/widgets/orbit_home_chrome.dart';
import 'package:app/features/household_routines/data/repositories/firestore_household_list_repository.dart';
import 'package:app/features/household_routines/data/repositories/firestore_household_routine_repository.dart';
import 'package:app/features/household_routines/data/repositories/firestore_household_task_repository.dart';
import 'package:app/features/household_routines/domain/models/household_list.dart';
import 'package:app/features/household_routines/domain/models/household_list_item.dart';
import 'package:app/features/household_routines/presentation/pages/household_list_detail_page.dart';
import 'package:app/features/household_routines/presentation/pages/household_lists_page.dart';
import 'package:app/features/household_routines/domain/models/household_routine.dart';
import 'package:app/features/household_routines/domain/models/household_task.dart';
import 'package:app/features/household_routines/domain/models/household_task_reminder.dart';
import 'package:app/features/household_routines/domain/repositories/household_task_reminder_repository.dart';
import 'package:app/features/household_routines/domain/services/household_routine_service.dart';
import 'package:app/features/household_routines/domain/services/household_task_reminder_service.dart';
import 'package:app/features/household_routines/presentation/controllers/household_routines_controller.dart';
import 'package:app/features/household_routines/presentation/pages/household_routines_hub_page.dart';
import 'package:app/features/household_routines/presentation/pages/create_household_routine_page.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _capture = bool.fromEnvironment('ORBIT_CAPTURE');
const _fontPath = String.fromEnvironment('ORBIT_QA_FONT');
const _iconsPath = String.fromEnvironment('ORBIT_QA_ICONS');

class _Reminders extends HouseholdTaskReminderRepository {
  final cancelled = <String>[];
  @override
  Future<void> cancelTaskReminder(String taskId) async => cancelled.add(taskId);
  @override
  Future<void> saveReminder(HouseholdTaskReminder reminder) async {}
  @override
  Future<HouseholdTaskReminder?> getLatestReminder({
    required String taskId,
    required String senderUserId,
    required String recipientUserId,
  }) async => null;
}

class _Harness {
  final db = FakeFirebaseFirestore();
  final reminders = _Reminders();
  late final tasks = FirestoreHouseholdTaskRepository(firestore: db);
  late final routines = FirestoreHouseholdRoutineRepository(firestore: db);
  late final lists = FirestoreHouseholdListRepository(firestore: db);
  late final controller = HouseholdRoutinesController(
    taskRepository: tasks,
    routineRepository: routines,
    listRepository: lists,
    userRepository: UserRepository(firestore: db),
    routineService: HouseholdRoutineService(
      taskRepository: tasks,
      routineRepository: routines,
    ),
    reminderService: HouseholdTaskReminderService(repository: reminders),
  );

  Future<void> seed() async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day, 23, 59);
    HouseholdTask task(
      String id,
      String title, {
      bool shared = false,
      DateTime? due,
      bool done = false,
    }) => HouseholdTask(
      id: id,
      scopeId: shared ? 'household:aline|matheus' : 'user:aline',
      scope: shared ? HouseholdTaskScope.shared : HouseholdTaskScope.personal,
      title: title,
      assigneeId: shared ? 'matheus' : 'aline',
      status: done
          ? HouseholdTaskStatus.completed
          : HouseholdTaskStatus.pending,
      dueAt: due ?? today,
      createdAt: now,
      updatedAt: now,
      completedAt: done ? now : null,
      taskCategory: 'Casa',
    );
    for (final item in [
      task('solo', 'Organizar documentos'),
      task('shared', 'Preparar jantar', shared: true),
      task(
        'late',
        'Separar reciclagem',
        due: today.subtract(const Duration(days: 1)),
      ),
      task('done', 'Regar as plantas', done: true),
    ]) {
      await tasks.saveTask(item);
    }
    for (final shared in [false, true]) {
      await routines.saveRoutine(
        HouseholdRoutine(
          id: shared ? 'shared-routine' : 'solo-routine',
          scopeId: shared ? 'household:aline|matheus' : 'user:aline',
          name: shared ? 'Casa em equipe' : 'Cuidar das roupas',
          steps: const [
            HouseholdRoutineStep(title: 'Lavar'),
            HouseholdRoutineStep(
              title: 'Estender',
              delayAfterPrevious: Duration(hours: 2),
            ),
          ],
          createdAt: now,
          updatedAt: now,
        ),
      );
      await lists.saveList(
        HouseholdList(
          id: shared ? 'shared-list' : 'solo-list',
          scopeId: shared ? 'household:aline|matheus' : 'user:aline',
          name: shared ? 'Compras da casa' : 'Planos pessoais',
          type: HouseholdListType.general,
          status: HouseholdListStatus.active,
          createdAt: now,
          updatedAt: now,
        ),
      );
    }
  }
}

Future<GlobalKey> _pump(
  WidgetTester tester,
  _Harness h, {
  double width = 360,
  double scale = 1,
  bool shared = true,
  VoidCallback? onCreate,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, 800);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final key = GlobalKey();
  await tester.pumpWidget(
    RepaintBoundary(
      key: key,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: ThemeData(
          brightness: Brightness.dark,
          useMaterial3: true,
          colorScheme: const ColorScheme.dark(
            primary: DuoColors.orbitAccent,
            surface: DuoColors.orbitSurface,
          ),
          fontFamily: _fontPath.isEmpty ? null : 'Roboto',
        ),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: HouseholdRoutinesHubPage(
          controller: h.controller,
          currentUserId: 'aline',
          sharedMemberIds: shared ? const ['aline', 'matheus'] : const [],
          onCreate: onCreate ?? () {},
          onHome: () {},
          onFinance: () {},
          onAi: () {},
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return key;
}

void _expectMenuInViewport(WidgetTester tester, double width) {
  for (final item in find.byType(PopupMenuItem<String>).evaluate()) {
    final rect = tester.getRect(find.byWidget(item.widget));
    expect(rect.left, greaterThanOrEqualTo(0));
    expect(rect.right, lessThanOrEqualTo(width));
    expect(rect.top, greaterThanOrEqualTo(0));
    expect(rect.bottom, lessThanOrEqualTo(800));
  }
  expect(tester.takeException(), isNull);
}

void main() {
  testWidgets('conversão Solo para Nós informa indisponibilidade sem migrar', (
    tester,
  ) async {
    final h = _Harness();
    await h.seed();
    await h.controller.loadScopes(['user:aline', 'household:aline|matheus']);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HouseholdListsPage(
            controller: h.controller,
            scopeId: 'user:aline',
            sharedScopeId: 'household:aline|matheus',
            currentUserId: 'aline',
            showFloatingAction: false,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Planos pessoais'), findsOneWidget);
    expect(find.text('Compras da casa'), findsOneWidget);
    await tester.tap(find.byType(PopupMenuButton<String>).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Compartilhar com Nós'));
    await tester.pump();
    expect(find.textContaining('temporariamente indisponível'), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    expect(
      (await h.lists.getListsByScope('user:aline')).single.id,
      'solo-list',
    );
    expect(
      (await h.lists.getListsByScope('household:aline|matheus')).single.id,
      'shared-list',
    );
  });
  setUpAll(() async {
    if (_fontPath.isNotEmpty) {
      final loader = FontLoader('Roboto')
        ..addFont(
          Future.value(ByteData.sublistView(File(_fontPath).readAsBytesSync())),
        );
      await loader.load();
    }
    if (_iconsPath.isNotEmpty) {
      final loader = FontLoader('MaterialIcons')
        ..addFont(
          Future.value(
            ByteData.sublistView(File(_iconsPath).readAsBytesSync()),
          ),
        );
      await loader.load();
    }
  });

  testWidgets(
    'abas respeitam scopeId; listas e criação global permanecem acessíveis',
    (tester) async {
      final h = _Harness();
      await h.seed();
      var creates = 0;
      await _pump(tester, h, onCreate: () => creates++);
      expect(find.text('Organizar documentos'), findsOneWidget);
      expect(find.text('Preparar jantar'), findsNothing);
      expect(find.text('Hoje'), findsOneWidget);

      // Creation shortcuts belong to the personal task view and appear
      // before the summary cards. They are not part of the Lists tab.
      expect(find.text('Criar e organizar'), findsOneWidget);
      expect(find.text('Nova tarefa'), findsOneWidget);
      expect(find.text('Listas'), findsNWidgets(2)); // aba + atalho agrupado
      expect(find.text('Criar rotina'), findsOneWidget);
      expect(find.text('Nova lista'), findsNothing);
      expect(find.text('Lista de compras'), findsNothing);
      expect(find.text('Criar em Rotinas'), findsNothing);
      await tester.tap(find.text('Nova tarefa'));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(Dialog),
          matching: find.text('Nova tarefa'),
        ),
        findsOneWidget,
      );
      await tester.tap(find.byTooltip('Fechar'));
      await tester.pumpAndSettle();

      // O atalho único abre a área de listas; o tipo é escolhido lá dentro.
      await tester.tap(find.text('Listas').last);
      await tester.pumpAndSettle();
      expect(find.text('Planos pessoais'), findsOneWidget);
      await tester.tap(find.text('Minhas'));
      await tester.pumpAndSettle();

      // The top-right overflow is administrative only.
      await tester.tap(find.byTooltip('Mais opções de Rotinas'));
      await tester.pumpAndSettle();
      expect(find.text('Atualizar'), findsOneWidget);
      // The underlying task view remains mounted behind the popup. Validate
      // the popup's own contents instead of expecting background shortcuts
      // to disappear from the widget tree.
      expect(find.byType(PopupMenuItem<String>), findsOneWidget);
      await tester.tapAt(const Offset(5, 100));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Compartilhadas'));
      await tester.pumpAndSettle();
      expect(find.text('Preparar jantar'), findsOneWidget);
      expect(find.text('Organizar documentos'), findsNothing);
      await tester.tap(find.text('Listas').first);
      await tester.pumpAndSettle();
      expect(find.text('Planos pessoais'), findsOneWidget);
      expect(find.text('Compras da casa'), findsOneWidget);
      // The bottom FAB is global: it keeps the Home creation action even
      // while the Lists tab is selected.
      await tester.tap(find.byType(OrbitHomeCreateButton));
      await tester.pump();
      expect(creates, 1);

      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('item comprado na lista de compras aparece riscado', (
    tester,
  ) async {
    final now = DateTime(2026, 10, 29);
    final purchased = HouseholdListItem(
      id: 'milk',
      listId: 'shopping',
      scopeId: 'user:aline',
      displayName: 'Leite integral',
      identityKey: 'leite integral',
      status: HouseholdListItemStatus.purchased,
      createdAt: now,
      updatedAt: now,
      completedAt: now,
      completedBy: 'aline',
      quantity: 2,
      unit: 'un',
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: Scaffold(
          body: HouseholdListItemTile(
            item: purchased,
            resolveMemberName: (_) => 'Aline',
            onChanged: (_) {},
            onEdit: () {},
            onDelete: () {},
          ),
        ),
      ),
    );
    final label = tester.widget<Text>(find.text('Leite integral'));
    expect(label.style?.decoration, TextDecoration.lineThrough);
    expect(find.textContaining('comprado em'), findsOneWidget);
  });

  for (final width in [320.0, 360.0]) {
    for (final scale in [1.0, 1.6]) {
      testWidgets(
        'menus tarefa e rotina dentro da viewport $width texto $scale',
        (tester) async {
          final h = _Harness();
          await h.seed();
          await _pump(tester, h, width: width, scale: scale);
          final taskMenu = find.byTooltip(
            'Opções da tarefa Organizar documentos',
          );
          await tester.scrollUntilVisible(
            taskMenu,
            180,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.pumpAndSettle();
          await tester.tap(taskMenu);
          await tester.pumpAndSettle();
          expect(find.text('Excluir tarefa'), findsOneWidget);
          _expectMenuInViewport(tester, width);
          await tester.tapAt(const Offset(5, 100));
          await tester.pumpAndSettle();
          final routine = find.byTooltip('Opções da rotina Cuidar das roupas');
          await tester.scrollUntilVisible(
            routine,
            180,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.pumpAndSettle();
          await tester.tap(routine);
          await tester.pumpAndSettle();
          expect(find.text('Editar rotina'), findsOneWidget);
          expect(find.text('Iniciar rotina'), findsOneWidget);
          expect(find.text('Excluir rotina'), findsOneWidget);
          _expectMenuInViewport(tester, width);
        },
      );
    }
  }

  testWidgets(
    'exclusão exige confirmação; rotina compartilhada não inventa autorização',
    (tester) async {
      final h = _Harness();
      await h.seed();
      await _pump(tester, h);
      final taskMenu = find.byTooltip('Opções da tarefa Organizar documentos');
      await tester.scrollUntilVisible(
        taskMenu,
        180,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(taskMenu);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Excluir tarefa'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancelar'));
      await tester.pumpAndSettle();
      expect(await h.tasks.getTaskById('solo'), isNotNull);
      await tester.ensureVisible(taskMenu);
      await tester.pumpAndSettle();
      await tester.tap(taskMenu);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Excluir tarefa'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Excluir'));
      await tester.pumpAndSettle();
      expect(await h.tasks.getTaskById('solo'), isNull);
      expect(h.reminders.cancelled, contains('solo'));
      final routine = find.byTooltip('Opções da rotina Cuidar das roupas');
      await tester.scrollUntilVisible(
        routine,
        180,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(routine);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Excluir rotina'));
      await tester.pumpAndSettle();
      expect(await h.routines.getRoutineById('solo-routine'), isNotNull);
      await tester.tap(find.text('Excluir'));
      await tester.pumpAndSettle();
      expect(await h.routines.getRoutineById('solo-routine'), isNull);
      await tester.tap(find.text('Compartilhadas'));
      await tester.pumpAndSettle();
      final shared = find.byTooltip('Opções da rotina Casa em equipe');
      await tester.ensureVisible(shared);
      await tester.pumpAndSettle();
      await tester.tap(shared);
      await tester.pumpAndSettle();
      expect(find.text('Excluir rotina'), findsNothing);
      expect(find.text('Editar rotina'), findsOneWidget);
    },
  );

  testWidgets(
    'criação de rotina usa o contexto selecionado e tarefas podem trocar contexto',
    (tester) async {
      final h = _Harness();
      await h.seed();
      await _pump(tester, h);
      await tester.tap(find.text('Compartilhadas'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Criar rotina'));
      await tester.pumpAndSettle();
      await tester.pumpAndSettle();
      final page = tester.widget<CreateHouseholdRoutinePage>(
        find.byType(CreateHouseholdRoutinePage),
      );
      expect(page.scopeId, 'household:aline|matheus');
      expect(page.scope, HouseholdTaskScope.shared);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Nova tarefa'));
      await tester.pumpAndSettle();
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, 'Nova pessoal');
      await tester.ensureVisible(find.text('Pessoal'));
      await tester.tap(find.text('Pessoal'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Criar tarefa'));
      await tester.pumpAndSettle();
      final created = (await h.tasks.getTasksByScope(
        'user:aline',
      )).where((t) => t.title == 'Nova pessoal');
      expect(created.single.scope, HouseholdTaskScope.personal);
      expect(created.single.scopeId, 'user:aline');
    },
  );

  testWidgets('Compartilhadas sem parceiro não cria silenciosamente no Solo', (
    tester,
  ) async {
    final h = _Harness();
    await _pump(tester, h, shared: false);
    await tester.tap(find.text('Compartilhadas'));
    await tester.pumpAndSettle();
    // Without a connected partner, the shared task page is intentionally
    // unavailable and must not expose creation shortcuts or create in Solo.
    expect(
      find.text(
        'Conecte seu parceiro para organizar tarefas e rotinas compartilhadas.',
      ),
      findsOneWidget,
    );
    expect(find.text('Nova tarefa'), findsNothing);
    expect(find.byType(TextField), findsNothing);
  });

  testWidgets('composição renderizada do hub e ações de criação', (
    tester,
  ) async {
    final h = _Harness();
    await h.seed();
    final key = await _pump(tester, h);
    expect(tester.takeException(), isNull);
    Future<void> capture(String name) async {
      if (!_capture) return;
      final boundary =
          key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 2);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        await Directory('build/rotinas-qa').create(recursive: true);
        await File(
          'build/rotinas-qa/$name.png',
        ).writeAsBytes(bytes!.buffer.asUint8List());
        image.dispose();
      });
    }

    await capture('hub');
    await capture('creation-actions');
    await tester.tap(find.text('Organizar documentos'));
    await tester.pumpAndSettle();
    await capture('detail');
    await tester.tap(find.byTooltip('Mais opções'));
    await tester.pumpAndSettle();
    await capture('detail-menu');
    await tester.tapAt(const Offset(5, 100));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Voltar'));
    await tester.pumpAndSettle();
    final routineMenu = find.byTooltip('Opções da rotina Cuidar das roupas');
    await tester.scrollUntilVisible(
      routineMenu,
      180,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(routineMenu);
    await tester.pumpAndSettle();
    await capture('routine-menu');
    await tester.tapAt(const Offset(5, 100));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Compartilhadas'));
    await tester.pumpAndSettle();
    final sharedSubtitle = tester.renderObject<RenderParagraph>(
      find.text('Outro membro • Casa • 23:59'),
    );
    expect(sharedSubtitle.didExceedMaxLines, isFalse);
    await capture('shared');
    await tester.tap(find.text('Preparar jantar'));
    await tester.pumpAndSettle();
    expect(find.text('Lembrar parceiro'), findsOneWidget);
    await capture('shared-detail');
    expect(tester.takeException(), isNull);
  });

  testWidgets('editar tarefa mostra o contexto fixo, sem alternância Solo/Nós', (
    tester,
  ) async {
    final h = _Harness();
    await h.seed();
    await _pump(tester, h);
    final taskMenu = find.byTooltip('Opções da tarefa Organizar documentos');
    await tester.scrollUntilVisible(
      taskMenu,
      180,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(taskMenu);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Editar tarefa').last);
    await tester.pumpAndSettle();
    expect(find.text('Pessoal · definido na criação'), findsOneWidget);
    expect(find.byType(SegmentedButton<HouseholdTaskScope>), findsNothing);
    expect(find.text('Compartilhada'), findsNothing);
  });

  testWidgets('lista com itens não oferece exclusão; lista vazia é excluída', (
    tester,
  ) async {
    final h = _Harness();
    await h.seed();
    final solo = (await h.lists.getListsByScope('user:aline')).single;
    await h.lists.saveItem(
      HouseholdListItem(
        id: 'solo-item',
        listId: solo.id,
        scopeId: solo.scopeId,
        displayName: 'Pilhas',
        identityKey: 'pilhas',
        status: HouseholdListItemStatus.pending,
        createdAt: DateTime.utc(2026, 12, 1),
        createdBy: 'aline',
        updatedAt: DateTime.utc(2026, 12, 1),
      ),
    );
    await h.controller.loadScopes(['user:aline', 'household:aline|matheus']);
    await h.controller.loadListItems(solo.id);
    await h.controller.loadListItems('shared-list');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HouseholdListsPage(
            controller: h.controller,
            scopeId: 'user:aline',
            sharedScopeId: 'household:aline|matheus',
            currentUserId: 'aline',
            showFloatingAction: false,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final menus = find.byType(PopupMenuButton<String>);
    await tester.tap(menus.first);
    await tester.pumpAndSettle();
    expect(find.text('Excluir lista vazia'), findsNothing);
    await tester.tapAt(Offset.zero);
    await tester.pumpAndSettle();
    await tester.tap(menus.last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Excluir lista vazia'));
    await tester.pumpAndSettle();
    expect(await h.lists.getListById('shared-list'), isNull);
    expect(await h.lists.getListById(solo.id), isNotNull);
    expect((await h.lists.getItemsByList(solo.id)).single.id, 'solo-item');
  });
}
