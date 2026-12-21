import assert from 'node:assert/strict';
import test from 'node:test';
import {
  computeMidtransSignature,
  createHandler,
  fromFirestoreDoc,
  isPaidStatus,
  resolvePlan,
  toFirestoreValue,
  verifyMidtransSignature,
} from './index.js';

const TEST_ENV = {
  FIREBASE_PROJECT_ID: 'streakwok',
  MIDTRANS_SERVER_KEY: 'SB-Mid-server-TestSecretKey12345',
  MIDTRANS_IS_PRODUCTION: 'false',
};

function createFakeFirestore(initialDocs = {}) {
  const store = new Map(Object.entries(initialDocs).map(([k, v]) => [k, structuredClone(v)]));

  function toDocJson(path, data) {
    const fields = {};
    for (const [k, v] of Object.entries(data)) {
      if (v !== undefined) fields[k] = toFirestoreValue(v);
    }
    return {
      name: `projects/streakwok/databases/(default)/documents/${path}`,
      fields,
      updateTime: '2026-12-21T00:00:00.000Z',
    };
  }

  return {
    store,
    handle(urlStr, init = {}) {
      const url = new URL(urlStr);
      const marker = '/documents/';
      const idx = url.pathname.indexOf(marker);
      if (idx === -1) return null;
      const docPath = decodeURIComponent(url.pathname.slice(idx + marker.length));

      if (init.method === 'GET' || !init.method) {
        if (!store.has(docPath)) {
          return new Response(JSON.stringify({ error: { status: 'NOT_FOUND' } }), { status: 404 });
        }
        return new Response(JSON.stringify(toDocJson(docPath, store.get(docPath))), { status: 200 });
      }

      if (init.method === 'PATCH') {
        const parsedBody = JSON.parse(init.body || '{}');
        const decoded = fromFirestoreDoc({ fields: parsedBody.fields || {} })?.data ?? {};
        const existing = store.get(docPath) ?? {};
        const masks = url.searchParams.getAll('updateMask.fieldPaths');
        const next = masks.length > 0 ? { ...existing } : { ...decoded };
        for (const field of masks) {
          next[field] = decoded[field];
        }
        store.set(docPath, next);
        return new Response(JSON.stringify(toDocJson(docPath, next)), { status: 200 });
      }

      return new Response('Method not allowed', { status: 405 });
    },
  };
}

function makeTestApp({ initialDocs = {}, snapResponse, statusResponse, tokenUser = null } = {}) {
  const db = createFakeFirestore(initialDocs);
  const calls = [];

  const fetchFn = async (input, init = {}) => {
    const urlStr = String(input);
    calls.push({ url: urlStr, method: init.method || 'GET', body: init.body, headers: init.headers });

    if (urlStr.startsWith('https://firestore.googleapis.com/')) {
      return db.handle(urlStr, init);
    }
    if (urlStr === 'https://app.sandbox.midtrans.com/snap/v1/transactions') {
      if (snapResponse) return snapResponse(urlStr, init);
      return new Response(
        JSON.stringify({
          token: 'snap-tok-abc',
          redirect_url: 'https://app.sandbox.midtrans.com/snap/v2/vtweb/snap-tok-abc',
        }),
        { status: 201 },
      );
    }
    if (urlStr.startsWith('https://api.sandbox.midtrans.com/v2/')) {
      if (statusResponse) return statusResponse(urlStr, init);
      return new Response(JSON.stringify({ status_code: '404' }), { status: 200 });
    }
    throw new Error(`Unexpected fetch: ${urlStr}`);
  };

  const handler = createHandler({
    fetchFn,
    getAccessToken: async () => 'fake-oauth-token',
    verifyIdToken: async (token) => {
      if (!tokenUser || token !== 'valid-token') {
        throw new Error('Unauthorized');
      }
      return tokenUser;
    },
  });

  return { handler, db, calls };
}

test('resolvePlan and isPaidStatus helpers', () => {
  assert.deepEqual(resolvePlan('Monthly'), { label: 'Monthly', amount: 29000 });
  assert.deepEqual(resolvePlan(' yearly '), { label: 'Yearly', amount: 199000 });
  assert.equal(resolvePlan('Free'), null);

  assert.equal(isPaidStatus('settlement'), true);
  assert.equal(isPaidStatus('capture', 'accept'), true);
  assert.equal(isPaidStatus('capture', 'challenge'), false);
  assert.equal(isPaidStatus('pending'), false);
  assert.equal(isPaidStatus('expire'), false);
});

test('verifyMidtransSignature accepts valid SHA-512 and rejects tampered payloads', async () => {
  const sig = await computeMidtransSignature({
    orderId: 'SWOK-123',
    statusCode: '200',
    grossAmount: '29000.00',
    serverKey: TEST_ENV.MIDTRANS_SERVER_KEY,
  });

  assert.equal(
    await verifyMidtransSignature(
      { order_id: 'SWOK-123', status_code: '200', gross_amount: '29000.00', signature_key: sig },
      TEST_ENV.MIDTRANS_SERVER_KEY,
    ),
    true,
  );
  assert.equal(
    await verifyMidtransSignature(
      { order_id: 'SWOK-123', status_code: '200', gross_amount: '1000.00', signature_key: sig },
      TEST_ENV.MIDTRANS_SERVER_KEY,
    ),
    false,
  );
  assert.equal(
    await verifyMidtransSignature(
      { order_id: 'SWOK-123', status_code: '200', gross_amount: '29000.00', signature_key: 'deadbeef' },
      TEST_ENV.MIDTRANS_SERVER_KEY,
    ),
    false,
  );
});

test('GET /health reports sandbox mode', async () => {
  const { handler } = makeTestApp();
  const res = await handler(new Request('https://worker.test/health'), TEST_ENV);
  assert.equal(res.status, 200);
  assert.deepEqual(await res.json(), { ok: true, mode: 'sandbox' });
});

test('POST /create-transaction enforces auth, plan validation, and server-side pricing', async () => {
  const { handler, db, calls } = makeTestApp({
    tokenUser: { uid: 'user-1', email: 'u1@example.com', name: 'Nabil' },
  });

  // Missing token -> 401
  const noAuth = await handler(
    new Request('https://worker.test/create-transaction', {
      method: 'POST',
      body: JSON.stringify({ planLabel: 'Monthly' }),
    }),
    TEST_ENV,
  );
  assert.equal(noAuth.status, 401);

  // Invalid plan -> 400
  const badPlan = await handler(
    new Request('https://worker.test/create-transaction', {
      method: 'POST',
      headers: { Authorization: 'Bearer valid-token' },
      body: JSON.stringify({ planLabel: 'Lifetime' }),
    }),
    TEST_ENV,
  );
  assert.equal(badPlan.status, 400);

  // Valid request ignores client-supplied fake amount
  const ok = await handler(
    new Request('https://worker.test/create-transaction', {
      method: 'POST',
      headers: { Authorization: 'Bearer valid-token', 'Content-Type': 'application/json' },
      body: JSON.stringify({ planLabel: 'Monthly', amount: 1, customerName: 'Nabil' }),
    }),
    TEST_ENV,
  );
  assert.equal(ok.status, 201);
  const body = await ok.json();
  assert.equal(body.amount, 29000);
  assert.equal(body.planLabel, 'Monthly');
  assert.equal(body.token, 'snap-tok-abc');
  assert.match(body.orderId, /^SWOK-\d+-[a-f0-9]{8}$/);

  const snapCall = calls.find((c) => c.url.includes('/snap/v1/transactions'));
  const sentSnap = JSON.parse(snapCall.body);
  assert.equal(sentSnap.transaction_details.gross_amount, 29000);
  assert.equal(db.store.get(`payment_orders/${body.orderId}`).uid, 'user-1');
  assert.equal(db.store.get(`payment_orders/${body.orderId}`).amount, 29000);
});

test('POST /midtrans-webhook verifies signature, checks amount, fulfills user & group, and stays idempotent', async () => {
  const { handler, db } = makeTestApp({
    initialDocs: {
      'payment_orders/SWOK-999': {
        orderId: 'SWOK-999',
        uid: 'user-1',
        planLabel: 'Monthly',
        amount: 29000,
        isPaid: false,
        fulfilled: false,
      },
      'users/user-1': {
        uid: 'user-1',
        inviteCode: 'WOK-123',
        isLeader: false,
        isPro: false,
        restoresLeft: 2,
      },
      'groups/WOK-123': {
        inviteCode: 'WOK-123',
        maxMembers: 4,
        restoresLeft: 2,
        lastRestoreMonth: null,
        members: {
          'user-1': { uid: 'user-1', name: 'Nabil', isPro: false },
          'user-2': { uid: 'user-2', name: 'Roni', isPro: false },
        },
      },
    },
  });

  // Invalid signature -> 403
  const badSig = await handler(
    new Request('https://worker.test/midtrans-webhook', {
      method: 'POST',
      body: JSON.stringify({
        order_id: 'SWOK-999',
        status_code: '200',
        gross_amount: '29000.00',
        transaction_status: 'settlement',
        signature_key: 'bad',
      }),
    }),
    TEST_ENV,
  );
  assert.equal(badSig.status, 403);

  // Valid signature but tampered amount -> 400
  const wrongAmtSig = await computeMidtransSignature({
    orderId: 'SWOK-999',
    statusCode: '200',
    grossAmount: '1000.00',
    serverKey: TEST_ENV.MIDTRANS_SERVER_KEY,
  });
  const badAmt = await handler(
    new Request('https://worker.test/midtrans-webhook', {
      method: 'POST',
      body: JSON.stringify({
        order_id: 'SWOK-999',
        status_code: '200',
        gross_amount: '1000.00',
        transaction_status: 'settlement',
        signature_key: wrongAmtSig,
      }),
    }),
    TEST_ENV,
  );
  assert.equal(badAmt.status, 400);

  // Valid settlement webhook -> fulfills user and group
  const sig = await computeMidtransSignature({
    orderId: 'SWOK-999',
    statusCode: '200',
    grossAmount: '29000.00',
    serverKey: TEST_ENV.MIDTRANS_SERVER_KEY,
  });
  const ok = await handler(
    new Request('https://worker.test/midtrans-webhook', {
      method: 'POST',
      body: JSON.stringify({
        order_id: 'SWOK-999',
        status_code: '200',
        gross_amount: '29000.00',
        transaction_status: 'settlement',
        payment_type: 'qris',
        signature_key: sig,
      }),
    }),
    TEST_ENV,
  );
  assert.equal(ok.status, 200);
  assert.equal(db.store.get('users/user-1').isPro, true);
  assert.equal(db.store.get('users/user-1').restoresLeft, 5);
  assert.equal(db.store.get('groups/WOK-123').maxMembers, 10);
  assert.equal(db.store.get('groups/WOK-123').restoresLeft, 4); // 2 + 2 Free->Pro bonus
  assert.equal(db.store.get('groups/WOK-123').members['user-1'].isPro, true);
  assert.equal(db.store.get('payment_orders/SWOK-999').fulfilled, true);

  // Duplicate webhook must not double-grant restore quota
  const dup = await handler(
    new Request('https://worker.test/midtrans-webhook', {
      method: 'POST',
      body: JSON.stringify({
        order_id: 'SWOK-999',
        status_code: '200',
        gross_amount: '29000.00',
        transaction_status: 'settlement',
        payment_type: 'qris',
        signature_key: sig,
      }),
    }),
    TEST_ENV,
  );
  assert.equal(dup.status, 200);
  assert.equal(db.store.get('groups/WOK-123').restoresLeft, 4);
});

test('GET /order-status blocks cross-user IDOR and fulfills when Midtrans reports settlement', async () => {
  const { handler, db } = makeTestApp({
    tokenUser: { uid: 'user-1' },
    initialDocs: {
      'payment_orders/SWOK-OTHER': {
        orderId: 'SWOK-OTHER',
        uid: 'user-2',
        planLabel: 'Monthly',
        amount: 29000,
        isPaid: false,
        fulfilled: false,
      },
      'payment_orders/SWOK-MINE': {
        orderId: 'SWOK-MINE',
        uid: 'user-1',
        planLabel: 'Yearly',
        amount: 199000,
        isPaid: false,
        fulfilled: false,
      },
      'users/user-1': { uid: 'user-1', isPro: false },
    },
    statusResponse: async () =>
      new Response(
        JSON.stringify({
          status_code: '200',
          order_id: 'SWOK-MINE',
          gross_amount: '199000.00',
          transaction_status: 'settlement',
          payment_type: 'qris',
        }),
        { status: 200 },
      ),
  });

  // Cross-user access -> 403
  const forbidden = await handler(
    new Request('https://worker.test/order-status?order_id=SWOK-OTHER', {
      headers: { Authorization: 'Bearer valid-token' },
    }),
    TEST_ENV,
  );
  assert.equal(forbidden.status, 403);

  // Own order synced from Midtrans -> fulfills Pro
  const ok = await handler(
    new Request('https://worker.test/order-status?order_id=SWOK-MINE', {
      headers: { Authorization: 'Bearer valid-token' },
    }),
    TEST_ENV,
  );
  assert.equal(ok.status, 200);
  const body = await ok.json();
  assert.equal(body.isPaid, true);
  assert.equal(body.fulfilled, true);
  assert.equal(db.store.get('users/user-1').isPro, true);
  assert.equal(db.store.get('users/user-1').proPlan, 'Yearly');
});
