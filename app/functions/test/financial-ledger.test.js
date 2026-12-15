'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const ledger = require('../financial-ledger');

test('converte valores exatos para centavos sem aceitar frações de centavo', () => {
  assert.equal(ledger.amountToCents(125.5), 12550);
  assert.equal(ledger.amountToCents('0.01'), 1);
  assert.throws(() => ledger.amountToCents(1.005), /at_most_two_decimal_places/);
});

test('fingerprint de comando é determinístico e independe da ordem das chaves', () => {
  const first = ledger.buildCommand({
    commandId: 'command-1', expectedRevision: 0, operationType: 'transactionSettlement',
    transactionId: 'transaction-1', amountCents: 1234, payload: {sourceId: 'wallet-a', payerId: 'member-a'},
  });
  const second = ledger.buildCommand({
    commandId: 'command-1', expectedRevision: 0, operationType: 'transactionSettlement',
    transactionId: 'transaction-1', amountCents: 1234, payload: {payerId: 'member-a', sourceId: 'wallet-a'},
  });
  assert.equal(first.payloadFingerprint, second.payloadFingerprint);
  assert.equal(ledger.assertIdempotentReplay({existingCommand: first, command: second}), true);
});

test('repetição com o mesmo commandId e payload diferente é conflito', () => {
  const command = ledger.buildCommand({
    commandId: 'command-1', expectedRevision: 0, operationType: 'transactionSettlement',
    transactionId: 'transaction-1', amountCents: 1234, payload: {sourceId: 'wallet-a'},
  });
  const changed = ledger.buildCommand({
    commandId: 'command-1', expectedRevision: 0, operationType: 'transactionSettlement',
    transactionId: 'transaction-1', amountCents: 1234, payload: {sourceId: 'wallet-b'},
  });
  assert.throws(() => ledger.assertIdempotentReplay({existingCommand: command, command: changed}), /financial_command_conflict/);
});

test('revisão avança uma vez e rejeita concorrência obsoleta', () => {
  assert.equal(ledger.assertExpectedRevision({currentRevision: 3, expectedRevision: 3}), 4);
  assert.throws(() => ledger.assertExpectedRevision({currentRevision: 4, expectedRevision: 3}), /financial_revision_conflict/);
});

test('operação de ledger preserva centavos, revisão e identidade do comando', () => {
  const command = ledger.buildCommand({
    commandId: 'command-1', expectedRevision: 2, operationType: 'transactionSettlement',
    transactionId: 'transaction-1', amountCents: 1234, payload: {},
  });
  const operation = ledger.ledgerOperation({operationId: 'op-1', command, revision: 3, now: '2026-11-18T00:00:00.000Z'});
  assert.deepEqual(operation, {
    operationId: 'op-1', ledgerVersion: 1, commandId: 'command-1', expectedRevision: 2,
    financialRevision: 3, operationType: 'transactionSettlement', transactionId: 'transaction-1',
    amountCents: 1234, payloadFingerprint: command.payloadFingerprint, state: 'applied',
    createdAt: '2026-11-18T00:00:00.000Z',
  });
});

test('commands require valid revisions and integer cents', () => {
  assert.throws(() => ledger.buildCommand({
    commandId: 'command-1', expectedRevision: -1,
    operationType: 'transactionSettlement', transactionId: 'transaction-1',
    amountCents: 100, payload: {},
  }), /expectedRevision_invalid/);
  assert.throws(() => ledger.buildCommand({
    commandId: 'command-1', expectedRevision: 0,
    operationType: 'transactionSettlement', transactionId: 'transaction-1',
    amountCents: 100.5, payload: {},
  }), /amountCents_invalid/);
});
