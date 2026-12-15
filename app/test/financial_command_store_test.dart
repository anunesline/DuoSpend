import 'package:app/features/transactions/domain/services/financial_command_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('emenda preserva payload e isola UID e carteira entre instâncias', () async {
    final first = SharedPreferencesFinancialCommandStore();
    const payload = <String, dynamic>{
      'commandId': 'command-1', 'transactionId': 'transaction-1',
      'transactionWalletId': 'wallet-1', 'expectedRevision': 0,
      'amendment': {'amount': 11.0}, 'reason': 'Correção conferida',
    };
    final command = PendingFinancialCommand(
      commandId: 'command-1', transactionId: 'transaction-1',
      amendmentFingerprint: financialAmendmentFingerprint({
        'transactionId': 'transaction-1',
        'amendment': payload['amendment'], 'reason': payload['reason'],
      }),
      uid: 'owner-1', walletId: 'wallet-1', payload: payload,
    );
    await first.save(command);
    final restarted = SharedPreferencesFinancialCommandStore();
    final recovered = await restarted.findUnresolved(uid: 'owner-1', walletId: 'wallet-1');
    expect(recovered?.payload, payload);
    expect(recovered?.commandId, 'command-1');
    expect(await restarted.findUnresolved(uid: 'owner-2', walletId: 'wallet-1'), isNull);
    expect(await restarted.findUnresolved(uid: 'owner-1', walletId: 'wallet-2'), isNull);
    await expectLater(restarted.save(PendingFinancialCommand(
      commandId: 'command-1', transactionId: 'transaction-1',
      amendmentFingerprint: command.amendmentFingerprint,
      uid: 'owner-1', walletId: 'wallet-1',
      payload: {...payload, 'expectedRevision': 1},
    )), throwsStateError);
    expect((await restarted.findUnresolved(uid: 'owner-1', walletId: 'wallet-1'))?.payload,
      payload);
    await restarted.remove('command-1');
    expect(await restarted.findUnresolved(uid: 'owner-1', walletId: 'wallet-1'), isNull);
  });

  test('registro corrompido não é interpretado como ausência de pendência', () async {
    SharedPreferences.setMockInitialValues({
      'orbit.pending_financial_commands.v1': '{invalid-json',
    });
    await expectLater(SharedPreferencesFinancialCommandStore()
      .findUnresolved(uid: 'owner-1', walletId: 'wallet-1'),
      throwsFormatException);
  });

  test('correção de fatura pendente é enumerada somente para seu UID', () async {
    final store = SharedPreferencesFinancialCommandStore();
    await store.save(const PendingFinancialCommand(
      commandId: 'invoice-correction-1', transactionId: 'purchase-1',
      amendmentFingerprint: 'fingerprint-1', uid: 'owner-1',
      walletId: 'shared-1', payload: {
        'cardId': 'card-1', 'invoiceId': 'invoice-1',
        'transactionId': 'purchase-1', 'transactionWalletId': 'shared-1',
        'commandId': 'invoice-correction-1', 'expectedRevision': 1,
      },
    ));
    expect(await SharedPreferencesFinancialCommandStore()
      .pendingInvoiceCorrectionWallets('owner-1'), ['shared-1']);
    expect(await SharedPreferencesFinancialCommandStore()
      .pendingInvoiceCorrectionWallets('member-2'), isEmpty);
  });
}
