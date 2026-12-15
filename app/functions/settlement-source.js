'use strict';

const {createHash} = require('node:crypto');

const validId = value => typeof value === 'string' && value.length > 0 &&
  value.length <= 256 && value === value.trim() && !value.includes('/');

function contributesToSettlement(row) {
  return row?.type === 'expense' && row.isSettlement !== true &&
    row.financialStatus !== 'pending' && row.financialStatus !== 'reversed' &&
    validId(row.paidByMemberId) && row.memberShares &&
    typeof row.memberShares === 'object' && !Array.isArray(row.memberShares) &&
    Object.keys(row.memberShares).length > 0 &&
    !['pending', 'rejected'].includes(row.confirmationStatus);
}

const settlementSourceToken = (kind, sourceId) => createHash('sha256')
  .update(JSON.stringify([kind, sourceId])).digest('hex');

function advanceSettlementGraph(db, tx, walletRef, wallet, reconciliationId, now) {
  if (wallet?.type !== 'shared' || !validId(walletRef?.id) || !validId(reconciliationId)) {
    throw new Error('settlement_graph_invalid');
  }
  const previous = wallet.settlementGraphRevision ?? 0;
  if (!Number.isSafeInteger(previous) || previous < 0 || previous >= Number.MAX_SAFE_INTEGER) {
    throw new Error('settlement_source_revision_invalid');
  }
  if (wallet.pendingSettlementReconciliationId &&
      wallet.pendingSettlementReconciliationId !== reconciliationId) {
    tx.update(db.collection('settlementReconciliations')
      .doc(wallet.pendingSettlementReconciliationId), {
        status: 'superseded', supersededByReconciliationId: reconciliationId, updatedAt: now});
  }
  const revision = previous + 1;
  tx.update(walletRef, {settlementGraphRevision: revision,
    pendingSettlementReconciliationId: reconciliationId});
  return revision;
}

// Called inside the transaction that persists the source financial event.
// The wallet revision serializes independent writers of the same settlement graph.
function stageSettlementSource(db, tx, {walletRef, wallet, transactionRefs, kind, sourceId, uid, now}) {
  if (wallet?.type !== 'shared' || !validId(walletRef?.id) || !validId(kind) ||
      typeof sourceId !== 'string' || !sourceId || !validId(uid) || !Array.isArray(transactionRefs) ||
      !transactionRefs.length || transactionRefs.some(ref =>
        !ref?.path?.startsWith(`${walletRef.path}/transactions/`))) {
    throw new Error('settlement_source_invalid');
  }
  const token = settlementSourceToken(kind, sourceId);
  const reconciliationId = `${walletRef.id}:source:${token}`;
  const reconciliationRef = db.collection('settlementReconciliations').doc(reconciliationId);
  const sourceRef = walletRef.collection('settlementSources').doc(token);
  const revision = advanceSettlementGraph(db, tx, walletRef, wallet, reconciliationId, now);
  const source = {sourceId: token, kind, sourceKey: sourceId, walletId: walletRef.id,
    graphRevision: revision, transactionPaths: transactionRefs.map(ref => ref.path),
    actorUserId: uid, createdAt: now};
  tx.create(sourceRef, source);
  tx.create(reconciliationRef, {reconciliationId, walletId: walletRef.id,
    sourceId: token, sourceKind: kind, sourceRevision: `${kind}:${sourceId}:${revision}`,
    graphRevision: revision, transactionPaths: source.transactionPaths,
    status: 'pending', createdAt: now, updatedAt: now});
  return reconciliationId;
}

module.exports = {stageSettlementSource, contributesToSettlement, settlementSourceToken,
  advanceSettlementGraph};
