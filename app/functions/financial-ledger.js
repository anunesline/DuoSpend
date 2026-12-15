'use strict';

const crypto = require('node:crypto');

const LEDGER_VERSION = 1;
const CENTS_PER_UNIT = 100;

function requireNonEmptyString(value, field) {
  const normalized = String(value ?? '').trim();
  if (!normalized) throw new Error(`${field}_required`);
  return normalized;
}

function amountToCents(value, field = 'amount') {
  const number = typeof value === 'number' ? value : Number(value);
  if (!Number.isFinite(number)) throw new Error(`${field}_invalid`);
  const cents = Math.round(number * CENTS_PER_UNIT);
  if (!Number.isSafeInteger(cents) || Math.abs(number - (cents / CENTS_PER_UNIT)) > 1e-9) {
    throw new Error(`${field}_must_have_at_most_two_decimal_places`);
  }
  return cents;
}

function requirePositiveCents(value, field = 'amountCents') {
  if (!Number.isSafeInteger(value) || value <= 0) throw new Error(`${field}_invalid`);
  return value;
}

function requireRevision(value, field = 'expectedRevision') {
  if (!Number.isSafeInteger(value) || value < 0) throw new Error(`${field}_invalid`);
  return value;
}

function stableJson(value) {
  if (Array.isArray(value)) return `[${value.map(stableJson).join(',')}]`;
  if (value && typeof value === 'object') {
    return `{${Object.keys(value).sort().map((key) => `${JSON.stringify(key)}:${stableJson(value[key])}`).join(',')}}`;
  }
  return JSON.stringify(value);
}

function fingerprint(payload) {
  return crypto.createHash('sha256').update(stableJson(payload)).digest('hex');
}

function buildCommand({commandId, expectedRevision, operationType, transactionId, amountCents, payload}) {
  const command = {
    commandId: requireNonEmptyString(commandId, 'command_id'),
    expectedRevision: requireRevision(expectedRevision),
    operationType: requireNonEmptyString(operationType, 'operation_type'),
    transactionId: requireNonEmptyString(transactionId, 'transaction_id'),
    amountCents: requirePositiveCents(amountCents),
    payload: payload ?? {},
  };
  return {...command, payloadFingerprint: fingerprint({
    operationType: command.operationType,
    transactionId: command.transactionId,
    amountCents: command.amountCents,
    payload: command.payload,
  })};
}

function assertExpectedRevision({currentRevision, expectedRevision}) {
  requireRevision(currentRevision, 'currentRevision');
  requireRevision(expectedRevision);
  if (currentRevision !== expectedRevision) throw new Error('financial_revision_conflict');
  return currentRevision + 1;
}

function assertIdempotentReplay({existingCommand, command}) {
  if (!existingCommand) return false;
  if (existingCommand.commandId !== command.commandId ||
      existingCommand.payloadFingerprint !== command.payloadFingerprint ||
      existingCommand.transactionId !== command.transactionId ||
      existingCommand.operationType !== command.operationType) {
    throw new Error('financial_command_conflict');
  }
  return true;
}

function ledgerOperation({operationId, command, revision, now, state = 'applied', extra = {}}) {
  requireNonEmptyString(operationId, 'operation_id');
  requireRevision(revision, 'financialRevision');
  return {
    operationId,
    ledgerVersion: LEDGER_VERSION,
    commandId: command.commandId,
    expectedRevision: command.expectedRevision,
    financialRevision: revision,
    operationType: command.operationType,
    transactionId: command.transactionId,
    amountCents: command.amountCents,
    payloadFingerprint: command.payloadFingerprint,
    state,
    createdAt: now,
    ...extra,
  };
}

module.exports = {
  LEDGER_VERSION,
  CENTS_PER_UNIT,
  amountToCents,
  assertExpectedRevision,
  assertIdempotentReplay,
  buildCommand,
  fingerprint,
  ledgerOperation,
  requirePositiveCents,
  stableJson,
};
