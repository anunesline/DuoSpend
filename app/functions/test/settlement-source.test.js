'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const {transfersFor} = require('../settlement-source-reconciler');
const {contributesToSettlement} = require('../settlement-source');

const snapshot = data => ({data: () => data});
const members = ['payer', 'receiver'];
const purchase = amount => snapshot({walletId: 'shared', type: 'expense',
  value: amount, paidByMemberId: 'payer', memberShares: {receiver: amount},
  confirmationStatus: 'accepted'});
const paid = amount => snapshot({status: 'settled', fromMemberId: 'receiver',
  toMemberId: 'payer', amount});

test('reconciliation derives cents from persisted obligations and preserved receipts', () => {
  assert.deepEqual(transfersFor([purchase(12.34)], [], 'shared', members), [
    {fromMemberId: 'receiver', toMemberId: 'payer', amountCents: 1234},
  ]);
  assert.deepEqual(transfersFor([purchase(15)], [paid(12.34)], 'shared', members), [
    {fromMemberId: 'receiver', toMemberId: 'payer', amountCents: 266},
  ]);
  assert.deepEqual(transfersFor([purchase(10)], [paid(12.34)], 'shared', members), [
    {fromMemberId: 'payer', toMemberId: 'receiver', amountCents: 234},
  ]);
  assert.deepEqual(transfersFor([purchase(12.34)], [paid(12.34)], 'shared', members), []);
});

test('unconfirmed purchases and settlement entries do not create a second obligation', () => {
  const pending = snapshot({...purchase(12.34).data(), confirmationStatus: 'pending'});
  const financiallyPending = snapshot({...purchase(12.34).data(), financialStatus: 'pending'});
  const settlementEntry = snapshot({...purchase(12.34).data(), isSettlement: true});
  assert.deepEqual(transfersFor([pending, financiallyPending, settlementEntry], [], 'shared', members), []);
  assert.equal(contributesToSettlement(pending.data()), false);
  assert.equal(contributesToSettlement(financiallyPending.data()), false);
  assert.equal(contributesToSettlement(settlementEntry.data()), false);
});

test('reconciliation rejects a persisted expense whose shares do not total its value', () => {
  const invalid = snapshot({...purchase(12.34).data(), memberShares: {receiver: 10}});
  assert.throws(() => transfersFor([invalid], [], 'shared', members),
    /settlement_source_share_total_invalid/);
});
