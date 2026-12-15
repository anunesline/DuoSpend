'use strict';

const {randomUUID} = require('node:crypto');

function createMembershipService({db, auth, cardAccessService = null, clock = () => new Date().toISOString()}) {
  if (!db || typeof db.runTransaction !== 'function') throw new Error('firestore_adapter_required');
  if (!auth || typeof auth.verifyIdToken !== 'function') throw new Error('admin_auth_adapter_required');

  async function claimsFor(idToken) {
    const claims = await auth.verifyIdToken(idToken);
    const uid = String(claims.uid || '').trim();
    if (!uid) throw new Error('authenticated_uid_required');
    return {...claims, uid};
  }

  const checkpoint = walletId => db.collection('cardAccessReconciliations').doc(walletId);

  async function reconcilePending(walletId, uid) {
    const ref = checkpoint(walletId);
    const state = (await ref.get()).data();
    if (!state || state.status === 'applied') return {idempotent: true};
    const command = {walletId, reconciledBy: uid};
    const finish = (status) => db.runTransaction(async tx => {
      const current = (await tx.get(ref)).data();
      if (current?.generation === state.generation && current.status !== 'applied') {
        tx.update(ref, {status, updatedAt: clock()});
      }
    });
    let result;
    try {
      try {
        result = await cardAccessService.reconcileWalletInternal(command);
      } catch (error) {
        if (![4, 10, 14, 'deadline-exceeded', 'aborted', 'unavailable'].includes(error?.code)) throw error;
        result = await cardAccessService.reconcileWalletInternal(command);
      }
    } catch (error) {
      await finish('failed');
      throw error;
    }
    await finish('applied');
    return result;
  }

  async function changeMembership({walletId, targetMemberId, idToken, voluntary}) {
    const claims = await claimsFor(idToken);
    const normalizedWalletId = String(walletId || '').trim();
    if (!normalizedWalletId) throw new Error('wallet_id_required');
    const generation = randomUUID();

    const result = await db.runTransaction(async (tx) => {
      const reference = db.collection('wallets').doc(normalizedWalletId);
      const snapshot = await tx.get(reference);
      if (!snapshot.exists) throw new Error('wallet_not_found');
      const wallet = snapshot.data() || {};
      const members = Array.isArray(wallet.memberIds) ? [...new Set(wallet.memberIds.map(String))] : [];
      if (wallet.type !== 'shared' || !members.includes(claims.uid)) throw new Error('shared_membership_required');

      const target = voluntary ? claims.uid : String(targetMemberId || '').trim();
      if (!target) throw new Error('target_member_required');
      if (target === wallet.ownerId) throw new Error('owner_cannot_be_removed');
      if (!voluntary && wallet.ownerId !== claims.uid) throw new Error('wallet_owner_required');
      if (!members.includes(target)) return {walletId: normalizedWalletId, idempotent: true, removedMemberId: target};

      const nextMembers = members.filter((member) => member !== target);
      const now = clock();
      tx.update(reference, {memberIds: nextMembers, updatedAt: now});
      const closedId = `household:${members.slice().sort().join('|')}`;
      tx.set(db.collection('households').doc(closedId), {id: closedId, walletId: normalizedWalletId, ownerId: wallet.ownerId, memberIds: members, status: 'closed', updatedAt: now}, {merge: true});
      if (nextMembers.length > 0) {
        const activeMembersId = `household:${nextMembers.slice().sort().join('|')}`;
        tx.set(db.collection('households').doc(activeMembersId), {id: activeMembersId, walletId: normalizedWalletId, ownerId: wallet.ownerId, memberIds: nextMembers, status: 'active', updatedAt: now}, {merge: true});
      }
      if (cardAccessService?.reconcileWalletInternal) {
        tx.set(checkpoint(normalizedWalletId), {generation, status: 'pending', updatedAt: now});
      }
      return {walletId: normalizedWalletId, idempotent: false, removedMemberId: target};
    });

    if (cardAccessService?.reconcileWalletInternal) {
      result.cardAccess = await reconcilePending(normalizedWalletId, claims.uid);
    }
    return result;
  }

  return {
    async recoverCardAccess({walletId, idToken}) {
      const {uid} = await claimsFor(idToken);
      const id = String(walletId || '').trim();
      if (!id || id.includes('/') || !cardAccessService?.reconcileWalletInternal) {
        throw new Error('wallet_id_required');
      }
      const wallet = (await db.collection('wallets').doc(id).get()).data();
      if (wallet?.type !== 'shared' || wallet.ownerId !== uid ||
          !Array.isArray(wallet.memberIds) || !wallet.memberIds.includes(uid)) {
        throw new Error('wallet_owner_required');
      }
      return reconcilePending(id, uid);
    },
    async leave({walletId, idToken}) {
      return changeMembership({walletId, idToken, voluntary: true});
    },
    async removeMember({walletId, memberId, idToken}) {
      return changeMembership({walletId, targetMemberId: memberId, idToken, voluntary: false});
    },
  };
}

module.exports = {createMembershipService};
