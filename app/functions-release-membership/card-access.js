'use strict';

function createCardAccessService({db, auth, clock = () => new Date().toISOString()}) {
  if (!db || typeof db.runTransaction !== 'function') throw new Error('firestore_adapter_required');
  if (!auth || typeof auth.verifyIdToken !== 'function') throw new Error('admin_auth_adapter_required');

  const cardRef = (cardId) => db.collection('creditCards').doc(cardId);
  const accessRef = (uid, cardId) => db.collection('creditCardAccess').doc(uid).collection('cards').doc(cardId);
  const accessQuery = (cardId) => db.collectionGroup('cards').where('cardId', '==', cardId);

  async function requireAdmin(idToken) {
    const claims = await auth.verifyIdToken(idToken);
    if (claims.admin !== true) throw new Error('admin_authorization_required');
    return claims;
  }

  function isValidWallet(snapshot, owner) {
    if (!snapshot.exists) return false;
    const data = snapshot.data() || {};
    return data.type === 'shared' && data.ownerId === owner
      && Array.isArray(data.memberIds) && data.memberIds.includes(owner);
  }

  function desiredFor(cardId, card, walletSnapshot, now) {
    const desired = new Map();
    const owner = String(card.ownerMemberId || '').trim();
    if (!owner) return desired;
    desired.set(`${owner}/${cardId}`, {
      authorizedUid: owner, cardId, ownerMemberId: owner, householdWalletId: null,
      accessKind: 'owner', status: 'active', source: 'card_owner', updatedAt: now, revokedAt: null,
    });
    if (card.sharedWithHousehold === true && isValidWallet(walletSnapshot, owner)) {
      for (const uid of new Set(walletSnapshot.data().memberIds)) {
        if (!String(uid || '').trim() || uid === owner) continue;
        desired.set(`${uid}/${cardId}`, {
          authorizedUid: uid, cardId, ownerMemberId: owner, householdWalletId: walletSnapshot.id,
          accessKind: 'household', status: 'active', source: 'shared_wallet_membership',
          updatedAt: now, revokedAt: null,
        });
      }
    }
    return desired;
  }

  async function reconcileInternal(cardId, reconciledBy) {
    return db.runTransaction(async (tx) => {
      const normalizedCardId = String(cardId || '').trim();
      const cardSnapshot = await tx.get(cardRef(normalizedCardId));
      const existing = await tx.get(accessQuery(normalizedCardId));
      const existingByKey = new Map(existing.docs.map((snapshot) => {
        const data = snapshot.data() || {};
        return [`${data.authorizedUid}/${normalizedCardId}`, data];
      }));
      const now = clock();
      let walletSnapshot = {exists: false, id: null, data: () => ({})};
      let card = {};
      if (cardSnapshot.exists) {
        card = cardSnapshot.data() || {};
        if (card.householdWalletId) walletSnapshot = await tx.get(db.collection('wallets').doc(String(card.householdWalletId)));
      }
      const desired = desiredFor(normalizedCardId, card, walletSnapshot, now);
      for (const snapshot of existing.docs) {
        const data = snapshot.data() || {};
        if (!desired.has(`${data.authorizedUid}/${normalizedCardId}`)) {
          tx.set(snapshot.ref, {status: 'revoked', revokedAt: now, updatedAt: now}, {merge: true});
        }
      }
      for (const data of desired.values()) {
        const previous = existingByKey.get(`${data.authorizedUid}/${normalizedCardId}`);
        tx.set(accessRef(data.authorizedUid, normalizedCardId), {
          ...data, createdAt: previous?.createdAt || now, authorizationVersion: 1,
        }, {merge: true});
      }
      return {cardId: normalizedCardId, reconciledBy, desiredAccessCount: desired.size};
    });
  }

  async function reconcileWalletInternal({walletId, reconciledBy}) {
    const cards = await db.collection('creditCards').where('householdWalletId', '==', walletId).get();
    for (const card of cards.docs) await reconcileInternal(card.id, reconciledBy);
    return {walletId, cardsReconciled: cards.docs.length};
  }

  return {
    async setHouseholdSharing({cardId, householdWalletId, enabled, idToken}) {
      const claims = await auth.verifyIdToken(idToken);
      const uid = String(claims.uid || '').trim();
      if (!uid) throw new Error('authenticated_uid_required');
      const normalizedCardId = String(cardId || '').trim();
      if (!normalizedCardId) throw new Error('card_id_required');
      const normalizedWalletId = String(householdWalletId || '').trim();
      if (enabled && !normalizedWalletId) throw new Error('household_wallet_id_required');

      return db.runTransaction(async (tx) => {
        const cardReference = cardRef(normalizedCardId);
        const cardSnapshot = await tx.get(cardReference);
        if (!cardSnapshot.exists) throw new Error('card_not_found');
        const card = cardSnapshot.data() || {};
        if (card.ownerMemberId !== uid) throw new Error('card_owner_required');

        let walletSnapshot = {exists: false, id: null, data: () => ({})};
        if (enabled) {
          walletSnapshot = await tx.get(db.collection('wallets').doc(normalizedWalletId));
          if (!isValidWallet(walletSnapshot, uid)) throw new Error('household_wallet_invalid');
          if (card.householdWalletId && card.householdWalletId !== normalizedWalletId) {
            throw new Error('card_already_linked');
          }
        }

        const existing = await tx.get(accessQuery(normalizedCardId));
        const now = clock();
        const nextCard = {...card, sharedWithHousehold: enabled, householdWalletId: enabled ? normalizedWalletId : null};
        const desired = desiredFor(normalizedCardId, nextCard, walletSnapshot, now);
        tx.update(cardReference, {sharedWithHousehold: enabled, householdWalletId: enabled ? normalizedWalletId : null, updatedAt: now});

        for (const snapshot of existing.docs) {
          const data = snapshot.data() || {};
          if (!desired.has(`${data.authorizedUid}/${normalizedCardId}`)) {
            tx.set(snapshot.ref, {status: 'revoked', revokedAt: now, updatedAt: now}, {merge: true});
          }
        }
        for (const data of desired.values()) {
          const prior = existing.docs.find((snapshot) => snapshot.data()?.authorizedUid === data.authorizedUid)?.data();
          tx.set(accessRef(data.authorizedUid, normalizedCardId), {
            ...data, createdAt: prior?.createdAt || now, authorizationVersion: 1,
          }, {merge: true});
        }
        return {cardId: normalizedCardId, householdWalletId: enabled ? normalizedWalletId : null, enabled, desiredAccessCount: desired.size};
      });
    },

    async reconcile({cardId, idToken}) {
      const claims = await requireAdmin(idToken);
      const normalizedCardId = String(cardId || '').trim();
      if (!normalizedCardId) throw new Error('card_id_required');

      return db.runTransaction(async (tx) => {
        const cardSnapshot = await tx.get(cardRef(normalizedCardId));
        const existing = await tx.get(accessQuery(normalizedCardId));
        const existingByKey = new Map(existing.docs.map((snapshot) => {
          const data = snapshot.data() || {};
          return [`${data.authorizedUid}/${normalizedCardId}`, data];
        }));
        const now = clock();
        const desired = new Map();

        if (cardSnapshot.exists) {
          const card = cardSnapshot.data() || {};
          const owner = String(card.ownerMemberId || '').trim();
          if (owner) {
            desired.set(`${owner}/${normalizedCardId}`, {
              authorizedUid: owner, cardId: normalizedCardId, ownerMemberId: owner,
              householdWalletId: null, accessKind: 'owner', status: 'active',
              source: 'card_owner', updatedAt: now, revokedAt: null,
            });
          }

          if (owner && card.sharedWithHousehold === true && card.householdWalletId) {
            const wallet = await tx.get(db.collection('wallets').doc(String(card.householdWalletId)));
            if (isValidWallet(wallet, owner)) {
              for (const uid of new Set(wallet.data().memberIds)) {
                if (!String(uid || '').trim() || uid === owner) continue;
                desired.set(`${uid}/${normalizedCardId}`, {
                  authorizedUid: uid, cardId: normalizedCardId, ownerMemberId: owner,
                  householdWalletId: wallet.id, accessKind: 'household', status: 'active',
                  source: 'shared_wallet_membership', updatedAt: now, revokedAt: null,
                });
              }
            }
          }
        }

        for (const snapshot of existing.docs) {
          const data = snapshot.data() || {};
          if (!desired.has(`${data.authorizedUid}/${normalizedCardId}`)) {
            tx.set(snapshot.ref, {status: 'revoked', revokedAt: now, updatedAt: now}, {merge: true});
          }
        }
        for (const data of desired.values()) {
          const previous = existingByKey.get(`${data.authorizedUid}/${normalizedCardId}`);
          tx.set(accessRef(data.authorizedUid, normalizedCardId), {
            ...data, createdAt: previous?.createdAt || now, authorizationVersion: 1,
          }, {merge: true});
        }
        return {cardId: normalizedCardId, reconciledBy: claims.uid, desiredAccessCount: desired.size, existingAccessCount: existing.docs.length};
      });
    },

    reconcileWalletInternal,
  };
}

module.exports = {createCardAccessService};
