import 'package:app/features/settings/data/orbit_reset_service.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late FakeFirebaseFirestore firestore;

  OrbitResetService serviceFor(
    String userId, {
    Future<void> Function(String taskId)? cancelTaskReminder,
  }) => OrbitResetService(
    firestore: firestore,
    auth: MockFirebaseAuth(mockUser: MockUser(uid: userId), signedIn: true),
    cancelTaskReminder: cancelTaskReminder,
  );

  setUp(() async {
    firestore = FakeFirebaseFirestore();
    await firestore.collection('wallets').doc('shared').set({
      'type': 'shared',
      'memberIds': ['aline', 'matheus'],
      'balance': 100,
    });
    await firestore
        .collection('wallets')
        .doc('shared')
        .collection('transactions')
        .doc('expense')
        .set({'value': 50});
  });

  test(
    'shared reset requires both authorized members before deleting data',
    () async {
      final aline = serviceFor('aline');
      final matheus = serviceFor('matheus');

      await aline.requestSharedReset(
        walletId: 'shared',
        memberIds: ['aline', 'matheus'],
      );
      expect(
        (await firestore
                .collection('wallets')
                .doc('shared')
                .collection('transactions')
                .doc('expense')
                .get())
            .exists,
        isTrue,
      );

      final pending = await matheus.getPendingSharedReset('shared');
      expect(pending, isNotNull);
      expect(
        await matheus.confirmSharedReset(
          walletId: 'shared',
          requestId: pending!.id,
          memberIds: ['aline', 'matheus'],
        ),
        isTrue,
      );
      expect(
        (await firestore
                .collection('wallets')
                .doc('shared')
                .collection('transactions')
                .doc('expense')
                .get())
            .exists,
        isFalse,
      );
    },
  );

  test('requester can cancel a pending shared reset', () async {
    final aline = serviceFor('aline');
    await aline.requestSharedReset(
      walletId: 'shared',
      memberIds: ['aline', 'matheus'],
    );
    final request = await aline.getPendingSharedReset('shared');
    await aline.cancelSharedReset(walletId: 'shared', requestId: request!.id);
    expect(await aline.getPendingSharedReset('shared'), isNull);
    expect(
      (await firestore
              .collection('wallets')
              .doc('shared')
              .collection('transactions')
              .doc('expense')
              .get())
          .exists,
      isTrue,
    );
  });

  test(
    'non-member cannot request, confirm, or cancel a shared reset',
    () async {
      final aline = serviceFor('aline');
      final outsider = serviceFor('other');
      await expectLater(
        outsider.requestSharedReset(
          walletId: 'shared',
          memberIds: ['aline', 'matheus'],
        ),
        throwsStateError,
      );
      await aline.requestSharedReset(
        walletId: 'shared',
        memberIds: ['aline', 'matheus'],
      );
      final request = await aline.getPendingSharedReset('shared');
      await expectLater(
        outsider.confirmSharedReset(
          walletId: 'shared',
          requestId: request!.id,
          memberIds: ['aline', 'matheus'],
        ),
        throwsStateError,
      );
      await expectLater(
        outsider.cancelSharedReset(walletId: 'shared', requestId: request.id),
        throwsStateError,
      );
    },
  );

  test(
    'individual reset removes personal derived data but preserves shared data',
    () async {
      final cancelledTaskIds = <String>[];
      final aline = serviceFor(
        'aline',
        cancelTaskReminder: (taskId) async => cancelledTaskIds.add(taskId),
      );
      final soloWallet = firestore.collection('wallets').doc('aline-solo');
      final sharedWallet = firestore.collection('wallets').doc('shared');
      await soloWallet.set({
        'ownerId': 'aline',
        // Legacy Solo wallets omit type; WalletType.fromValue defaults this to
        // individual.
        'memberIds': ['aline'],
      });
      await soloWallet.collection('budgets').doc('legacy-solo').set({});
      await firestore
          .collection('users')
          .doc('aline')
          .collection('budgets')
          .doc('solo')
          .set({'walletId': 'aline-solo'});
      await sharedWallet.collection('budgets').doc('ours').set({});

      final soloGoal = firestore.collection('savingsGoals').doc('solo-goal');
      final sharedGoal = firestore
          .collection('savingsGoals')
          .doc('shared-goal');
      await soloGoal.set({
        'walletId': 'aline-solo',
        'createdByUserId': 'aline',
        'memberIds': ['aline'],
      });
      await soloGoal.collection('movements').doc('contribution').set({});
      await sharedGoal.set({
        'walletId': 'shared',
        'createdByUserId': 'aline',
        'memberIds': ['aline', 'matheus'],
      });
      await sharedGoal.collection('movements').doc('contribution').set({});
      await firestore.collection('consumers').doc('solo-consumer').set({
        'walletId': 'aline-solo',
      });
      await firestore.collection('consumers').doc('shared-consumer').set({
        'walletId': 'shared',
      });
      await firestore.collection('household_tasks').doc('solo-task').set({
        'scopeId': 'user:aline',
        'scope': 'personal',
      });
      await firestore.collection('household_tasks').doc('legacy-solo-task').set(
        {'scopeId': 'aline', 'scope': 'personal'},
      );
      await firestore.collection('household_tasks').doc('shared-task').set({
        'scopeId': 'household:aline|matheus',
        'scope': 'shared',
      });
      await firestore.collection('household_routines').doc('solo-routine').set({
        'scopeId': 'user:aline',
      });
      await firestore
          .collection('household_routines')
          .doc('legacy-solo-routine')
          .set({'scopeId': 'aline'});
      await firestore
          .collection('household_routines')
          .doc('shared-routine')
          .set({'scopeId': 'household:aline|matheus'});
      final product = firestore
          .collection('users')
          .doc('aline')
          .collection('products')
          .doc('milk');
      await product.set({});
      await product.collection('priceHistory').doc('purchase').set({});
      await firestore
          .collection('users')
          .doc('aline')
          .collection('accountTransfers')
          .doc('transfer')
          .set({});
      for (final collection in [
        'household_lists',
        'household_list_items',
        'household_list_purchase_events',
        'consumption_events',
      ]) {
        await firestore.collection(collection).doc('personal-$collection').set({
          'scopeId': 'user:aline',
        });
        await firestore.collection(collection).doc('shared-$collection').set({
          'scopeId': 'household:aline|matheus',
        });
      }

      await aline.resetMyData();

      expect((await soloWallet.get()).exists, isFalse);
      expect(
        (await soloWallet.collection('budgets').doc('legacy-solo').get())
            .exists,
        isFalse,
      );
      expect(
        (await firestore
                .collection('users')
                .doc('aline')
                .collection('budgets')
                .doc('solo')
                .get())
            .exists,
        isFalse,
      );
      expect(
        (await sharedWallet.collection('budgets').doc('ours').get()).exists,
        isTrue,
      );
      expect((await soloGoal.get()).exists, isFalse);
      expect(
        (await soloGoal.collection('movements').doc('contribution').get())
            .exists,
        isFalse,
      );
      expect((await sharedGoal.get()).exists, isTrue);
      expect(
        (await sharedGoal.collection('movements').doc('contribution').get())
            .exists,
        isTrue,
      );
      expect(
        (await firestore.collection('consumers').doc('solo-consumer').get())
            .exists,
        isFalse,
      );
      expect(
        (await firestore.collection('consumers').doc('shared-consumer').get())
            .exists,
        isTrue,
      );
      expect(
        (await firestore.collection('household_tasks').doc('solo-task').get())
            .exists,
        isFalse,
      );
      expect(
        (await firestore
                .collection('household_tasks')
                .doc('legacy-solo-task')
                .get())
            .exists,
        isFalse,
      );
      expect(
        (await firestore.collection('household_tasks').doc('shared-task').get())
            .exists,
        isTrue,
      );
      expect(
        (await firestore
                .collection('household_routines')
                .doc('solo-routine')
                .get())
            .exists,
        isFalse,
      );
      expect(
        (await firestore
                .collection('household_routines')
                .doc('legacy-solo-routine')
                .get())
            .exists,
        isFalse,
      );
      expect(
        (await firestore
                .collection('household_routines')
                .doc('shared-routine')
                .get())
            .exists,
        isTrue,
      );
      expect(cancelledTaskIds, containsAll(['solo-task', 'legacy-solo-task']));
      expect((await product.get()).exists, isFalse);
      expect(
        (await product.collection('priceHistory').doc('purchase').get()).exists,
        isFalse,
      );
      expect(
        (await firestore
                .collection('users')
                .doc('aline')
                .collection('accountTransfers')
                .doc('transfer')
                .get())
            .exists,
        isFalse,
      );
      expect(
        (await firestore
                .collection('household_lists')
                .doc('personal-household_lists')
                .get())
            .exists,
        isFalse,
      );
      expect(
        (await firestore
                .collection('consumption_events')
                .doc('personal-consumption_events')
                .get())
            .exists,
        isFalse,
      );
      expect(
        (await firestore
                .collection('household_lists')
                .doc('shared-household_lists')
                .get())
            .exists,
        isTrue,
      );
      expect(
        (await firestore
                .collection('consumption_events')
                .doc('shared-consumption_events')
                .get())
            .exists,
        isTrue,
      );

      await aline.resetMyData();
      expect(cancelledTaskIds, hasLength(2));
      expect((await sharedGoal.get()).exists, isTrue);
      expect(
        (await sharedWallet.collection('budgets').doc('ours').get()).exists,
        isTrue,
      );
    },
  );

  test(
    'shared reset removes only shared lists and consumption events',
    () async {
      final aline = serviceFor('aline');
      final matheus = serviceFor('matheus');
      for (final collection in [
        'household_lists',
        'household_list_items',
        'household_list_purchase_events',
        'consumption_events',
      ]) {
        await firestore.collection(collection).doc('personal-$collection').set({
          'scopeId': 'user:aline',
        });
        await firestore.collection(collection).doc('shared-$collection').set({
          'scopeId': 'household:aline|matheus',
        });
      }
      await aline.requestSharedReset(
        walletId: 'shared',
        memberIds: ['aline', 'matheus'],
      );
      final request = await matheus.getPendingSharedReset('shared');
      await matheus.confirmSharedReset(
        walletId: 'shared',
        requestId: request!.id,
        memberIds: ['aline', 'matheus'],
      );

      expect(
        (await firestore
                .collection('household_lists')
                .doc('shared-household_lists')
                .get())
            .exists,
        isFalse,
      );
      expect(
        (await firestore
                .collection('consumption_events')
                .doc('shared-consumption_events')
                .get())
            .exists,
        isFalse,
      );
      expect(
        (await firestore
                .collection('household_lists')
                .doc('personal-household_lists')
                .get())
            .exists,
        isTrue,
      );
      expect(
        (await firestore
                .collection('consumption_events')
                .doc('personal-consumption_events')
                .get())
            .exists,
        isTrue,
      );
    },
  );
}
