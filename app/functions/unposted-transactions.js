'use strict';

const {isDeepStrictEqual} = require('node:util');
const {assertOwnerFinancialWritesOpen} = require('./card-lifecycle');
const {stageSettlementSource, contributesToSettlement} = require('./settlement-source');

const allowed = new Set(`id description value type date dueDate createdAt walletId
  createdByUserId consumerId paidByMemberId plannedPayerMemberId purchaseFor splitType
  memberShares confirmationStatus confirmationRequestedAt confirmationResolvedAt
  confirmationRespondedByMemberId isSettlement settlementId isRecurring recurringId
  recurringFrequency recurringStartDate recurringEndDate recurringNeverEnds paymentMethod
  isInstallment installmentCount installmentNumber installmentGroupId paymentSourceId
  financialStatus financialSettledAt financialReversedAt financialRevision
  financialLedgerVersion financialAmendedAt financialAmendedByUserId category subcategory
  notes items cardUsedByMemberId responsibilityStatus responsibilityDefinedByMemberId
  responsibilityDefinedAt`.split(/\s+/));
const id = value => typeof value === 'string' && value.length > 0 && value.length <= 256 && value === value.trim() && !value.includes('/') && value !== '.' && value !== '..';
const methodsWithoutCard = new Set(['cash', 'pix', 'debitCard', 'boleto', 'carne', 'other']);

async function createUnpostedTransactions(db, uid, data) {
  const {sharedWalletId = null, transactions} = data || {};
  if (!id(uid) || (sharedWalletId !== null && !id(sharedWalletId)) ||
      !Array.isArray(transactions) || !transactions.length || transactions.length > 400) {
    throw new Error('unposted_transactions_input_invalid');
  }
  const rows = transactions.map(row => {
    if (!row || !id(row.id) || !id(row.walletId) || Object.keys(row).some(key => !allowed.has(key)) ||
        !['pending', 'settled'].includes(row.financialStatus) || !['income', 'expense'].includes(row.type) ||
        !Number.isFinite(row.value) || row.value <= 0 || !Number.isFinite(Date.parse(row.date)) ||
        (row.createdByUserId != null && row.createdByUserId !== uid) ||
        (row.paymentMethod != null && !methodsWithoutCard.has(row.paymentMethod)) ||
        row.cardUsedByMemberId || row.responsibilityDefinedByMemberId ||
        row.isSettlement || row.settlementId || row.financialReversedAt || row.financialAmendedAt ||
        row.financialAmendedByUserId || (row.financialRevision ?? 0) !== 0 || (row.financialLedgerVersion ?? 0) !== 0 ||
        (row.financialStatus === 'settled' && row.paymentSourceId)) {
      throw new Error('unposted_transaction_invalid');
    }
    return {...row, createdByUserId: uid};
  });
  if (new Set(rows.map(row => row.id)).size !== rows.length) throw new Error('unposted_duplicate_transaction');

  const user = db.collection('users').doc(uid);
  const wallets = db.collection('wallets');
  const walletRef = key => key === 'principal' ? user.collection('wallets').doc(key) : wallets.doc(key);
  const shared = sharedWalletId === null ? null : wallets.doc(sharedWalletId);
  const collection = (shared || user).collection('transactions');
  return db.runTransaction(async tx => {
    const wallet = shared ? (await tx.get(shared)).data() : null;
    const members = shared && Array.isArray(wallet?.memberIds) ? [...new Set(wallet.memberIds)] : [uid];
    if (shared && (wallet?.type !== 'shared' || !members.includes(uid) || !members.includes(wallet.ownerId) || members.length > 100)) {
      throw new Error('unposted_wallet_access_denied');
    }
    await Promise.all(members.map(member => assertOwnerFinancialWritesOpen(db, tx, member)));
    const personalKeys = new Set();
    for (const row of rows) {
      if ((shared && row.walletId !== sharedWalletId) ||
          [row.paidByMemberId, row.plannedPayerMemberId, row.confirmationRespondedByMemberId]
            .some(member => member != null && !members.includes(member)) ||
          (row.memberShares != null && (typeof row.memberShares !== 'object' || Array.isArray(row.memberShares) ||
            Object.entries(row.memberShares).some(([member, amount]) => !members.includes(member) || !Number.isFinite(amount) || amount < 0)))) {
        throw new Error('unposted_wallet_access_denied');
      }
      if (!shared) personalKeys.add(row.walletId);
      if (row.paymentSourceId != null) personalKeys.add(row.paymentSourceId);
    }
    for (const key of personalKeys) {
      if (!id(key)) throw new Error('unposted_wallet_access_denied');
      const source = (await tx.get(walletRef(key))).data();
      if (!source || (source.ownerId || (key === 'principal' ? uid : null)) !== uid ||
          (source.type || (key === 'principal' ? 'individual' : null)) !== 'individual') {
        throw new Error('unposted_wallet_access_denied');
      }
    }
    const refs = rows.map(row => collection.doc(row.id));
    const existing = await tx.getAll(...refs);
    const freshContributors = [];
    for (const [i, snapshot] of existing.entries()) {
      if (!snapshot.exists) {
        tx.create(refs[i], rows[i]);
        if (shared && contributesToSettlement(rows[i])) freshContributors.push(refs[i]);
      }
      else if (!isDeepStrictEqual(snapshot.data(), rows[i])) throw new Error('unposted_transaction_conflict');
    }
    const reconciliationId = freshContributors.length
      ? await stageSettlementSource(db, tx, {walletRef: shared, wallet,
        transactionRefs: freshContributors, kind: 'unposted-creation',
        sourceId: refs.map(ref => ref.id).sort().join(':'), uid,
        now: new Date().toISOString()}) : null;
    return {count: rows.length, reconciliationStatus: reconciliationId ? 'pending' : 'notRequired',
      reconciliationId};
  });
}

module.exports = {createUnpostedTransactions};
