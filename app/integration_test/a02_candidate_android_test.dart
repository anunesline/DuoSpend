import 'dart:convert';
import 'dart:io';

import 'package:app/core/di/app_dependency_container.dart';
import 'package:app/features/budgets/data/repositories/budget_repository.dart';
import 'package:app/features/budgets/domain/models/budget.dart';
import 'package:app/features/consumers/data/repositories/firestore_consumer_profile_repository.dart';
import 'package:app/features/consumers/domain/services/consumer_bootstrap.dart';
import 'package:app/features/consumers/domain/services/consumer_lifecycle_service.dart';
import 'package:app/features/consumption/data/repositories/firestore_consumption_event_repository.dart';
import 'package:app/features/consumption/domain/models/consumption_event.dart';
import 'package:app/features/finances/data/repositories/custom_category_repository.dart';
import 'package:app/features/home/data/models/wallet_model.dart';
import 'package:app/features/home/data/repositories/credit_card_repository.dart';
import 'package:app/features/home/data/repositories/partner_invite_repository.dart';
import 'package:app/features/goals/data/repositories/savings_goal_repository.dart';
import 'package:app/features/home/presentation/pages/home_page.dart';
import 'package:app/features/household_routines/data/repositories/firestore_household_list_repository.dart';
import 'package:app/features/household_routines/data/repositories/firestore_household_routine_repository.dart';
import 'package:app/features/household_routines/data/repositories/firestore_household_task_repository.dart';
import 'package:app/features/household_routines/domain/models/household_list.dart';
import 'package:app/features/household_routines/domain/models/household_list_item.dart';
import 'package:app/features/household_routines/domain/models/household_routine.dart';
import 'package:app/features/household_routines/domain/models/household_task.dart';
import 'package:app/features/household_routines/domain/services/household_scope_id.dart';
import 'package:app/features/merchants/data/merchant_memory_repository.dart';
import 'package:app/features/transactions/data/models/product_model.dart';
import 'package:app/features/transactions/data/repositories/firebase_purchase_repository.dart';
import 'package:app/features/transactions/data/repositories/firestore_product_persistence_repository.dart';
import 'package:app/features/transactions/data/repositories/firestore_product_price_history_repository.dart';
import 'package:app/features/transactions/data/repositories/transaction_repository.dart';
import 'package:app/features/wallet/presentation/pages/wallet_details_page.dart';
import 'package:app/features/wallet/presentation/controllers/wallet_details_controller.dart';
import 'package:app/shared/knowledge/products/product_bootstrap.dart';
import 'package:app/shared/knowledge/products/product_repository.dart';
import 'package:app/shared/knowledge/products/product_price_observation.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:integration_test/integration_test.dart';
import 'package:intl/date_symbol_data_local.dart';

import 'firebase_emulator_bootstrap.dart';

// ORBIT_RULES_VARIANT=interim-v2 runs the same flows against the published
// interim rules. Only the approved read exceptions may differ there:
// A (creditCards documents), B (consumption events), C (user profile document).
// Known interim limitations a) and b) (direct member writes to shared
// transactions and to another member's budget) are logged, not failed, on both
// interim variants. interim-v3 must deny the removed member like proposed.
const rulesVariant = String.fromEnvironment('ORBIT_RULES_VARIANT', defaultValue: 'proposed');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('A02 Android: bootstrap, privacidade Solo e fluxos financeiros Solo e Nós', (tester) async {
    expect(Platform.isAndroid, isTrue);
    expect(const bool.fromEnvironment('ORBIT_EMULATOR_ONLY'), isTrue);
    final app = await initializeOrbitEmulators(
      configureFunctions: false,
    );
    expect(app.options.projectId, emulatorProjectId);
    expect(Firebase.apps.map((app) => app.options.projectId), [emulatorProjectId],
        reason: 'Somente o FirebaseApp sintético pode existir neste APK.');
    final auth = FirebaseAuth.instanceFor(app: app);
    final db = FirebaseFirestore.instanceFor(app: app);
    final owner = 'a02-android-owner';
    final outsider = 'a02-android-outsider';
    final member = 'a02-android-member';
    final repository = FirestoreConsumerProfileRepository(firestore: db, auth: auth);

    Future<Map> invoke(String function, Map<String, dynamic> data) async {
      final token = await auth.currentUser!.getIdToken();
      final response = await http.post(
        Uri.parse('http://$emulatorHost:$emulatorFunctionsPort/$emulatorProjectId/us-central1/$function'),
        headers: {'content-type': 'application/json', 'authorization': 'Bearer $token'},
        body: jsonEncode({'data': data}),
      );
      final body = jsonDecode(response.body) as Map;
      if (response.statusCode != 200) {
        final error = body['error'] as Map;
        throw FirebaseFunctionsException(
          code: (error['status'] as String).toLowerCase().replaceAll('_', '-'),
          message: error['message']?.toString() ?? 'Falha no Emulator.',
        );
      }
      return body['result'] as Map;
    }

    Future<void> bootstrap(String label, String uid) async {
      await auth.signOut();
      await auth.signInWithEmailAndPassword(
        email: '$label@a02.example.test', password: 'OrbitA02Local!',
      );
      expect(auth.currentUser?.uid, uid);
      expect(await invoke('bootstrapUserAccount', {}), {'ready': true});
    }

    await bootstrap('owner', owner);
    final principal = db.doc('users/$owner/wallets/principal');
    expect((await principal.get(const GetOptions(source: Source.server))).data()?['ownerId'], owner);
    await ProductBootstrap(productRepository: ProductRepository(
      persistenceRepository: FirestoreProductPersistenceRepository(firestore: db),
    )).initialize(userId: owner);
    final productStore = FirestoreProductPersistenceRepository(firestore: db);
    final priceStore = FirestoreProductPriceHistoryRepository(firestore: db);
    final privateProducts = ProductRepository(
      persistenceRepository: productStore,
      priceHistoryRepository: priceStore,
    );
    final memoryDate = DateTime.utc(2026, 12, 1);
    await privateProducts.saveLearnedProduct(
      userId: owner,
      product: ProductModel(
        id: 'a02-learned', name: 'Item sintético', normalizedName: 'item sintetico',
        brand: '', barcode: '', defaultUnit: 'un', productCategoryId: '',
        productCategoryName: '', taxonomyId: '', averagePrice: 25,
        lastPrice: 25, lastMerchantId: 'a02-store', favorite: false,
        createdAt: memoryDate, updatedAt: memoryDate,
      ),
    );
    await priceStore.saveObservation(
      userId: owner,
      observation: ProductPriceObservation(
        productId: 'a02-learned', purchaseId: 'solo-receipt',
        purchasedAt: memoryDate, unitPrice: 25, quantity: 1,
        scopeId: 'user:$owner', totalPrice: 25,
      ),
    );
    expect((await privateProducts.getPriceHistory(
      userId: owner, productId: 'a02-learned',
    )).length, 1);
    expect((await MerchantMemoryRepository(firestore: db, auth: auth)
        .getAllMemories()).single.merchantId, 'a02-store');
    await ConsumerBootstrap(repository).initialize(walletId: 'principal');
    final lifecycle = ConsumerLifecycleService(repository);
    final first = (await lifecycle.getDefaultConsumer('principal'))!;
    expect(first.name, 'Eu');
    await lifecycle.archive(first.id);
    expect((await repository.getById(first.id))?.isActive, false);
    final ownerProfile = db.doc('users/$owner/consumers/${first.id}');
    expect((await ownerProfile.get(const GetOptions(source: Source.server))).exists, true);
    final transactions = TransactionRepository(firestore: db, auth: auth);
    final purchases = FirebasePurchaseRepository(firestore: db, auth: auth);
    final budgets = BudgetRepository(firestore: db, auth: auth);
    final cards = CreditCardRepository(
      firestore: db, auth: auth,
      callable: (name, data) async => Map<String, dynamic>.from(await invoke(name, data)),
    );
    final taskStore = FirestoreHouseholdTaskRepository(firestore: db);
    final routineStore = FirestoreHouseholdRoutineRepository(firestore: db);
    final listStore = FirestoreHouseholdListRepository(firestore: db);
    final categories = CustomCategoryRepository(firestore: db, auth: auth);
    final consumption = FirestoreConsumptionEventRepository(firestore: db);
    final invites = PartnerInviteRepository(firestore: db, auth: auth);
    const walletId = 'a02-android-shared';
    final walletRef = db.doc('wallets/$walletId');
    final shared = WalletModel.fromMap(
      (await walletRef.get(const GetOptions(source: Source.server))).data()!,
    );
    final solo = WalletModel.fromMap(
      (await principal.get(const GetOptions(source: Source.server))).data()!,
    );
    final soloScope = HouseholdScopeId.personal(owner);
    final sharedScope = HouseholdScopeId.shared([owner, member]);
    expect((await invoke('ensureHouseholdDocument', {'walletId': walletId}))['householdId'], sharedScope);
    final routineDate = DateTime.utc(2026, 12, 2);
    await taskStore.saveTask(HouseholdTask(
      id: 'a02-solo-task', scopeId: soloScope, scope: HouseholdTaskScope.personal,
      title: 'Tarefa Solo', status: HouseholdTaskStatus.pending,
      createdAt: routineDate, updatedAt: routineDate,
    ));
    await routineStore.saveRoutine(HouseholdRoutine(
      id: 'a02-shared-routine', scopeId: sharedScope, name: 'Rotina Nós',
      steps: const [HouseholdRoutineStep(title: 'Etapa')],
      createdAt: routineDate, updatedAt: routineDate,
    ));
    await listStore.saveList(HouseholdList(
      id: 'a02-shared-list', scopeId: sharedScope, name: 'Lista Nós',
      type: HouseholdListType.shopping, status: HouseholdListStatus.active,
      createdAt: routineDate, updatedAt: routineDate,
    ));
    await listStore.saveItem(HouseholdListItem(
      id: 'a02-shared-item', listId: 'a02-shared-list', scopeId: sharedScope,
      displayName: 'Item Nós', identityKey: 'item-nos',
      status: HouseholdListItemStatus.pending, createdBy: owner,
      createdAt: routineDate, updatedAt: routineDate,
    ));
    expect((await taskStore.getTasksByScope(soloScope)).single.id, 'a02-solo-task');
    expect((await routineStore.getRoutinesByScope(sharedScope)).single.id, 'a02-shared-routine');
    expect((await listStore.getItemsByList('a02-shared-list')).single.id, 'a02-shared-item');
    final soloCategory = await categories.save(scopeId: soloScope, name: 'Categoria Solo');
    final sharedCategory = await categories.save(
      scopeId: 'wallet:$walletId', name: 'Categoria Nós',
    );
    expect((await categories.list(scopeId: soloScope)).single.id, soloCategory.id);
    expect((await categories.list(scopeId: 'wallet:$walletId')).single.id, sharedCategory.id);
    final soloEvent = ConsumptionEvent(
      id: 'a02-solo-consumption', productId: 'a02-learned', scopeId: soloScope,
      type: ConsumptionEventType.stillHave, recordedByUserId: owner,
      occurredAt: routineDate, recordedAt: routineDate,
    );
    await consumption.record(soloEvent);
    await consumption.record(soloEvent);
    await expectLater(consumption.record(ConsumptionEvent(
      id: soloEvent.id, productId: soloEvent.productId, scopeId: soloScope,
      type: ConsumptionEventType.spoiled, recordedByUserId: owner,
      occurredAt: routineDate, recordedAt: routineDate,
    )), throwsStateError);
    await consumption.record(ConsumptionEvent(
      id: 'a02-shared-consumption', productId: 'a02-learned', scopeId: sharedScope,
      type: ConsumptionEventType.finished, recordedByUserId: owner,
      occurredAt: routineDate, recordedAt: routineDate,
    ));
    expect((await consumption.getByScopeAndProduct(
      scopeId: soloScope, productId: 'a02-learned',
    )).single.id, 'a02-solo-consumption');
    await consumption.invalidate(
      eventId: 'a02-solo-consumption', invalidatedAt: routineDate.add(const Duration(minutes: 1)),
      invalidatedByUserId: owner, reason: 'Correção sintética',
    );
    await consumption.record(soloEvent);
    expect((await consumption.getById('a02-solo-consumption'))?.isActive, false);
    expect((await transactions.getTransactions()).map((row) => row.id), ['solo-tx']);
    expect((await purchases.getPurchasesByWallet(solo.id)).map((row) => row.id), ['solo-receipt']);
    final date = DateTime(2026, 12);
    Budget budget(String id, WalletModel wallet, String author) => Budget(
      id: id, walletId: wallet.id, category: 'Mercado', month: date,
      limitAmount: 100, createdByUserId: author, createdAt: date, updatedAt: date,
    );
    final soloBudget = budget('a02-solo-budget', solo, owner);
    await budgets.create(budget: soloBudget, wallet: solo);
    expect((await budgets.getByWallet(wallet: solo)).single.limitAmount, 100);
    await budgets.update(budget: soloBudget.copyWith(limitAmount: 125), wallet: solo);
    expect((await budgets.getByWallet(wallet: solo)).single.limitAmount, 125);
    const cardId = 'a02-android-card';
    expect((await cards.getCards()).single.id, cardId);
    expect((await cards.getInvoices(cardId: cardId)).single.total, 50);
    final invite = await invites.createInvite(walletId: walletId, invitedEmail: 'member@a02.example.test');
    expect((await invites.getSentInvites()).single.id, invite.id);
    const settlementId = 'a02-android-receipt';
    final settlement = {'walletId': walletId, 'settlementId': settlementId};

    await bootstrap('outsider', outsider);
    await ConsumerBootstrap(repository).initialize(walletId: 'principal');
    final second = (await lifecycle.getDefaultConsumer('principal'))!;
    expect(second.id, isNot(first.id));
    final denied = throwsA(isA<FirebaseException>().having(
      (error) => error.code, 'code', 'permission-denied',
    ));
    final interim = rulesVariant.startsWith('interim-');
    expect(rulesVariant, anyOf('proposed', 'interim-v2', 'interim-v3'));
    final unexpectedAllowed = <String>[];
    // Proposed rules: every call must be denied. Interim v2: an approved
    // exception may be allowed (logged); anything else allowed is collected
    // and fails the test at the end, after the whole flow has run.
    Future<void> deny(String label, Future<Object?> call, {String? exception, String? limitation}) async {
      if (!interim) return expectLater(call, denied);
      try {
        await call;
        if (exception != null) {
          debugPrint('A02_EXPECTED_DIFFERENCE exception=$exception case=$label');
        } else if (limitation != null) {
          debugPrint('A02_KNOWN_LIMITATION limitation=$limitation case=$label');
        } else {
          unexpectedAllowed.add(label);
          debugPrint('A02_UNEXPECTED_ALLOWED case=$label');
        }
      } on FirebaseException catch (error) {
        if (error.code != 'permission-denied') rethrow;
        debugPrint('A02_DENIED case=$label');
      }
    }
    await deny('outsider #1 ownerProfile.get(server)', ownerProfile.get(const GetOptions(source: Source.server)), exception: 'C');
    await deny('outsider #2 db.doc(users/owner/products/a02-learned) .get(server)', db.doc('users/$owner/products/a02-learned')
        .get(const GetOptions(source: Source.server)));
    await deny('outsider #3 db.collection(users/owner/products/a02-learned/priceHistory) .get(serv', db.collection('users/$owner/products/a02-learned/priceHistory')
        .get(const GetOptions(source: Source.server)));
    expect(await MerchantMemoryRepository(firestore: db, auth: auth)
        .getAllMemories(), isEmpty);
    await deny('outsider #4 db.collection(users/owner/merchant_memory) .get(server)', db.collection('users/$owner/merchant_memory')
        .get(const GetOptions(source: Source.server)));
    await deny('outsider #5 principal.get(server)', principal.get(const GetOptions(source: Source.server)));
    await deny('outsider #6 db.doc(consumers/principal_owner).get(server)', db.doc('consumers/principal_owner').get(const GetOptions(source: Source.server)));
    await deny('outsider #7 walletRef.collection(transactions).get(server)', walletRef.collection('transactions').get(const GetOptions(source: Source.server)));
    await deny('outsider #8 walletRef.collection(purchases).get(server)', walletRef.collection('purchases').get(const GetOptions(source: Source.server)));
    await deny('outsider #9 walletRef.collection(budgets).get(server)', walletRef.collection('budgets').get(const GetOptions(source: Source.server)));
    await deny('outsider #10 taskStore.getTasksByScope(soloScope)', taskStore.getTasksByScope(soloScope));
    await deny('outsider #11 routineStore.getRoutinesByScope(sharedScope)', routineStore.getRoutinesByScope(sharedScope));
    await deny('outsider #12 listStore.getItemsByList(a02-shared-list)', listStore.getItemsByList('a02-shared-list'));
    await deny('outsider #13 categories.list(scopeId: wallet:walletId)', categories.list(scopeId: 'wallet:$walletId'));
    await deny('outsider #14 db.collection(users/owner/customCategories).get()', db.collection('users/$owner/customCategories').get());
    await deny('outsider #15 consumption.getByScopeAndProduct( scopeId: sharedScope, productId: a02', consumption.getByScopeAndProduct(
      scopeId: sharedScope, productId: 'a02-learned',
    ), exception: 'B');
    expect(await cards.getAuthorizedCardById(cardId: cardId, transactionWallet: shared), isNull);
    await deny('outsider #16 cards.getInvoices(cardId: cardId)', cards.getInvoices(cardId: cardId));
    await deny('outsider #17 invoke(listMySettlements, {walletId: walletId})', invoke('listMySettlements', {'walletId': walletId}));
    await deny('outsider #18 invites.getInviteById(invite.id)', invites.getInviteById(invite.id));

    await bootstrap('member', member);
    expect((await routineStore.getRoutinesByScope(sharedScope)).single.id, 'a02-shared-routine');
    expect((await listStore.getItemsByList('a02-shared-list')).single.id, 'a02-shared-item');
    expect((await categories.list(scopeId: 'wallet:$walletId')).single.id, sharedCategory.id);
    expect((await consumption.getByScopeAndProduct(
      scopeId: sharedScope, productId: 'a02-learned',
    )).single.id, 'a02-shared-consumption');
    await deny('member #19 taskStore.getTasksByScope(soloScope)', taskStore.getTasksByScope(soloScope));
    await deny('member #20 consumption.getByScopeAndProduct( scopeId: soloScope, productId: a02-l', consumption.getByScopeAndProduct(
      scopeId: soloScope, productId: 'a02-learned',
    ), exception: 'B');
    expect((await transactions.getTransactionsByWallet(walletId, wallet: shared)).single.id, 'shared-tx');
    expect((await purchases.getPurchasesByWallet(walletId)).single.id, 'shared-receipt');
    await deny('member #21 walletRef.collection(transactions).doc(shared-tx).update({value: 99})', walletRef.collection('transactions').doc('shared-tx').update({'value': 99}), limitation: 'a');
    final sharedBudget = budget('a02-shared-budget', shared, member);
    await budgets.create(budget: sharedBudget, wallet: shared);
    await budgets.update(budget: sharedBudget.copyWith(limitAmount: 140), wallet: shared);
    expect((await invites.getReceivedInvites()).single.id, invite.id);
    expect((await invoke('acceptPartnerInvite', {'inviteId': invite.id}))['status'], 'accepted');
    final usableCard = (await cards.getEligibleCards(wallet: shared, currentUserId: member)).single;
    expect(usableCard.id, cardId);
    expect(usableCard.creditLimit, isNull);
    await deny('member #22 cards.getInvoices(cardId: cardId)', cards.getInvoices(cardId: cardId));
    final initial = (await invoke('listMySettlements', {'walletId': walletId}))['settlements'] as List;
    expect((initial.single as Map)['status'], 'pending');
    final declared = await invoke('declareSettlementPayment', {
      ...settlement, 'expectedRevision': 0, 'payerWalletId': 'principal',
    });
    expect((declared['settlement'] as Map)['declarationRevision'], 1);
    final cancelled = await invoke('cancelSettlementPaymentDeclaration', {
      ...settlement, 'expectedRevision': 1,
    });
    expect((cancelled['settlement'] as Map)['status'], 'pending');
    await invoke('declareSettlementPayment', {
      ...settlement, 'expectedRevision': 2, 'payerWalletId': 'principal',
    });

    await bootstrap('owner', owner);
    expect((await budgets.getByWallet(wallet: shared)).single.limitAmount, 140);
    await expectLater(budgets.update(budget: sharedBudget.copyWith(limitAmount: 999), wallet: shared), throwsStateError);
    await deny('owner #23 walletRef.collection(budgets).doc(sharedBudget.id).update({limitAmount', walletRef.collection('budgets').doc(sharedBudget.id).update({'limitAmount': 999}), limitation: 'b');
    expect((await invites.getInviteById(invite.id))?.status.value, 'accepted');
    final confirmation = {
      'settlementWalletId': walletId, 'settlementId': settlementId,
      'transactionId': 'settlement_payment_$settlementId', 'receiverWalletId': 'principal',
      'expectedDeclarationRevision': 3,
    };
    expect(((await invoke('confirmSettlementReceipt', confirmation))['settlement'] as Map)['status'], 'settled');
    expect((await invoke('confirmSettlementReceipt', confirmation))['idempotent'], true);
    expect((await invoke('getSettlementReceiptStatus', settlement))['status'], 'settled');
    expect((await principal.get(const GetOptions(source: Source.server))).data()?['balance'], 12);
    expect((await transactions.getTransactionsByWallet(walletId, wallet: shared))
        .where((row) => row.id == confirmation['transactionId']).length, 1);

    // Use the same real Home dependencies as AuthGate, but never run the
    // production main (which initializes Firebase and messaging separately).
    FirebaseFunctions.instanceFor(app: app, region: 'us-central1')
        .useFunctionsEmulator(emulatorHost, emulatorFunctionsPort);
    final goalRepository = SavingsGoalRepository(
      firestore: db,
      auth: auth,
      callable: (name, data) async =>
          Map<String, dynamic>.from(await invoke(name, data)),
    );
    final goalLoader = goalRepository.getGoalsByWallet;
    expect((await goalLoader('principal')).length, 1);
    expect((await goalLoader(walletId)).length, 1);
    await initializeDateFormatting('pt_BR');
    final dependencies = AppDependencyContainer();
    await dependencies.productBootstrap.initialize(userId: owner);
    await tester.pumpWidget(MaterialApp(
      home: HomePage(
        walletContext: dependencies.walletContext,
        shoppingController: dependencies.shoppingController,
        consumerController: dependencies.consumerController,
        purchaseController: dependencies.purchaseController,
        productRepository: dependencies.productRepository,
        householdRoutinesController: dependencies.householdRoutinesController,
        walletGoalsLoader: goalLoader,
        walletDetailsDataLoader: (wallet) => WalletDetailsData.load(
          wallet,
          firestore: db,
          auth: auth,
          creditCardsRepository: cards,
        ),
      ),
    ));

    // The first Home load on a slow AVD (JIT verification, cold native
    // transports) can take far longer than later screens.
    Future<void> waitFor(Finder finder, {Duration timeout = const Duration(seconds: 90)}) async {
      final elapsed = Stopwatch()..start();
      while (finder.evaluate().isEmpty && elapsed.elapsed < timeout) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 100));
      }
      if (finder.evaluate().length != 1) {
        // Diagnostics only: what the screen showed when the wait ran out.
        final visible = find.byType(Text).evaluate()
            .map((element) => (element.widget as Text).data)
            .whereType<String>()
            .where((text) => text.trim().isNotEmpty)
            .take(80)
            .join(' | ');
        debugPrint('A02_ANDROID_WAIT_TIMEOUT finder=$finder visible=$visible');
      }
      expect(finder, findsOneWidget);
    }

    Future<void> openDetails(String id, String visible, String hidden) async {
      final balance = find.text(
        id == 'principal' ? 'Saldo disponível' : 'Total disponível',
      );
      await waitFor(balance);
      await tester.ensureVisible(balance);
      await tester.tap(balance);
      await tester.pumpAndSettle();
      final details = find.byType(WalletDetailsPage);
      await waitFor(details);
      expect(tester.widget<WalletDetailsPage>(details).wallet.id, id);
      final overview = find.byKey(const PageStorageKey('wallet-overview'));
      await waitFor(overview);
      await tester.drag(overview, const Offset(0, -1200));
      await tester.pumpAndSettle();
      await waitFor(find.text('Atalhos da carteira'));
      await waitFor(find.descendant(of: details, matching: find.text('1 meta')));
      await tester.tap(find.descendant(of: details, matching: find.text('Transações')));
      await tester.pumpAndSettle();
      await waitFor(find.descendant(of: details, matching: find.text(visible)));
      expect(find.descendant(of: details, matching: find.text(hidden)), findsNothing);
      await tester.tap(find.descendant(of: details, matching: find.byTooltip('Voltar')));
      await tester.pumpAndSettle();
    }

    await openDetails('principal', 'solo', 'shared');
    await tester.tap(find.text('Nós'));
    await waitFor(find.textContaining('nós!'));
    await openDetails(walletId, 'shared', 'solo');
    await tester.tap(find.text('Finanças'));
    await waitFor(find.text('Contas e carteiras'));
    await tester.ensureVisible(find.text('Contas e carteiras'));
    await tester.tap(find.text('Contas e carteiras'));
    await waitFor(find.text('Patrimônio total'));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();

    expect((await invoke('removeSharedMember', {'walletId': walletId, 'memberId': member}))['removedMemberId'], member);

    await bootstrap('member', member);
    await deny('removed-member #24 routineStore.getRoutinesByScope(sharedScope)', routineStore.getRoutinesByScope(sharedScope));
    await deny('removed-member #25 listStore.getItemsByList(a02-shared-list)', listStore.getItemsByList('a02-shared-list'));
    await deny('removed-member #26 categories.list(scopeId: wallet:walletId)', categories.list(scopeId: 'wallet:$walletId'));
    await deny('removed-member #27 consumption.getByScopeAndProduct( scopeId: sharedScope, productId: a02', consumption.getByScopeAndProduct(
      scopeId: sharedScope, productId: 'a02-learned',
    ), exception: 'B');
    await deny('removed-member #28 transactions.getTransactionsByWallet(walletId, wallet: shared)', transactions.getTransactionsByWallet(walletId, wallet: shared));
    await deny('removed-member #29 walletRef.collection(purchases).get(server)', walletRef.collection('purchases').get(const GetOptions(source: Source.server)));
    await deny('removed-member #30 budgets.getByWallet(wallet: shared)', budgets.getByWallet(wallet: shared));
    expect(await cards.getAuthorizedCardById(cardId: cardId, transactionWallet: shared), isNull);
    await deny('removed-member #31 invoke(getSettlementReceiptStatus, settlement)', invoke('getSettlementReceiptStatus', settlement));
    await deny('removed-member #32 invoke(listV1SavingsGoals, {walletId: walletId})', invoke('listV1SavingsGoals', {'walletId': walletId}));
    if (interim) {
      debugPrint('A02_INTERIM_UNEXPECTED_ALLOWED count=${unexpectedAllowed.length} ${unexpectedAllowed.join(' ; ')}');
      expect(unexpectedAllowed, isEmpty);
    }
    debugPrint('A02_RULES_VARIANT $rulesVariant');
    debugPrint('A02_ANDROID_NAVIGATION_VALIDATED home=true solo=true shared=true finances=true');
    debugPrint('A02_ANDROID_VALIDATED owner_bootstrap=true product_bootstrap=true solo_profiles=true outsider_denied=true shared_transactions=true receipts=true budgets_author_only=true routines=true lists=true categories=true consumption=true removed_member_denied=true cards=true invoices=true invites=true settlements=true');
  });
}
