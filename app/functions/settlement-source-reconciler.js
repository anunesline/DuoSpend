'use strict';

const {amountToCents} = require('./financial-ledger');
const {assertOwnerFinancialWritesOpen} = require('./card-lifecycle');
const {settlementSourceToken} = require('./settlement-source');

const validId = value => typeof value === 'string' && value.length > 0 &&
  value.length <= 256 && value === value.trim() && !value.includes('/');

function transfersFor(transactions, settlements, walletId, members) {
  const balances = new Map();
  for (const snapshot of transactions) {
    const row = snapshot.data();
    if (row.walletId !== walletId || row.type !== 'expense' || row.isSettlement === true ||
        row.financialStatus === 'pending' || row.financialStatus === 'reversed' ||
        ['pending', 'rejected'].includes(row.confirmationStatus) ||
        !row.paidByMemberId || !row.memberShares || typeof row.memberShares !== 'object') continue;
    if (!members.includes(row.paidByMemberId)) throw new Error('settlement_source_member_changed');
    let allocated = 0;
    for (const [memberId, raw] of Object.entries(row.memberShares)) {
      if (!members.includes(memberId)) throw new Error('settlement_source_member_changed');
      const cents = amountToCents(raw, 'member_share');
      if (cents < 0) throw new Error('settlement_source_share_invalid');
      allocated += cents;
      balances.set(memberId, (balances.get(memberId) || 0) - cents);
    }
    if (allocated !== amountToCents(row.value, 'transaction_amount')) {
      throw new Error('settlement_source_share_total_invalid');
    }
    balances.set(row.paidByMemberId, (balances.get(row.paidByMemberId) || 0) + allocated);
  }
  for (const snapshot of settlements) {
    const row = snapshot.data();
    if (row.status !== 'settled') continue;
    if (!members.includes(row.fromMemberId) || !members.includes(row.toMemberId)) {
      throw new Error('settlement_source_member_changed');
    }
    const cents = row.amountCents ?? amountToCents(row.amount, 'settled_amount');
    if (!Number.isSafeInteger(cents) || cents < 0) throw new Error('settlement_source_settled_invalid');
    balances.set(row.fromMemberId, (balances.get(row.fromMemberId) || 0) + cents);
    balances.set(row.toMemberId, (balances.get(row.toMemberId) || 0) - cents);
  }
  const debtors = [...balances].filter(([, n]) => n < 0)
    .map(([id, n]) => [id, -n]).sort((a, b) => b[1] - a[1] || a[0].localeCompare(b[0]));
  const creditors = [...balances].filter(([, n]) => n > 0)
    .sort((a, b) => b[1] - a[1] || a[0].localeCompare(b[0]));
  const result = [];
  let d = 0, c = 0;
  while (d < debtors.length && c < creditors.length) {
    const cents = Math.min(debtors[d][1], creditors[c][1]);
    if (cents) result.push({fromMemberId: debtors[d][0], toMemberId: creditors[c][0],
      amountCents: cents});
    debtors[d][1] -= cents; creditors[c][1] -= cents;
    if (!debtors[d][1]) d++;
    if (!creditors[c][1]) c++;
  }
  return result;
}

async function reconcileSettlementSource(db, uid, walletId, kind, sourceKey) {
  if (!validId(uid) || !validId(walletId) || !validId(kind) ||
      typeof sourceKey !== 'string' || !sourceKey || sourceKey.length > 131072) {
    throw new Error('settlement_source_input_invalid');
  }
  const walletRef = db.collection('wallets').doc(walletId);
  const reconciliationId = `${walletId}:source:${settlementSourceToken(kind, sourceKey)}`;
  try {
    return await db.runTransaction(async tx => {
    const wallet = (await tx.get(walletRef)).data();
    const members = wallet?.memberIds;
    if (wallet?.type !== 'shared' || !Array.isArray(members) ||
        !members.includes(uid) || !members.includes(wallet.ownerId)) {
      throw new Error('settlement_source_access_denied');
    }
    const reconciliationRef = db.collection('settlementReconciliations').doc(reconciliationId);
    const reconciliation = (await tx.get(reconciliationRef)).data();
    if (!reconciliation) throw new Error('settlement_source_not_found');
    if (reconciliation.status === 'applied') {
      return {status: 'applied', reconciliationId,
        settlementIds: reconciliation.settlementIds || [], idempotent: true};
    }
    if (reconciliation.status === 'superseded') {
      return {status: 'pending', reconciliationId,
        supersededByReconciliationId: reconciliation.supersededByReconciliationId};
    }
    if (!reconciliation || reconciliation.walletId !== walletId ||
        reconciliation.graphRevision !== wallet.settlementGraphRevision ||
        wallet.pendingSettlementReconciliationId !== reconciliationId ||
        !['pending', 'failed'].includes(reconciliation.status) ||
        !validId(reconciliation.sourceId)) throw new Error('settlement_source_revision_conflict');
    const source = (await tx.get(walletRef.collection('settlementSources')
      .doc(reconciliation.sourceId))).data();
    if (!source || source.walletId !== walletId ||
        source.graphRevision !== reconciliation.graphRevision ||
        !Array.isArray(source.transactionPaths) || !source.transactionPaths.length ||
        source.transactionPaths.some(path => !path.startsWith(`${walletRef.path}/transactions/`))) {
      throw new Error('settlement_source_proof_invalid');
    }
    await Promise.all([...new Set(members)].map(member => assertOwnerFinancialWritesOpen(db, tx, member)));
    const [transactions, settlements] = await Promise.all([
      tx.get(walletRef.collection('transactions')),
      tx.get(walletRef.collection('settlements')),
    ]);
    const paths = new Set(transactions.docs.map(doc => doc.ref.path));
    if (source.transactionPaths.some(path => !paths.has(path))) throw new Error('settlement_source_missing');
    const transfers = transfersFor(transactions.docs, settlements.docs, walletId, members);
    const now = new Date().toISOString();
    const active = new Set();
    const settlementIds = [];
    for (const transfer of transfers) {
      const id = `${reconciliationId}:${transfer.fromMemberId}:${transfer.toMemberId}`;
      const ref = walletRef.collection('settlements').doc(id);
      active.add(id); settlementIds.push(id);
      tx.create(ref, {id, walletId, ...transfer, amount: transfer.amountCents / 100,
        status: 'pending', sourceRevision: reconciliation.sourceRevision,
        reconciliationId, createdAt: now});
    }
    for (const old of settlements.docs) {
      if (!['pending', 'awaiting_confirmation'].includes(old.data().status) || active.has(old.id)) continue;
      tx.update(old.ref, {status: 'superseded', supersededAt: now,
        supersededByReconciliationId: reconciliationId,
        supersededBySourceRevision: reconciliation.sourceRevision,
        supersessionReason: source.kind, supersededByUserId: uid});
      tx.create(walletRef.collection('settlementSupersessions').doc(`${reconciliationId}:${old.id}`), {
        settlementId: old.id, reconciliationId, sourceRevision: reconciliation.sourceRevision,
        reason: source.kind, actorUserId: uid, occurredAt: now,
        operationType: 'settlementSuperseded'});
    }
    const operationRef = db.collection('financialOperations')
      .doc(`${reconciliationId}:settlement-reconciliation`);
    tx.create(operationRef, {operationId: operationRef.id, operationType: 'settlementReconciliation',
      walletId, reconciliationId, sourceRevision: reconciliation.sourceRevision,
      settlementIds, actorUserId: uid, state: 'applied', version: 1,
      occurredAt: now, createdAt: now});
    tx.update(reconciliationRef, {status: 'applied', settlementIds,
      reconciliationOperationId: operationRef.id, appliedAt: now, updatedAt: now});
    tx.update(walletRef, {pendingSettlementReconciliationId: null,
      lastAppliedSettlementReconciliationId: reconciliationId});
    return {status: 'applied', reconciliationId, settlementIds, idempotent: false};
    });
  } catch (error) {
    if (!['settlement_source_access_denied', 'personal_financial_reset_in_progress',
      'settlement_source_not_found', 'settlement_source_revision_conflict'].includes(error?.message)) {
      await db.runTransaction(async tx => {
        const wallet = (await tx.get(walletRef)).data();
        const ref = db.collection('settlementReconciliations').doc(reconciliationId);
        const record = (await tx.get(ref)).data();
        if (wallet?.type !== 'shared' || !Array.isArray(wallet.memberIds) ||
            !wallet.memberIds.includes(uid) || !record ||
            wallet.pendingSettlementReconciliationId !== reconciliationId ||
            record?.graphRevision !== wallet.settlementGraphRevision ||
            !['pending', 'failed'].includes(record.status)) return;
        tx.update(ref, {status: 'failed', failureCode: String(error?.message ||
          'settlement_source_reconciliation_failed'),
        failureCount: Number(record.failureCount || 0) + 1,
        updatedAt: new Date().toISOString()});
      });
    }
    throw error;
  }
}

async function recoverSettlementSource(db, uid, walletId) {
  if (!validId(uid) || !validId(walletId)) throw new Error('settlement_source_input_invalid');
  const walletRef = db.collection('wallets').doc(walletId);
  const source = await db.runTransaction(async tx => {
    const wallet = (await tx.get(walletRef)).data();
    if (wallet?.type !== 'shared' || !Array.isArray(wallet.memberIds) ||
        !wallet.memberIds.includes(uid) || !wallet.memberIds.includes(wallet.ownerId)) {
      throw new Error('settlement_source_access_denied');
    }
    if (!wallet.pendingSettlementReconciliationId) return null;
    const reconciliation = (await tx.get(db.collection('settlementReconciliations')
      .doc(wallet.pendingSettlementReconciliationId))).data();
    if (!reconciliation || reconciliation.walletId !== walletId) {
      throw new Error('settlement_source_proof_invalid');
    }
    if (!reconciliation.sourceId && reconciliation.operationId &&
        reconciliation.graphRevision === wallet.settlementGraphRevision) {
      return {legacyReconciliationId: wallet.pendingSettlementReconciliationId};
    }
    if (!validId(reconciliation.sourceId)) throw new Error('settlement_source_proof_invalid');
    const proof = (await tx.get(walletRef.collection('settlementSources')
      .doc(reconciliation.sourceId))).data();
    if (!proof || proof.walletId !== walletId || proof.sourceId !== reconciliation.sourceId) {
      throw new Error('settlement_source_proof_invalid');
    }
    return {kind: proof.kind, sourceKey: proof.sourceKey};
  }, {readOnly: true});
  if (source?.legacyReconciliationId) {
    return {status: 'pending', reconciliationId: source.legacyReconciliationId,
      requiresLegacyReconciliation: true};
  }
  return source ? reconcileSettlementSource(db, uid, walletId, source.kind, source.sourceKey)
    : {status: 'notRequired', idempotent: true};
}

module.exports = {reconcileSettlementSource, recoverSettlementSource, transfersFor};
