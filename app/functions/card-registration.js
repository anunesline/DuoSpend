'use strict';

const {assertOwnerFinancialWritesOpen} = require('./card-lifecycle');

async function registerCard(db, {uid, data}) {
  const name = typeof data?.name === 'string' ? data.name.trim() : '';
  const walletId = data?.walletId ?? null;
  const digits = data?.lastFourDigits ?? null;
  const modality = data?.modality;
  const shared = data?.sharedWithHousehold === true;
  const {creditLimit = null, balanceAmount = null, closingDay = null, dueDay = null} = data || {};
  const day = value => Number.isInteger(value) && value >= 1 && value <= 31;
  if (!uid || !name || (walletId !== null && (typeof walletId !== 'string' || !walletId || walletId.includes('/'))) ||
      (digits !== null && (typeof digits !== 'string' || !/^\d{4}$/.test(digits))) ||
      !['credit', 'balance'].includes(modality)) {
    throw new Error('card_registration_input_invalid');
  }
  if (modality === 'credit' ? (!Number.isFinite(creditLimit) || creditLimit <= 0 || !day(closingDay) || !day(dueDay)) :
    (creditLimit !== null || closingDay !== null || dueDay !== null || !Number.isFinite(balanceAmount) || balanceAmount < 0)) {
    throw new Error('card_registration_financial_data_invalid');
  }
  const ref = db.collection('creditCards').doc();
  const card = {id: ref.id, ownerMemberId: uid, walletId, name, lastFourDigits: digits, modality,
    supportedModalities: [], creditLimit, closingDay, dueDay,
    balanceAmount: modality === 'balance' ? balanceAmount : null,
    sharedWithHousehold: shared, isActive: true, usedLimit: 0};
  return db.runTransaction(async tx => {
    await assertOwnerFinancialWritesOpen(db, tx, uid);
    if (walletId !== null) {
      const walletRef = walletId === 'principal' ? db.doc(`users/${uid}/wallets/principal`) : db.doc(`wallets/${walletId}`);
      const wallet = (await tx.get(walletRef)).data();
      const legacy = walletId === 'principal' && wallet && !wallet.ownerId && !wallet.type;
      if (!wallet || (!legacy && (wallet.ownerId !== uid || wallet.type !== 'individual'))) {
        throw new Error('card_registration_wallet_access_denied');
      }
    }
    if (shared) {
      const wallets = await tx.get(db.collection('wallets').where('type', '==', 'shared')
        .where('memberIds', 'array-contains', uid));
      if (!wallets.docs.some(snapshot => snapshot.data().memberIds.some(member => member !== uid))) {
        throw new Error('card_registration_household_required');
      }
    }
    tx.create(ref, card);
    // Registration is authoritative, but does not certify a complete writer inventory.
    tx.create(db.collection('cardLifecycle').doc(ref.id), {
      cardId: ref.id, ownerMemberId: uid, origin: 'backendRegistration',
      state: 'active', historyCompleteness: 'unverified', createdAt: new Date().toISOString(),
    });
    return {card};
  });
}

module.exports = {registerCard};
