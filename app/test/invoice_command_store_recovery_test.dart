import 'package:app/features/home/data/repositories/invoice_command_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('responsabilidade preserva payload e isola UID e carteira', () async {
    final store = SharedPreferencesInvoiceCommandStore();
    const payload = <String, dynamic>{
      'cardId': 'card-1', 'transactionWalletId': 'wallet-1',
      'transactionId': 'purchase-1', 'expectedRevision': 0,
      'memberShares': {'owner-1': 25.0, 'member-1': 75.0},
      'reason': 'Conferido', 'commandId': 'command-1',
    };
    final command = PendingInvoiceCommand(
      commandId: 'command-1', operation: 'defineCardPurchaseResponsibilities',
      entityId: 'card-1:', payloadFingerprint: invoiceCommandFingerprint({
        for (final entry in payload.entries)
          if (entry.key != 'commandId') entry.key: entry.value,
      }),
      uid: 'owner-1', walletId: 'wallet-1', payload: payload,
    );
    await store.save(command);
    final restarted = SharedPreferencesInvoiceCommandStore();
    final pending = await restarted.findUnresolved(uid: 'owner-1',
      walletId: 'wallet-1', operation: 'defineCardPurchaseResponsibilities');
    expect(pending?.payload, payload);
    expect(await restarted.findUnresolved(uid: 'member-1', walletId: 'wallet-1',
      operation: 'defineCardPurchaseResponsibilities'), isNull);
    expect(await restarted.findUnresolved(uid: 'owner-1', walletId: 'wallet-2',
      operation: 'defineCardPurchaseResponsibilities'), isNull);
    await expectLater(restarted.save(PendingInvoiceCommand(
      commandId: 'command-1', operation: command.operation,
      entityId: command.entityId,
      payloadFingerprint: command.payloadFingerprint,
      uid: command.uid, walletId: command.walletId,
      payload: {...payload, 'expectedRevision': 1},
    )), throwsStateError);
    expect((await restarted.findUnresolved(uid: 'owner-1', walletId: 'wallet-1',
      operation: 'defineCardPurchaseResponsibilities'))?.payload, payload);
    await restarted.remove('command-1');
    expect(await restarted.findUnresolved(uid: 'owner-1', walletId: 'wallet-1',
      operation: 'defineCardPurchaseResponsibilities'), isNull);
  });

  test('registro corrompido não é tratado como comando ausente', () async {
    SharedPreferences.setMockInitialValues({
      'orbit.pending_invoice_commands.v1': '{invalid-json',
    });
    await expectLater(SharedPreferencesInvoiceCommandStore().findUnresolved(
      uid: 'owner-1', walletId: 'wallet-1',
      operation: 'defineCardPurchaseResponsibilities'),
      throwsFormatException);
  });
}
