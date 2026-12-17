'use strict';

const validId = id => typeof id === 'string' && id.length > 0 && id.length <= 256 &&
  id.trim() === id && !id.includes('/') && id !== '.' && id !== '..';
const deny = () => { throw new Error('resource_unavailable'); };
const fields = (data, allowed) => Object.fromEntries(allowed
  .filter(key => Object.hasOwn(data, key)).map(key => [key, data[key]]));
const cardFields = ['ownerMemberId', 'walletId', 'name', 'lastFourDigits', 'creditLimit',
  'usedLimit', 'closingDay', 'dueDay', 'modality', 'supportedModalities',
  'sharedWithHousehold', 'balanceAmount', 'isActive'];
const sharedCardFields = ['ownerMemberId', 'name', 'lastFourDigits', 'closingDay', 'dueDay',
  'modality', 'supportedModalities', 'sharedWithHousehold', 'isActive'];
const invoiceFields = ['cardId', 'ownerMemberId', 'referenceYear', 'referenceMonth', 'closingDate',
  'dueDate', 'total', 'initialBalance', 'obligationAmountCents', 'paymentsAppliedCents',
  'residualAmountCents', 'creditAmountCents', 'invoiceRevision', 'status', 'paidAt',
  'paymentWalletId', 'createdAt', 'updatedAt'];
const goalFields = ['name', 'targetAmount', 'savedAmount', 'category', 'deadline',
  'createdByUserId', 'status', 'createdAt', 'updatedAt'];
function settlementSummary(id, walletId, data) {
  return {id, walletId, ...fields(data, ['fromMemberId', 'toMemberId',
    'amount', 'status', 'createdAt', 'settledAt', 'paymentDeclaredAt',
    'paymentDeclaredByMemberId', 'receiptConfirmedAt', 'receiptConfirmedByMemberId',
    'declarationRevision'])};
}

function createPrivateReads(db) {
  const cards = db.collection('creditCards');
  const projections = uid => db.collection('creditCardAccess').doc(uid).collection('cards');
  const walletRef = id => db.collection('wallets').doc(id);
  function member(wallet, uid) {
    return wallet?.type === 'shared' && Array.isArray(wallet.memberIds) &&
      wallet.memberIds.includes(uid) && wallet.memberIds.includes(wallet.ownerId);
  }
  function authorized(card, id, access, wallet, walletId, uid) {
    return member(wallet, uid) && card?.sharedWithHousehold === true &&
      card.householdWalletId === walletId && wallet.ownerId === card.ownerMemberId &&
      access?.status === 'active' && access.accessKind === 'household' &&
      access.authorizedUid === uid && access.cardId === id &&
      access.ownerMemberId === card.ownerMemberId && access.householdWalletId === walletId;
  }
  const packCard = (id, data, shared = false) =>
    ({id, ...fields(data, shared ? sharedCardFields : cardFields)});
  const read = work => db.runTransaction(work, {readOnly: true});
  return {
    listSavingsGoals(uid, {walletId, after} = {}) {
      if (!validId(walletId) || (after != null && !validId(after))) deny();
      return read(async tx => {
        // `principal` is not globally unique. Resolve it under the caller
        // and require persisted goal authorship in Solo.
        const ref = walletId === 'principal'
          ? db.collection('users').doc(uid).collection('wallets').doc('principal')
          : walletRef(walletId);
        const wallet = (await tx.get(ref)).data();
        // Same legacy exception as moveSavingsGoalMoney: both fields absent
        // under the caller's exact principal path, never conflicting values.
        const legacy = walletId === 'principal' && wallet && !wallet.ownerId && !wallet.type;
        const solo = legacy || (wallet?.type === 'individual' && wallet.ownerId === uid);
        if (!solo && (walletId === 'principal' || !member(wallet, uid))) deny();
        const goals = db.collection('savingsGoals');
        let query = goals.where('walletId', '==', walletId)
          .where('memberIds', 'array-contains', uid);
        if (solo) query = query.where('createdByUserId', '==', uid);
        query = query.orderBy('__name__');
        if (after != null) query = query.startAfter(goals.doc(after));
        const pageSize = 50;
        const {docs} = await tx.get(query.limit(pageSize + 1));
        const page = docs.slice(0, pageSize);
        return {
          nextCursor: docs.length > pageSize ? page.at(-1).id : null,
          goals: page.flatMap(doc => {
            const data = doc.data();
            if ((data.id != null && data.id !== doc.id) || !validId(data.createdByUserId)) return [];
            return [{...fields(data, goalFields), id: doc.id, walletId,
              memberIds: solo ? [uid] : [...new Set(data.memberIds.filter(id =>
                validId(id) && wallet.memberIds.includes(id)))],
            }];
          }),
        };
      });
    },
    listSettlements(uid, {walletId, after} = {}) {
      if (!validId(walletId) || (after != null && !validId(after))) deny();
      return read(async tx => {
        const wallet = walletRef(walletId);
        if (!member((await tx.get(wallet)).data(), uid)) deny();
        const pageSize = 40;
        const rows = wallet.collection('settlements');
        const query = key => {
          const ordered = rows.where(key, '==', uid).orderBy('__name__');
          return (after == null ? ordered : ordered.startAfter(rows.doc(after))).limit(pageSize + 1);
        };
        const outgoing = await tx.get(query('fromMemberId'));
        const incoming = await tx.get(query('toMemberId'));
        const unique = new Map([...outgoing.docs, ...incoming.docs].map(doc => [doc.id, doc]));
        const sorted = [...unique.values()].sort((a, b) =>
          Buffer.compare(Buffer.from(a.id), Buffer.from(b.id)));
        const page = sorted.slice(0, pageSize);
        return {
          nextCursor: sorted.length > pageSize ? page.at(-1).id : null,
          settlements: page.flatMap(doc => {
            const data = doc.data();
            if ((data.walletId != null && data.walletId !== walletId) ||
                (data.id != null && data.id !== doc.id) ||
                !validId(data.fromMemberId) || !validId(data.toMemberId) ||
                data.fromMemberId === data.toMemberId ||
                !['pending', 'awaiting_confirmation', 'settled', 'superseded'].includes(data.status) ||
                typeof data.amount !== 'number' || !Number.isFinite(data.amount) || data.amount < 0) return [];
            return [settlementSummary(doc.id, walletId, data)];
          }),
        };
      });
    },
    listCards(uid, {walletId} = {}) {
      if (walletId != null && !validId(walletId)) deny();
      return read(async tx => {
        const owned = await tx.get(cards.where('ownerMemberId', '==', uid));
        const result = new Map(owned.docs.map(doc => [doc.id, packCard(doc.id, doc.data())]));
        if (walletId != null) {
          const wallet = (await tx.get(walletRef(walletId))).data();
          if (!member(wallet, uid)) deny();
          const access = await tx.get(projections(uid).where('householdWalletId', '==', walletId));
          const shared = access.docs.filter(doc => doc.data().status === 'active' && !result.has(doc.id));
          if (shared.length) {
            const snapshots = await tx.getAll(...shared.map(doc => cards.doc(doc.id)));
            for (let i = 0; i < snapshots.length; i++) {
              const doc = snapshots[i];
              const data = doc.data();
              if (authorized(data, doc.id, shared[i].data(), wallet, walletId, uid)) {
                result.set(doc.id, packCard(doc.id, data, true));
              }
            }
          }
        }
        return {cards: [...result.values()]};
      });
    },
    getCard(uid, {cardId, walletId} = {}) {
      if (!validId(cardId) || (walletId != null && !validId(walletId))) deny();
      return read(async tx => {
        const data = (await tx.get(cards.doc(cardId))).data();
        if (data?.ownerMemberId === uid) return {card: packCard(cardId, data)};
        if (data && walletId != null) {
          const [wallet, access] = await tx.getAll(walletRef(walletId), projections(uid).doc(cardId));
          if (authorized(data, cardId, access.data(), wallet.data(), walletId, uid)) {
            return {card: packCard(cardId, data, true)};
          }
        }
        return {card: null};
      });
    },
    listInvoices(uid, {cardId} = {}) {
      if (!validId(cardId)) deny();
      return read(async tx => {
        const card = cards.doc(cardId);
        if ((await tx.get(card)).data()?.ownerMemberId !== uid) deny();
        const snapshots = await tx.get(card.collection('invoices'));
        return {invoices: snapshots.docs.flatMap(doc => {
          const data = doc.data();
          if ((data.cardId != null && data.cardId !== cardId) ||
              (data.ownerMemberId != null && data.ownerMemberId !== uid)) return [];
          return [{...fields(data, invoiceFields), id: doc.id, cardId, ownerMemberId: uid}];
        })};
      });
    },
    listSharedInvoiceSummaries(uid, {cardId} = {}) {
      if (!validId(cardId)) deny();
      return read(async tx => {
        const card = cards.doc(cardId);
        const data = (await tx.get(card)).data();
        if (!data || data.ownerMemberId === uid ||
            !validId(data.householdWalletId)) deny();
        const walletId = data.householdWalletId;
        const [wallet, access] = await tx.getAll(
          walletRef(walletId), projections(uid).doc(cardId));
        if (!authorized(data, cardId, access.data(), wallet.data(), walletId, uid)) deny();
        const invoices = await tx.get(card.collection('invoices'));
        return {summaries: invoices.docs.flatMap(doc => {
          const invoice = doc.data();
          if ((invoice.cardId != null && invoice.cardId !== cardId) ||
              (invoice.ownerMemberId != null && invoice.ownerMemberId !== data.ownerMemberId)) return [];
          if (typeof invoice.total !== 'number' || !Number.isFinite(invoice.total) ||
              typeof invoice.dueDate !== 'string' || Number.isNaN(Date.parse(invoice.dueDate)) ||
              typeof invoice.status !== 'string' || !invoice.status.trim()) deny();
          return [{total: invoice.total, dueDate: invoice.dueDate, status: invoice.status}];
        })};
      });
    },
    profiles(uid, {walletId, householdId, memberIds} = {}) {
      if ((walletId == null) === (householdId == null) || !validId(walletId ?? householdId) ||
          !Array.isArray(memberIds) || memberIds.length > 50 ||
          !memberIds.every(validId)) deny();
      return read(async tx => {
        let scopeWalletId = walletId;
        if (householdId != null) {
          const household = (await tx.get(db.collection('households').doc(householdId))).data();
          if (household?.status !== 'active' || !validId(household.walletId) ||
              !Array.isArray(household.memberIds) || !household.memberIds.includes(uid) ||
              !memberIds.every(id => household.memberIds.includes(id))) deny();
          scopeWalletId = household.walletId;
        }
        const wallet = (await tx.get(walletRef(scopeWalletId))).data();
        if (!member(wallet, uid) || !memberIds.every(id => member(wallet, id))) deny();
        const unique = [...new Set(memberIds)];
        if (!unique.length) return {profiles: []};
        // Legacy wallet creation alone is not consent from its listed members.
        // Only the authenticated invite acceptance path records these grants.
        const required = new Set([uid, ...unique].filter(id => id !== wallet.ownerId));
        if (required.size) {
          const invites = await tx.get(db.collection('partnerInvites').where('walletId', '==', scopeWalletId));
          for (const doc of invites.docs) {
            const invite = doc.data();
            if (invite.status === 'accepted' && invite.inviterUserId === wallet.ownerId &&
                typeof invite.acceptedAt === 'string' && invite.acceptedAt) {
              required.delete(invite.invitedUserId);
            }
          }
          if (required.size) deny();
        }
        const snapshots = await tx.getAll(...unique.map(id => db.collection('users').doc(id)));
        return {profiles: snapshots.flatMap(doc => {
          const data = doc.data();
          const text = value => typeof value === 'string' && value.trim() ? value.trim() : null;
          const displayName = text(data?.displayName) ?? text(data?.name);
          const photoUrl = text(data?.photoUrl);
          return displayName || photoUrl
            ? [{userId: doc.id, displayName, ...(photoUrl ? {photoUrl} : {})}] : [];
        })};
      });
    },
  };
}

module.exports = {createPrivateReads, settlementSummary};
