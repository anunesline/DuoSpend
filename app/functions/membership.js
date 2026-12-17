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
  // Shared savings goals of a wallet keep their own memberIds (the installed
  // app lists goals with memberIds array-contains). A member who leaves or is
  // removed is taken out of them in the same transaction; goals, movements,
  // progress and history are kept. Solo goals use walletId 'principal'
  // and are never matched. Stays well inside the 500-writes transaction limit.
  // Goals the leaving member is responsible for (createdByUserId, the field
  // the app, the backend and the rules use for edit/archive/withdraw) pass to
  // the wallet owner; the original author stays in originalCreatedByUserId and
  // in every movement's createdByUserId.
  const MAX_GOALS_PER_REMOVAL = 400;
  async function goalsToDetach(tx, walletId, memberId) {
    const snapshot = await tx.get(db.collection('savingsGoals').where('walletId', '==', walletId));
    const goals = snapshot.docs.filter((goal) => {
      const ids = goal.data().memberIds;
      return (Array.isArray(ids) && ids.map(String).includes(memberId))
        || String(goal.data().createdByUserId || '') === memberId;
    });
    if (goals.length > MAX_GOALS_PER_REMOVAL) throw new Error('goal_detach_limit_exceeded');
    return goals;
  }
  function detachGoals(tx, goals, memberId, now, {ownerId, voluntary}) {
    for (const goal of goals) {
      const data = goal.data();
      const ids = (Array.isArray(data.memberIds) ? data.memberIds.map(String) : []).filter((id) => id !== memberId);
      const change = {memberIds: ids, updatedAt: now};
      if (String(data.createdByUserId || '') === memberId) {
        if (!ownerId) throw new Error('wallet_owner_unknown');
        if (!ids.includes(ownerId)) ids.push(ownerId);
        Object.assign(change, {
          createdByUserId: ownerId,
          originalCreatedByUserId: data.originalCreatedByUserId || memberId,
          responsibilityTransferredFrom: memberId,
          responsibilityTransferredTo: ownerId,
          responsibilityTransferredAt: now,
          responsibilityTransferReason: voluntary ? 'member_left' : 'member_removed',
        });
      }
      tx.update(goal.ref, change);
    }
  }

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
      // Reads first (transaction rule), then writes.
      const staleGoals = await goalsToDetach(tx, normalizedWalletId, target);
      if (!members.includes(target)) {
        // Already removed (repeat call, or removed before this cleanup
        // existed): only finish detaching goals that still list the member.
        if (staleGoals.length > 0) detachGoals(tx, staleGoals, target, clock(), {ownerId: wallet.ownerId, voluntary});
        return {walletId: normalizedWalletId, idempotent: staleGoals.length === 0,
          removedMemberId: target, goalsDetached: staleGoals.length};
      }

      const nextMembers = members.filter((member) => member !== target);
      const now = clock();
      tx.update(reference, {memberIds: nextMembers, updatedAt: now});
      detachGoals(tx, staleGoals, target, now, {ownerId: wallet.ownerId, voluntary});
      const closedId = `household:${members.slice().sort().join('|')}`;
      tx.set(db.collection('households').doc(closedId), {id: closedId, walletId: normalizedWalletId, ownerId: wallet.ownerId, memberIds: members, status: 'closed', updatedAt: now}, {merge: true});
      if (nextMembers.length > 0) {
        const activeMembersId = `household:${nextMembers.slice().sort().join('|')}`;
        tx.set(db.collection('households').doc(activeMembersId), {id: activeMembersId, walletId: normalizedWalletId, ownerId: wallet.ownerId, memberIds: nextMembers, status: 'active', updatedAt: now}, {merge: true});
      }
      if (cardAccessService?.reconcileWalletInternal) {
        tx.set(checkpoint(normalizedWalletId), {generation, status: 'pending', updatedAt: now});
      }
      return {walletId: normalizedWalletId, idempotent: false, removedMemberId: target, goalsDetached: staleGoals.length};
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
