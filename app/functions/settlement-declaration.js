'use strict';

const {createHash} = require('node:crypto');
const {assertOwnerFinancialWritesOpen} = require('./card-lifecycle');
const {settlementSummary} = require('./v1-private-reads');
const validId = id => typeof id === 'string' && id.length > 0 && id.length <= 256 &&
  id.trim() === id && !id.includes('/') && id !== '.' && id !== '..';

async function changeSettlementDeclaration(db, uid, data, action) {
  const {walletId, settlementId, expectedRevision, payerWalletId, notes} = data ?? {};
  const declaring = action === 'declare';
  const allowed = ['walletId', 'settlementId', 'expectedRevision', ...(declaring ? ['payerWalletId', 'notes'] : [])];
  if (!data || typeof data !== 'object' || Array.isArray(data) ||
      Object.keys(data).some(key => !allowed.includes(key)) ||
      !validId(walletId) || !validId(settlementId) ||
      !Number.isSafeInteger(expectedRevision) || expectedRevision < 0 ||
      (declaring && !validId(payerWalletId)) ||
      (notes != null && (typeof notes !== 'string' || notes.length > 1000))) {
    throw new Error('settlement_declaration_input_invalid');
  }
  const fingerprint = createHash('sha256')
    .update(JSON.stringify([action, expectedRevision, payerWalletId ?? null, notes ?? null]))
    .digest('hex');
  const walletRef = db.collection('wallets').doc(walletId);
  const ref = walletRef.collection('settlements').doc(settlementId);
  const impactRef = db.collection('financialOperations').doc(`${settlementId}:settlement-impact:v1`);
  return db.runTransaction(async tx => {
    const [walletSnapshot, current, impact] = await tx.getAll(walletRef, ref, impactRef);
    const wallet = walletSnapshot.data(), row = current.data(), members = wallet?.memberIds;
    if (wallet?.type !== 'shared' || !Array.isArray(members) || !members.includes(uid) ||
        !members.includes(wallet.ownerId) || !row || row.fromMemberId !== uid ||
        !validId(row.toMemberId) || row.toMemberId === uid || !members.includes(row.toMemberId) ||
        (row.walletId != null && row.walletId !== walletId) ||
        (row.id != null && row.id !== settlementId)) {
      throw new Error('settlement_unavailable');
    }
    if (impact.exists || row.status === 'settled' || row.status === 'superseded' ||
        row.settlementTransactionId != null || row.receiptConfirmedAt != null ||
        row.receiptConfirmedByMemberId != null || row.settledAt != null || row.receiverWalletId != null ||
        !Number.isFinite(Number(row.amount)) || Number(row.amount) <= 0) {
      throw new Error('settlement_declaration_state_conflict');
    }
    const revision = row.declarationRevision ?? 0;
    if (!Number.isSafeInteger(revision) || revision < 0 || revision >= Number.MAX_SAFE_INTEGER) {
      throw new Error('settlement_declaration_revision_invalid');
    }
    const nextStatus = declaring ? 'awaiting_confirmation' : 'pending';
    if (revision === expectedRevision + 1 && row.declarationFingerprint === fingerprint && row.status === nextStatus) {
      return {settlement: settlementSummary(settlementId, walletId, row), idempotent: true};
    }
    if (revision !== expectedRevision || row.status !== (declaring ? 'pending' : 'awaiting_confirmation') ||
        (!declaring && row.paymentDeclaredByMemberId != null && row.paymentDeclaredByMemberId !== uid)) {
      throw new Error('settlement_declaration_state_conflict');
    }
    if (declaring) {
      const sourceRef = payerWalletId === 'principal'
        ? db.doc(`users/${uid}/wallets/principal`) : db.collection('wallets').doc(payerWalletId);
      const source = (await tx.get(sourceRef)).data();
      if (!source || (source.type && source.type !== 'individual') ||
          (source.ownerId && source.ownerId !== uid) ||
          (payerWalletId !== 'principal' && (source.type !== 'individual' || source.ownerId !== uid))) {
        throw new Error('settlement_declaration_source_invalid');
      }
    }
    for (const member of new Set(members)) await assertOwnerFinancialWritesOpen(db, tx, member);
    const patch = {
      status: nextStatus, declarationRevision: revision + 1, declarationFingerprint: fingerprint,
      payerWalletId: declaring ? payerWalletId : null,
      paymentDeclaredAt: declaring ? new Date().toISOString() : null,
      paymentDeclaredByMemberId: declaring ? uid : null,
      ...(declaring && notes != null ? {notes} : {}),
    };
    tx.update(ref, patch);
    return {settlement: settlementSummary(settlementId, walletId, {...row, ...patch}), idempotent: false};
  });
}
module.exports = {changeSettlementDeclaration};
