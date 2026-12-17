import 'package:app/features/home/data/models/credit_card_invoice_model.dart';
import 'package:app/features/home/data/repositories/credit_card_repository.dart';
import 'package:app/features/home/data/repositories/invoice_command_store.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';

class _Store implements InvoiceCommandStore {
  final List<PendingInvoiceCommand> commands = [];

  @override
  Future<PendingInvoiceCommand?> findUnresolved({
    required String uid,
    required String walletId,
    required String operation,
  }) async {
    for (final command in commands) {
      if (command.uid == uid && command.walletId == walletId &&
          command.operation == operation) {
        return command;
      }
    }
    return null;
  }

  @override
  Future<PendingInvoiceCommand?> find({
    required String operation,
    required String entityId,
    required String payloadFingerprint,
  }) async {
    for (final command in commands) {
      if (command.operation == operation &&
          command.entityId == entityId &&
          command.payloadFingerprint == payloadFingerprint) {
        return command;
      }
    }
    return null;
  }

  @override
  Future<void> save(PendingInvoiceCommand command) async {
    commands.removeWhere((item) => item.commandId == command.commandId);
    commands.add(command);
  }

  @override
  Future<void> remove(String commandId) async {
    commands.removeWhere((item) => item.commandId == commandId);
  }
}

Map<String, dynamic> invoiceMap({
  String status = 'reopened',
  int revision = 1,
}) => {
  'id': '2026-11',
  'cardId': 'card-1',
  'ownerMemberId': 'owner',
  'referenceYear': 2026,
  'referenceMonth': 11,
  'closingDate': '2026-11-20T00:00:00.000Z',
  'dueDate': '2026-12-10T00:00:00.000Z',
  'total': 1000,
  'obligationAmountCents': 100000,
  'paymentsAppliedCents': 100000,
  'residualAmountCents': 0,
  'creditAmountCents': 0,
  'invoiceRevision': revision,
  'status': status,
  'createdAt': '2026-11-01T00:00:00.000Z',
  'updatedAt': '2026-11-10T00:00:00.000Z',
};

void main() {
  test('card activation uses backend instead of a direct document update', () async {
    final firestore = FakeFirebaseFirestore();
    final repository = CreditCardRepository(
      firestore: firestore,
      auth: MockFirebaseAuth(mockUser: MockUser(uid: 'owner'), signedIn: true),
      invoiceCommandStore: _Store(),
      callable: (name, data) async {
        expect(name, 'setCreditCardActive');
        expect(data, {'cardId': 'card-1', 'isActive': false});
        return {'idempotent': false};
      },
    );
    await repository.setCardActive(cardId: 'card-1', isActive: false);
    expect((await firestore.collection('creditCards').get()).docs, isEmpty);
  });

  test('card and invoice purchases preserve the unresolved-history notice', () async {
    final repository = CreditCardRepository(
      firestore: FakeFirebaseFirestore(),
      auth: MockFirebaseAuth(mockUser: MockUser(uid: 'owner'), signedIn: true),
      invoiceCommandStore: _Store(),
      callable: (name, data) async {
        expect(name, 'getCardPurchaseHistory');
        expect(data['cardId'], 'card-1');
        return {
          'transactions': [
            if (data['invoiceId'] == null) {'id': 'proven', 'value': 12},
          ],
          'links': [
            {'status': 'ambiguous'},
          ],
        };
      },
    );
    final card = await repository.getCardPurchases(cardId: 'card-1') as CardPurchaseHistory;
    expect(card.map((item) => item.id), ['proven']);
    expect(card.hasUnresolvedLinks, isTrue);
    final invoice = await repository.getInvoicePurchases(
      cardId: 'card-1',
      invoiceId: '2026-11',
    ) as CardPurchaseHistory;
    expect(invoice, isEmpty);
    expect(invoice.hasUnresolvedLinks, isTrue);
  });

  test('invoice model remains compatible with legacy documents', () {
    final invoice = CreditCardInvoiceModel.fromMap({
      ...invoiceMap(),
      'obligationAmountCents': null,
      'paymentsAppliedCents': null,
      'residualAmountCents': null,
      'creditAmountCents': null,
      'invoiceRevision': null,
      'status': 'paid',
    });
    expect(invoice.obligationAmountCents, 100000);
    expect(invoice.paymentsAppliedCents, 0);
    expect(invoice.invoiceRevision, 0);
    expect(invoice.isPaid, isTrue);
  });

  test(
    'card credit ledger reads normal, complementary and application history',
    () {
      final ledger = CreditCardCreditLedger.fromMap({
        'availableAmountCents': 11000,
        'recoveryRevision': 3,
        'restrictedCompensationCents': 6000,
        'credits': [
          {
            'creditId': 'credit-1',
            'creditKind': 'normal',
            'originalAmountCents': 20000,
          },
          {
            'creditId': 'credit-2',
            'creditKind': 'complementary',
            'originalAmountCents': 6000,
          },
        ],
        'applications': [
          {
            'applicationId': 'application-1',
            'creditId': 'credit-1',
            'amountCents': 15000,
            'activeAmountCents': 9000,
            'reversedCents': 6000,
          },
        ],
        'recoveries': [
          {'recoveryId': 'recovery-1', 'dueCents': 15000, 'pendingCents': 9000},
        ],
        'reversals': [
          {'reversalId': 'reversal-1', 'amountCents': 15000},
        ],
      });
      expect(ledger.availableAmountCents, 11000);
      expect(ledger.availableAmount, 110);
      expect(ledger.credits, hasLength(2));
      expect(ledger.applications.single['amountCents'], 15000);
      expect(ledger.applications.single['activeAmountCents'], 9000);
      expect(ledger.recoveryRevision, 3);
      expect(ledger.restrictedCompensationCents, 6000);
      expect(ledger.recoveries.single['pendingCents'], 9000);
    },
  );

  test('reopen requires user reason before invoking backend', () async {
    var calls = 0;
    final repository = CreditCardRepository(
      firestore: FakeFirebaseFirestore(),
      auth: MockFirebaseAuth(mockUser: MockUser(uid: 'owner'), signedIn: true),
      invoiceCommandStore: _Store(),
      callable: (_, data) async {
        expect(data, isNotEmpty);
        calls++;
        return {};
      },
    );
    await expectLater(
      repository.reopenInvoice(
        cardId: 'card-1',
        invoiceId: '2026-11',
        expectedRevision: 0,
        reason: '   ',
        confirmed: true,
      ),
      throwsArgumentError,
    );
    expect(calls, 0);
  });

  test(
    'lost response retry reuses commandId and a completed new action gets a new one',
    () async {
      final store = _Store();
      final commandIds = <String>[];
      var failFirst = true;
      final repository = CreditCardRepository(
        firestore: FakeFirebaseFirestore(),
        auth: MockFirebaseAuth(
          mockUser: MockUser(uid: 'owner'),
          signedIn: true,
        ),
        invoiceCommandStore: store,
        callable: (name, data) async {
          expect(name, 'reopenCreditCardInvoice');
          commandIds.add(data['commandId'] as String);
          if (failFirst) {
            failFirst = false;
            throw Exception('resposta perdida');
          }
          return {'invoice': invoiceMap()};
        },
      );
      Future<CreditCardInvoiceModel> action() => repository.reopenInvoice(
        cardId: 'card-1',
        invoiceId: '2026-11',
        expectedRevision: 0,
        reason: 'Valor incorreto',
        confirmed: true,
      );
      await expectLater(action(), throwsException);
      expect(store.commands, hasLength(1));
      await action();
      expect(commandIds[1], commandIds[0]);
      expect(store.commands, isEmpty);
      await action();
      expect(commandIds[2], isNot(commandIds[1]));
    },
  );

  test(
    'responsibility command preserves payload and commandId on retry',
    () async {
      final store = _Store();
      final commandIds = <String>[];
      var failFirst = true;
      final repository = CreditCardRepository(
        firestore: FakeFirebaseFirestore(),
        auth: MockFirebaseAuth(
          mockUser: MockUser(uid: 'owner'),
          signedIn: true,
        ),
        invoiceCommandStore: store,
        callable: (name, data) async {
          expect(name, 'defineCardPurchaseResponsibilities');
          expect(data['memberShares'], {'owner': 60.0, 'member': 40.0});
          expect(data['reason'], 'Divisão combinada');
          commandIds.add(data['commandId'] as String);
          if (failFirst) {
            failFirst = false;
            throw Exception('resposta perdida');
          }
          return {
            'completed': true,
            'reconciliationStatus': 'notRequired',
            'transaction': {
              'id': 'purchase-1',
              'walletId': 'shared-1',
              'description': 'Compra',
              'value': 100,
              'type': 'expense',
              'date': '2026-11-19T00:00:00.000Z',
              'createdAt': '2026-11-19T00:00:00.000Z',
            },
          };
        },
      );
      Future<Map<String, dynamic>> action() =>
          repository.definePurchaseResponsibilities(
            cardId: 'card-1',
            transactionWalletId: 'shared-1',
            transactionId: 'purchase-1',
            expectedRevision: 2,
            memberShares: const {'owner': 60, 'member': 40},
            reason: 'Divisão combinada',
          );
      await expectLater(action(), throwsException);
      await action();
      expect(commandIds, hasLength(2));
      expect(commandIds[1], commandIds[0]);
      expect(store.commands, isEmpty);
    },
  );

  test(
    'responsibility command reconciles before clearing pending command',
    () async {
      final store = _Store();
      final calls = <String>[];
      final repository = CreditCardRepository(
        firestore: FakeFirebaseFirestore(),
        auth: MockFirebaseAuth(
          mockUser: MockUser(uid: 'owner'),
          signedIn: true,
        ),
        invoiceCommandStore: store,
        callable: (name, data) async {
          calls.add(name);
          if (name == 'defineCardPurchaseResponsibilities') {
            return {
              'completed': false,
              'reconciliationStatus': 'pending',
              'reconciliationId': 'shared-1:purchase-1:3',
              'transaction': {
                'id': 'purchase-1',
                'walletId': 'shared-1',
                'description': 'Compra',
                'value': 100,
                'type': 'expense',
                'date': '2026-11-19T00:00:00.000Z',
                'createdAt': '2026-11-19T00:00:00.000Z',
              },
            };
          }
          expect(name, 'reconcileSettlementAmendment');
          expect(data['reconciliationId'], 'shared-1:purchase-1:3');
          return {
            'reconciliation': {'status': 'applied'},
          };
        },
      );

      final result = await repository.definePurchaseResponsibilities(
        cardId: 'card-1',
        transactionWalletId: 'shared-1',
        transactionId: 'purchase-1',
        expectedRevision: 2,
        memberShares: const {'owner': 60, 'member': 40},
        reason: 'Divisão combinada',
      );

      expect(result['completed'], isTrue);
      expect(calls, [
        'defineCardPurchaseResponsibilities',
        'reconcileSettlementAmendment',
      ]);
      expect(store.commands, isEmpty);
    },
  );

  test(
    'recovery payment rejects no client fields and persists retry command',
    () async {
      final store = _Store();
      final commandIds = <String>[];
      var failFirst = true;
      final repository = CreditCardRepository(
        firestore: FakeFirebaseFirestore(),
        auth: MockFirebaseAuth(
          mockUser: MockUser(uid: 'owner'),
          signedIn: true,
        ),
        invoiceCommandStore: store,
        callable: (name, data) async {
          expect(name, 'payCardCreditRecovery');
          expect(data['amountCents'], 9000);
          commandIds.add(data['commandId'] as String);
          if (failFirst) {
            failFirst = false;
            throw Exception('timeout');
          }
          return {'recoveryId': 'recovery-1'};
        },
      );
      Future<Map<String, dynamic>> action() => repository.payCardCreditRecovery(
        cardId: 'card-1',
        recoveryId: 'recovery-1',
        amountCents: 9000,
        expectedRevision: 3,
      );
      await expectLater(action(), throwsException);
      await action();
      expect(commandIds[1], commandIds[0]);
    },
  );
}
