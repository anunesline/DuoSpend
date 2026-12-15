'use strict';

const {assertOwnerFinancialWritesOpen} = require('./card-lifecycle');

async function bootstrapUserAccount(db, claims) {
  const {uid} = claims;
  const profile = db.collection('users').doc(uid);
  const principal = profile.collection('wallets').doc('principal');
  return db.runTransaction(async tx => {
    const [user, wallet] = await tx.getAll(profile, principal);
    if (user.exists && wallet.exists) return {ready: true};
    let createPrincipal = !wallet.exists;
    if (createPrincipal) {
      const modern = await tx.get(db.collection('wallets')
        .where('ownerId', '==', uid).where('type', '==', 'individual').limit(1));
      createPrincipal = modern.empty;
    }
    if (createPrincipal) {
      const history = await tx.get(profile.collection('transactions').limit(1));
      if (!history.empty) throw new Error('principal_history_requires_review');
    }
    if (!user.exists || createPrincipal) await assertOwnerFinancialWritesOpen(db, tx, uid);
    const now = new Date().toISOString();
    if (!user.exists) {
      tx.create(profile, {
        uid, name: claims.name || '', email: claims.email || '',
        photoUrl: claims.picture || '', createdAt: now,
      });
    }
    if (createPrincipal) {
      tx.create(principal, {
        id: 'principal', name: 'Carteira Principal', balance: 0, accountKind: 'other',
        bank: '', holder: '', pix: '', isArchived: false, type: 'individual',
        ownerId: uid, memberIds: [uid], divideExpensesEnabled: true,
        createdAt: now, updatedAt: now,
      });
    }
    return {ready: true};
  });
}

module.exports = {bootstrapUserAccount};
