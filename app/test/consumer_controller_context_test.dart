import 'dart:async';

import 'package:app/core/context/wallet_context.dart';
import 'package:app/features/consumers/data/repositories/firestore_consumer_profile_repository.dart';
import 'package:app/features/consumers/domain/consumer_profile_entity.dart';
import 'package:app/features/consumers/domain/consumer_type.dart';
import 'package:app/features/consumers/domain/repositories/consumer_profile_repository.dart';
import 'package:app/features/consumers/domain/services/consumer_bootstrap.dart';
import 'package:app/features/consumers/domain/services/consumer_flow_service.dart';
import 'package:app/features/consumers/domain/services/consumer_lifecycle_service.dart';
import 'package:app/features/consumers/domain/usecases/create_consumer_usecase.dart';
import 'package:app/features/consumers/domain/usecases/delete_consumer_usecase.dart';
import 'package:app/features/consumers/domain/usecases/get_consumer_by_id_usecase.dart';
import 'package:app/features/consumers/domain/usecases/get_consumers_by_wallet_id_usecase.dart';
import 'package:app/features/consumers/domain/usecases/get_default_consumer_usecase.dart';
import 'package:app/features/consumers/domain/usecases/save_consumer_usecase.dart';
import 'package:app/features/consumers/presentation/controllers/consumer_controller.dart';
import 'package:app/features/home/data/models/wallet_model.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

ConsumerFlowService _flow(ConsumerProfileRepository repository) {
  final lifecycle = ConsumerLifecycleService(repository);
  return ConsumerFlowService(
    consumerBootstrap: ConsumerBootstrap(repository),
    createConsumer: CreateConsumerUseCase(lifecycle),
    saveConsumer: SaveConsumerUseCase(lifecycle),
    deleteConsumer: DeleteConsumerUseCase(lifecycle),
    getConsumerById: GetConsumerByIdUseCase(lifecycle),
    getConsumersByWalletId: GetConsumersByWalletIdUseCase(lifecycle),
    getDefaultConsumer: GetDefaultConsumerUseCase(lifecycle),
  );
}

class _DelayedConsumerRepository extends FirestoreConsumerProfileRepository {
  final int delayedRead;
  final started = Completer<void>();
  final release = Completer<void>();
  int reads = 0;

  _DelayedConsumerRepository(FakeFirebaseFirestore db, this.delayedRead)
    : super(firestore: db);

  @override
  Future<List<ConsumerProfileEntity>> getByWalletId(String walletId) async {
    if (++reads == delayedRead) {
      started.complete();
      await release.future;
    }
    return super.getByWalletId(walletId);
  }
}

void main() {
  test(
    'account detail resolves its consumer without changing the Home',
    () async {
      final db = FakeFirebaseFirestore();
      final repository = FirestoreConsumerProfileRepository(firestore: db);
      final service = _flow(repository);
      final accounts = [
        WalletModel(id: 'A', name: 'Principal', balance: 100, ownerId: 'user'),
        WalletModel(id: 'B', name: 'Inter', balance: 900, ownerId: 'user'),
      ];
      for (final account in accounts) {
        await repository.save(
          ConsumerProfileEntity(
            id: '${account.id}_owner',
            walletId: account.id,
            name: 'Titular ${account.name}',
            type: ConsumerType.person,
            createdAt: DateTime(2026, 9, 1),
          ),
        );
      }
      final before = db.dump();
      final homeContext = WalletContext()
        ..initialize(wallets: accounts, selectedWallet: accounts.first);
      final home = ConsumerController(service, homeContext);
      addTearDown(homeContext.dispose);
      addTearDown(home.dispose);
      await home.initializeWallet(walletId: 'A');
      expect(home.selectedConsumer?.id, 'A_owner');

      final detailContext = WalletContext()
        ..initialize(wallets: accounts, selectedWallet: accounts.last);
      final detail = home.forContext(detailContext);
      try {
        // NewTransactionPage resolves the default consumer at save time.
        await detail.initializeWallet(walletId: 'B');
        expect(detail.errorMessage, isNull);
        expect(detail.selectedConsumer?.id, 'B_owner');
        expect(detail.selectedConsumer?.walletId, 'B');
        expect(detail.consumers.map((consumer) => consumer.walletId), ['B']);
        expect(home.selectedConsumer?.id, 'A_owner');
        expect(home.activeWalletId, 'A');
        expect(homeContext.walletId, 'A');
        expect(db.dump(), before, reason: 'Existing consumers keep their IDs.');
      } finally {
        detail.dispose();
        detailContext.dispose();
      }

      await home.loadConsumers(walletId: 'A');
      expect(home.selectedConsumer?.id, 'A_owner');
      expect(home.errorMessage, isNull);
    },
  );

  for (final delayedRead in [1, 2, 3]) {
    for (final fails in [false, true]) {
      test(
        'closing detail during consumer read $delayedRead, failure=$fails',
        () async {
          final db = FakeFirebaseFirestore();
          final repository = _DelayedConsumerRepository(db, delayedRead);
          await repository.save(
            ConsumerProfileEntity(
              id: 'B_owner',
              walletId: 'B',
              name: 'Titular Inter',
              type: ConsumerType.person,
              createdAt: DateTime(2026, 9, 1),
            ),
          );
          final wallet = WalletModel(id: 'B', name: 'Inter', balance: 900);
          final context = WalletContext()
            ..initialize(wallets: [wallet], selectedWallet: wallet);
          final controller = ConsumerController(_flow(repository), context);
          var notifications = 0;
          controller.addListener(() => notifications++);

          final loading = controller.initializeWallet(walletId: 'B');
          await repository.started.future;
          expect(notifications, 1);
          controller.dispose();
          context.dispose();
          if (fails) {
            repository.release.completeError(StateError('Read failed'));
          } else {
            repository.release.complete();
          }

          await expectLater(loading, completes);
          expect(notifications, 1);
          expect(controller.activeWalletId, isNull);
          expect(controller.selectedConsumer, isNull);
          expect(controller.errorMessage, isNull);
          expect(repository.reads, delayedRead);
        },
      );
    }
  }
}
