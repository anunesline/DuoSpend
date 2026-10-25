import test, { after, before } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { assertFails, assertSucceeds, initializeTestEnvironment } from '@firebase/rules-unit-testing';
import { collection, doc, getDoc, getDocs, query, setDoc, updateDoc, where } from 'firebase/firestore';

const here = path.dirname(fileURLToPath(import.meta.url));
const root = path.resolve(here, '..', '..');
const rules = fs.readFileSync(path.join(root, 'firestore.rules.test'), 'utf8');
let env;

before(async () => {
  env = await initializeTestEnvironment({
    projectId: 'demo-orbit-security',
    firestore: { rules, host: '127.0.0.1', port: 8080 },
  });
});
after(async () => {
  if (env) await env.cleanup();
});

test('unauthenticated users cannot read private user data', async () => {
  await assertFails(getDoc(doc(env.unauthenticatedContext().firestore(), 'users/a')));
});

test('user A can access only user A private data', async () => {
  const a = env.authenticatedContext('a').firestore();
  const b = env.authenticatedContext('b').firestore();
  await assertSucceeds(setDoc(doc(a, 'users/a'), { displayName: 'A' }));
  await assertSucceeds(getDoc(doc(a, 'users/a')));
  await assertFails(getDoc(doc(b, 'users/a')));
  await assertFails(setDoc(doc(b, 'users/a'), { displayName: 'spoof' }));
});

test('Solo wallet is readable only by its owner and protects ownerId', async () => {
  const a = env.authenticatedContext('a').firestore();
  const b = env.authenticatedContext('b').firestore();
  await assertSucceeds(setDoc(doc(a, 'wallets/solo-a'), { ownerId: 'a', memberIds: ['a'], type: 'individual', balance: 10 }));
  await assertSucceeds(getDoc(doc(a, 'wallets/solo-a')));
  await assertFails(getDoc(doc(b, 'wallets/solo-a')));
  await assertFails(updateDoc(doc(a, 'wallets/solo-a'), { ownerId: 'b' }));
});

test('shared wallet is readable by members but protects memberIds', async () => {
  const a = env.authenticatedContext('a').firestore();
  const b = env.authenticatedContext('b').firestore();
  const c = env.authenticatedContext('c').firestore();
  await assertSucceeds(setDoc(doc(a, 'wallets/shared-ab'), { ownerId: 'a', memberIds: ['a', 'b'], type: 'shared', balance: 10 }));
  await assertSucceeds(getDoc(doc(b, 'wallets/shared-ab')));
  await assertFails(getDoc(doc(c, 'wallets/shared-ab')));
  await assertFails(updateDoc(doc(b, 'wallets/shared-ab'), { memberIds: ['a', 'b', 'c'] }));
});

test('WalletRepository split wallet queries are compatible with authorization rules', async () => {
  const a = env.authenticatedContext('a').firestore();
  const b = env.authenticatedContext('b').firestore();
  await assertSucceeds(setDoc(doc(a, 'wallets/query-solo-a'), {
    ownerId: 'a', memberIds: ['a'], type: 'individual', balance: 0,
  }));
  await assertSucceeds(setDoc(doc(a, 'wallets/query-shared-ab'), {
    ownerId: 'a', memberIds: ['a', 'b'], type: 'shared', balance: 0,
  }));
  const owned = await assertSucceeds(getDocs(query(collection(a, 'wallets'), where('type', '==', 'individual'), where('ownerId', '==', 'a'))));
  assert.ok(owned.docs.some((snapshot) => snapshot.id === 'query-solo-a'));
  const member = await assertSucceeds(getDocs(query(collection(b, 'wallets'), where('type', '==', 'shared'), where('memberIds', 'array-contains', 'b'))));
  assert.ok(member.docs.some((snapshot) => snapshot.id === 'query-shared-ab'));
  await assertFails(getDocs(query(collection(b, 'wallets'), where('ownerId', '==', 'a'))));
});

test('legacy user wallet path is private to the path owner', async () => {
  const a = env.authenticatedContext('a').firestore();
  const b = env.authenticatedContext('b').firestore();
  await assertSucceeds(setDoc(doc(a, 'users/a/wallets/principal'), {
    ownerId: 'a', memberIds: ['a'], type: 'individual', balance: 0,
  }));
  await assertSucceeds(getDoc(doc(a, 'users/a/wallets/principal')));
  await assertFails(getDoc(doc(b, 'users/a/wallets/principal')));
  await assertFails(setDoc(doc(b, 'users/a/wallets/principal'), {
    ownerId: 'b', memberIds: ['b'], type: 'individual', balance: 0,
  }));
});

test('wallet creation cannot forge another owner or omit the creator from membership', async () => {
  const a = env.authenticatedContext('a').firestore();
  await assertFails(setDoc(doc(a, 'wallets/forged-owner'), {
    ownerId: 'b', memberIds: ['a', 'b'], type: 'shared', balance: 0,
  }));
  await assertFails(setDoc(doc(a, 'wallets/forged-membership'), {
    ownerId: 'a', memberIds: ['b'], type: 'shared', balance: 0,
  }));
});

test('an authorized member cannot self-assign or grant a third party after creation', async () => {
  const a = env.authenticatedContext('a').firestore();
  const b = env.authenticatedContext('b').firestore();
  await assertSucceeds(setDoc(doc(a, 'wallets/immutable-ab'), {
    ownerId: 'a', memberIds: ['a', 'b'], type: 'shared', balance: 0,
  }));
  await assertFails(updateDoc(doc(b, 'wallets/immutable-ab'), { memberIds: ['a', 'b', 'c'] }));
  await assertFails(updateDoc(doc(b, 'wallets/immutable-ab'), { ownerId: 'b' }));
});

test('administrative catalog queue is inaccessible to authenticated users', async () => {
  const a = env.authenticatedContext('a').firestore();
  await assertFails(getDoc(doc(a, 'catalogReviewQueue/review-1')));
  await assertFails(setDoc(doc(a, 'catalogReviewQueue/review-1'), { status: 'pending' }));
  await assertFails(getDoc(doc(a, 'catalogModerationAudit/audit-1')));
});

test('invite creation, recipient reads, and sender cancellation follow identity rules', async () => {
  const owner = env.authenticatedContext('owner', {email: 'owner@example.test', email_verified: true}).firestore();
  const recipient = env.authenticatedContext('recipient', {email: 'recipient@example.test', email_verified: true}).firestore();
  const third = env.authenticatedContext('third', {email: 'third@example.test', email_verified: true}).firestore();
  await assertSucceeds(setDoc(doc(owner, 'wallets/invite-wallet'), {ownerId: 'owner', memberIds: ['owner'], type: 'shared'}));
  await assertSucceeds(setDoc(doc(owner, 'partnerInvites/invite-1'), {
    walletId: 'invite-wallet', inviterUserId: 'owner', invitedEmail: 'recipient@example.test',
    invitedUserId: '', status: 'pending', createdAt: 'now', updatedAt: 'now',
  }));
  await assertSucceeds(getDoc(doc(owner, 'partnerInvites/invite-1')));
  await assertSucceeds(getDoc(doc(recipient, 'partnerInvites/invite-1')));
  await assertFails(getDoc(doc(third, 'partnerInvites/invite-1')));
  await assertSucceeds(getDocs(query(collection(owner, 'partnerInvites'), where('inviterUserId', '==', 'owner'))));
  await assertSucceeds(getDocs(query(collection(recipient, 'partnerInvites'), where('invitedEmail', '==', 'recipient@example.test'), where('status', '==', 'pending'))));
  await assertSucceeds(updateDoc(doc(owner, 'partnerInvites/invite-1'), {status: 'cancelled', updatedAt: 'later'}));
  await assertFails(updateDoc(doc(recipient, 'partnerInvites/invite-1'), {status: 'accepted', invitedUserId: 'recipient'}));
});

test('recipient may decline a pending invite but cannot accept it directly', async () => {
  const owner = env.authenticatedContext('owner3', {email: 'owner3@example.test', email_verified: true}).firestore();
  const recipient = env.authenticatedContext('recipient3', {email: 'recipient3@example.test', email_verified: true}).firestore();
  await assertSucceeds(setDoc(doc(owner, 'wallets/invite-wallet-3'), {ownerId: 'owner3', memberIds: ['owner3'], type: 'shared'}));
  await assertSucceeds(setDoc(doc(owner, 'partnerInvites/invite-3'), {
    walletId: 'invite-wallet-3', inviterUserId: 'owner3', invitedEmail: 'recipient3@example.test',
    invitedUserId: '', status: 'pending', createdAt: 'now', updatedAt: 'now',
  }));
  await assertSucceeds(updateDoc(doc(recipient, 'partnerInvites/invite-3'), {status: 'declined', updatedAt: 'later'}));
  await assertFails(updateDoc(doc(recipient, 'partnerInvites/invite-3'), {status: 'accepted'}));
});

test('invite identity fields and direct memberIds changes are protected', async () => {
  const owner = env.authenticatedContext('owner2', {email: 'owner2@example.test', email_verified: true}).firestore();
  const recipient = env.authenticatedContext('recipient2', {email: 'recipient2@example.test', email_verified: true}).firestore();
  await assertSucceeds(setDoc(doc(owner, 'wallets/invite-wallet-2'), {ownerId: 'owner2', memberIds: ['owner2'], type: 'shared'}));
  await assertSucceeds(setDoc(doc(owner, 'partnerInvites/invite-2'), {
    walletId: 'invite-wallet-2', inviterUserId: 'owner2', invitedEmail: 'recipient2@example.test',
    invitedUserId: '', status: 'pending', createdAt: 'now', updatedAt: 'now',
  }));
  await assertFails(updateDoc(doc(owner, 'partnerInvites/invite-2'), {inviterUserId: 'recipient2'}));
  await assertFails(updateDoc(doc(recipient, 'wallets/invite-wallet-2'), {memberIds: ['owner2', 'recipient2']}));
});

test('credit card access projection protects owner, household member, and third party', async () => {
  await env.withSecurityRulesDisabled(async (context) => {
    const db = context.firestore();
    await setDoc(doc(db, 'wallets/card-household'), {
      ownerId: 'card-owner', memberIds: ['card-owner', 'card-partner'], type: 'shared',
    });
    await setDoc(doc(db, 'creditCards/card-shared'), {
      ownerMemberId: 'card-owner', walletId: 'owner-wallet', sharedWithHousehold: true,
      modality: 'balance', isActive: true,
    });
    await setDoc(doc(db, 'creditCards/card-private'), {
      ownerMemberId: 'card-owner', walletId: 'owner-wallet', sharedWithHousehold: false,
      modality: 'credit', isActive: true,
    });
    await setDoc(doc(db, 'creditCardAccess/card-partner/cards/card-shared'), {
      authorizedUid: 'card-partner', cardId: 'card-shared', ownerMemberId: 'card-owner',
      householdWalletId: 'card-household', accessKind: 'household', status: 'active',
    });
    await setDoc(doc(db, 'creditCards/card-shared/invoices/inv-1'), {ownerMemberId: 'card-owner'});
    await setDoc(doc(db, 'creditCards/card-shared/charges/charge-1'), {ownerMemberId: 'card-owner'});
  });

  const owner = env.authenticatedContext('card-owner').firestore();
  const partner = env.authenticatedContext('card-partner').firestore();
  const third = env.authenticatedContext('card-third').firestore();
  await assertSucceeds(getDoc(doc(owner, 'creditCards/card-shared')));
  await assertSucceeds(getDoc(doc(partner, 'creditCards/card-shared')));
  await assertFails(getDoc(doc(third, 'creditCards/card-shared')));
  await assertFails(getDoc(doc(partner, 'creditCards/card-private')));
  await assertSucceeds(getDoc(doc(partner, 'creditCardAccess/card-partner/cards/card-shared')));
  await assertFails(setDoc(doc(partner, 'creditCardAccess/card-partner/cards/card-private'), {
    authorizedUid: 'card-partner', cardId: 'card-private', status: 'active',
  }));
  await assertFails(updateDoc(doc(partner, 'creditCardAccess/card-partner/cards/card-shared'), {status: 'revoked'}));
  await assertSucceeds(getDoc(doc(partner, 'creditCards/card-shared/invoices/inv-1')));
  await assertSucceeds(getDoc(doc(partner, 'creditCards/card-shared/charges/charge-1')));
  await assertFails(updateDoc(doc(partner, 'creditCards/card-shared/invoices/inv-1'), {ownerMemberId: 'card-partner'}));
  await assertFails(updateDoc(doc(partner, 'creditCards/card-shared/charges/charge-1'), {ownerMemberId: 'card-partner'}));
});

test('household card access is revoked by current state, not stale projection alone', async () => {
  await env.withSecurityRulesDisabled(async (context) => {
    const db = context.firestore();
    await setDoc(doc(db, 'wallets/revocation-household'), {
      ownerId: 'rev-owner', memberIds: ['rev-owner', 'rev-partner'], type: 'shared',
    });
    await setDoc(doc(db, 'creditCards/rev-card'), {
      ownerMemberId: 'rev-owner', walletId: 'rev-owner-wallet', sharedWithHousehold: true,
    });
    await setDoc(doc(db, 'creditCardAccess/rev-partner/cards/rev-card'), {
      authorizedUid: 'rev-partner', cardId: 'rev-card', ownerMemberId: 'rev-owner',
      householdWalletId: 'revocation-household', accessKind: 'household', status: 'active',
    });
  });
  const partner = env.authenticatedContext('rev-partner').firestore();
  await assertSucceeds(getDoc(doc(partner, 'creditCards/rev-card')));

  await env.withSecurityRulesDisabled(async (context) => {
    const db = context.firestore();
    await updateDoc(doc(db, 'creditCards/rev-card'), {sharedWithHousehold: false});
  });
  await assertFails(getDoc(doc(partner, 'creditCards/rev-card')));

  await env.withSecurityRulesDisabled(async (context) => {
    const db = context.firestore();
    await updateDoc(doc(db, 'creditCards/rev-card'), {sharedWithHousehold: true});
    await updateDoc(doc(db, 'wallets/revocation-household'), {memberIds: ['rev-owner']});
  });
  await assertFails(getDoc(doc(partner, 'creditCards/rev-card')));
});

test('credit card global queries and collection-group style access are not authorized', async () => {
  const partner = env.authenticatedContext('card-partner').firestore();
  await assertFails(getDocs(collection(partner, 'creditCards')));
  await assertFails(getDocs(query(collection(partner, 'creditCards'), where('sharedWithHousehold', '==', true))));
});
