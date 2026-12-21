/**
 * StreakWok Midtrans Proxy (Cloudflare Workers - zero external dependencies).
 *
 * Endpoints:
 *   GET  /health               -> Health check and active Midtrans mode
 *   POST /create-transaction   -> Auth via Firebase ID Token; server sets price;
 *                                 creates Snap transaction and stores order in Firestore
 *   POST /midtrans-webhook     -> Verifies Midtrans SHA-512 signature_key and fulfills Pro
 *   GET  /order-status         -> Auth via Firebase ID Token; checks order owned by caller;
 *                                 syncs with Midtrans status API if webhook hasn't arrived yet
 */

const GOOGLE_JWKS_URL =
  'https://www.googleapis.com/service_accounts/v1/jwk/securetoken@system.gserviceaccount.com';
const GOOGLE_OAUTH_TOKEN_URL = 'https://oauth2.googleapis.com/token';
const FIRESTORE_SCOPE = 'https://www.googleapis.com/auth/datastore';

const PLAN_PRICES_IDR = Object.freeze({
  monthly: { label: 'Monthly', amount: 29000 },
  yearly: { label: 'Yearly', amount: 199000 },
});

const textEncoder = new TextEncoder();
const textDecoder = new TextDecoder();

// Lightweight per-isolate caches to keep CPU time well under Workers Free limits.
let jwksCache = { keys: null, expiresAt: 0 };
let serviceTokenCache = { accessToken: null, expiresAt: 0, cacheKey: '' };

// ---------------------------------------------------------------------------
// Utility & Crypto Helpers
// ---------------------------------------------------------------------------

export function resolvePlan(rawPlan) {
  if (typeof rawPlan !== 'string') return null;
  const key = rawPlan.trim().toLowerCase();
  return PLAN_PRICES_IDR[key] ?? null;
}

export function isPaidStatus(transactionStatus, fraudStatus) {
  const status = String(transactionStatus ?? '').trim().toLowerCase();
  const fraud = String(fraudStatus ?? '').trim().toLowerCase();
  if (status === 'settlement') return true;
  if (status === 'capture') {
    return fraud === '' || fraud === 'accept';
  }
  return false;
}

export function isProductionMode(env) {
  return String(env?.MIDTRANS_IS_PRODUCTION ?? '').trim().toLowerCase() === 'true';
}

export function midtransSnapUrl(env) {
  return isProductionMode(env)
    ? 'https://app.midtrans.com/snap/v1/transactions'
    : 'https://app.sandbox.midtrans.com/snap/v1/transactions';
}

export function midtransStatusUrl(env, orderId) {
  const host = isProductionMode(env)
    ? 'https://api.midtrans.com'
    : 'https://api.sandbox.midtrans.com';
  return `${host}/v2/${encodeURIComponent(orderId)}/status`;
}

export function monthKeyFor(date = new Date()) {
  const year = date.getUTCFullYear();
  const month = String(date.getUTCMonth() + 1).padStart(2, '0');
  return `${year}-${month}`;
}

export function generateOrderId(now = Date.now()) {
  const bytes = new Uint8Array(4);
  crypto.getRandomValues(bytes);
  const randHex = Array.from(bytes, (b) => b.toString(16).padStart(2, '0')).join('');
  return `SWOK-${now}-${randHex}`;
}

function bytesToHex(buffer) {
  return Array.from(new Uint8Array(buffer), (b) => b.toString(16).padStart(2, '0')).join('');
}

function bytesToBase64Url(bytes) {
  let binary = '';
  const arr = bytes instanceof Uint8Array ? bytes : new Uint8Array(bytes);
  for (let i = 0; i < arr.length; i += 1) {
    binary += String.fromCharCode(arr[i]);
  }
  return btoa(binary).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}

function base64UrlToBytes(input) {
  const normalized = input.replace(/-/g, '+').replace(/_/g, '/');
  const padded = normalized + '='.repeat((4 - (normalized.length % 4)) % 4);
  const binary = atob(padded);
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i += 1) {
    bytes[i] = binary.charCodeAt(i);
  }
  return bytes;
}

function pemToArrayBuffer(pem) {
  const normalized = String(pem)
    .replace(/\\n/g, '\n')
    .replace(/-----BEGIN [A-Z ]+-----/g, '')
    .replace(/-----END [A-Z ]+-----/g, '')
    .replace(/\s+/g, '');
  const binary = atob(normalized);
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i += 1) {
    bytes[i] = binary.charCodeAt(i);
  }
  return bytes.buffer;
}

export function timingSafeEqualStrings(a, b) {
  const aBytes = textEncoder.encode(String(a ?? ''));
  const bBytes = textEncoder.encode(String(b ?? ''));
  const maxLen = Math.max(aBytes.length, bBytes.length);
  let diff = aBytes.length ^ bBytes.length;
  for (let i = 0; i < maxLen; i += 1) {
    diff |= (aBytes[i] ?? 0) ^ (bBytes[i] ?? 0);
  }
  return diff === 0;
}

export async function computeMidtransSignature({
  orderId,
  statusCode,
  grossAmount,
  serverKey,
}) {
  const raw = `${orderId}${statusCode}${grossAmount}${serverKey}`;
  const digest = await crypto.subtle.digest('SHA-512', textEncoder.encode(raw));
  return bytesToHex(digest);
}

export async function verifyMidtransSignature(payload, serverKey) {
  const orderId = String(payload?.order_id ?? '');
  const statusCode = String(payload?.status_code ?? '');
  const grossAmount = String(payload?.gross_amount ?? '');
  const receivedSig = String(payload?.signature_key ?? '').trim().toLowerCase();
  if (!orderId || !statusCode || !grossAmount || !receivedSig || !serverKey) {
    return false;
  }
  const expectedSig = await computeMidtransSignature({
    orderId,
    statusCode,
    grossAmount,
    serverKey,
  });
  return timingSafeEqualStrings(expectedSig, receivedSig);
}

function basicAuthHeader(serverKey) {
  return `Basic ${btoa(`${String(serverKey).trim()}:`)}`;
}

function amountsMatch(grossAmountRaw, expectedAmount) {
  const parsed = Number(grossAmountRaw);
  if (!Number.isFinite(parsed)) return false;
  return Math.round(parsed) === Math.round(expectedAmount);
}

function corsHeaders(env) {
  const origin = env?.ALLOWED_ORIGIN?.trim() || '*';
  return {
    'Access-Control-Allow-Origin': origin,
    'Access-Control-Allow-Methods': 'GET, POST, OPTIONS',
    'Access-Control-Allow-Headers': 'Content-Type, Authorization',
  };
}

function jsonResponse(body, status, env) {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      'Content-Type': 'application/json; charset=utf-8',
      'Cache-Control': 'no-store',
      ...corsHeaders(env),
    },
  });
}

// ---------------------------------------------------------------------------
// Firebase ID Token Verification (via Google JWKS)
// ---------------------------------------------------------------------------

function parseMaxAgeSeconds(cacheControlHeader) {
  if (!cacheControlHeader) return 3600;
  const match = /max-age=(\d+)/i.exec(cacheControlHeader);
  return match ? Math.max(60, Number(match[1])) : 3600;
}

async function getGoogleJwks(fetchFn) {
  const now = Date.now();
  if (jwksCache.keys && now < jwksCache.expiresAt) {
    return jwksCache.keys;
  }
  const res = await fetchFn(GOOGLE_JWKS_URL);
  if (!res.ok) {
    throw new Error(`Failed to fetch Google JWKS: HTTP ${res.status}`);
  }
  const data = await res.json();
  const keys = Array.isArray(data?.keys) ? data.keys : [];
  const maxAgeMs = parseMaxAgeSeconds(res.headers.get('cache-control')) * 1000;
  jwksCache = { keys, expiresAt: now + maxAgeMs };
  return keys;
}

export function resetCachesForTesting() {
  jwksCache = { keys: null, expiresAt: 0 };
  serviceTokenCache = { accessToken: null, expiresAt: 0, cacheKey: '' };
}

export async function defaultVerifyFirebaseIdToken(idToken, projectId, fetchFn) {
  const parts = String(idToken ?? '').split('.');
  if (parts.length !== 3) {
    throw new Error('Malformed token');
  }
  const [headerB64, payloadB64, signatureB64] = parts;
  const header = JSON.parse(textDecoder.decode(base64UrlToBytes(headerB64)));
  const payload = JSON.parse(textDecoder.decode(base64UrlToBytes(payloadB64)));

  if (header.alg !== 'RS256' || !header.kid) {
    throw new Error('Unsupported token algorithm');
  }

  const nowSec = Math.floor(Date.now() / 1000);
  const expectedIssuer = `https://securetoken.google.com/${projectId}`;
  if (payload.iss !== expectedIssuer) {
    throw new Error('Invalid token issuer');
  }
  if (payload.aud !== projectId) {
    throw new Error('Invalid token audience');
  }
  if (typeof payload.exp !== 'number' || payload.exp <= nowSec) {
    throw new Error('Token expired');
  }
  if (typeof payload.iat !== 'number' || payload.iat > nowSec + 60) {
    throw new Error('Invalid token issued-at time');
  }
  if (typeof payload.sub !== 'string' || payload.sub.trim() === '') {
    throw new Error('Missing token subject');
  }

  const keys = await getGoogleJwks(fetchFn);
  const jwk = keys.find((k) => k.kid === header.kid);
  if (!jwk) {
    throw new Error('Signing key not found');
  }

  const cryptoKey = await crypto.subtle.importKey(
    'jwk',
    jwk,
    { name: 'RSASSA-PKCS1-v1_5', hash: 'SHA-256' },
    false,
    ['verify'],
  );
  const signingInput = textEncoder.encode(`${headerB64}.${payloadB64}`);
  const signatureBytes = base64UrlToBytes(signatureB64);
  const ok = await crypto.subtle.verify(
    'RSASSA-PKCS1-v1_5',
    cryptoKey,
    signatureBytes,
    signingInput,
  );
  if (!ok) {
    throw new Error('Invalid token signature');
  }

  return {
    uid: payload.sub,
    email: typeof payload.email === 'string' ? payload.email : undefined,
    name: typeof payload.name === 'string' ? payload.name : undefined,
  };
}

function extractBearerToken(request) {
  const header = request.headers.get('Authorization') || '';
  const match = /^Bearer\s+(.+)$/i.exec(header.trim());
  return match ? match[1].trim() : null;
}

// ---------------------------------------------------------------------------
// Firestore REST API Client (using Service Account OAuth2 JWT)
// ---------------------------------------------------------------------------

export async function getServiceAccountAccessToken(env, fetchFn) {
  const email = String(env.FIREBASE_CLIENT_EMAIL ?? '').trim();
  const privateKeyPem = String(env.FIREBASE_PRIVATE_KEY ?? '').trim();
  if (!email || !privateKeyPem) {
    throw new Error('Missing FIREBASE_CLIENT_EMAIL or FIREBASE_PRIVATE_KEY secret');
  }

  const now = Date.now();
  const cacheKey = `${email}:${privateKeyPem.length}`;
  if (
    serviceTokenCache.accessToken &&
    serviceTokenCache.cacheKey === cacheKey &&
    now < serviceTokenCache.expiresAt - 60_000
  ) {
    return serviceTokenCache.accessToken;
  }

  const nowSec = Math.floor(now / 1000);
  const jwtHeader = bytesToBase64Url(
    textEncoder.encode(JSON.stringify({ alg: 'RS256', typ: 'JWT' })),
  );
  const jwtClaim = bytesToBase64Url(
    textEncoder.encode(
      JSON.stringify({
        iss: email,
        scope: FIRESTORE_SCOPE,
        aud: GOOGLE_OAUTH_TOKEN_URL,
        iat: nowSec,
        exp: nowSec + 3600,
      }),
    ),
  );
  const signingInput = `${jwtHeader}.${jwtClaim}`;
  const key = await crypto.subtle.importKey(
    'pkcs8',
    pemToArrayBuffer(privateKeyPem),
    { name: 'RSASSA-PKCS1-v1_5', hash: 'SHA-256' },
    false,
    ['sign'],
  );
  const signature = await crypto.subtle.sign(
    'RSASSA-PKCS1-v1_5',
    key,
    textEncoder.encode(signingInput),
  );
  const assertion = `${signingInput}.${bytesToBase64Url(signature)}`;

  const res = await fetchFn(GOOGLE_OAUTH_TOKEN_URL, {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({
      grant_type: 'urn:ietf:params:oauth:grant-type:jwt-bearer',
      assertion,
    }).toString(),
  });
  if (!res.ok) {
    const errText = await res.text();
    throw new Error(`OAuth token exchange failed (${res.status}): ${errText}`);
  }
  const data = await res.json();
  const expiresInMs = (Number(data.expires_in) || 3600) * 1000;
  serviceTokenCache = {
    accessToken: data.access_token,
    expiresAt: now + expiresInMs,
    cacheKey,
  };
  return data.access_token;
}

export function toFirestoreValue(value) {
  if (value === null || value === undefined) return { nullValue: null };
  if (typeof value === 'boolean') return { booleanValue: value };
  if (typeof value === 'number') {
    if (Number.isInteger(value)) return { integerValue: String(value) };
    return { doubleValue: value };
  }
  if (typeof value === 'string') return { stringValue: value };
  if (Array.isArray(value)) {
    return { arrayValue: { values: value.map(toFirestoreValue) } };
  }
  if (typeof value === 'object') {
    const fields = {};
    for (const [k, v] of Object.entries(value)) {
      if (v !== undefined) {
        fields[k] = toFirestoreValue(v);
      }
    }
    return { mapValue: { fields } };
  }
  return { stringValue: String(value) };
}

export function fromFirestoreValue(value) {
  if (!value || typeof value !== 'object') return null;
  if ('nullValue' in value) return null;
  if ('booleanValue' in value) return value.booleanValue;
  if ('integerValue' in value) return Number(value.integerValue);
  if ('doubleValue' in value) return Number(value.doubleValue);
  if ('stringValue' in value) return value.stringValue;
  if ('timestampValue' in value) return value.timestampValue;
  if ('arrayValue' in value) {
    const vals = value.arrayValue?.values;
    return Array.isArray(vals) ? vals.map(fromFirestoreValue) : [];
  }
  if ('mapValue' in value) {
    const result = {};
    const fields = value.mapValue?.fields ?? {};
    for (const [k, v] of Object.entries(fields)) {
      result[k] = fromFirestoreValue(v);
    }
    return result;
  }
  return null;
}

export function fromFirestoreDoc(doc) {
  if (!doc || !doc.fields) return null;
  const data = {};
  for (const [k, v] of Object.entries(doc.fields)) {
    data[k] = fromFirestoreValue(v);
  }
  return { data, updateTime: doc.updateTime ?? null };
}

function createFirestoreClient(env, deps) {
  const projectId = String(env.FIREBASE_PROJECT_ID ?? '').trim();
  const baseUrl = `https://firestore.googleapis.com/v1/projects/${encodeURIComponent(projectId)}/databases/(default)/documents`;

  async function authHeaders() {
    const token = await deps.getAccessToken(env, deps.fetchFn);
    return {
      Authorization: `Bearer ${token}`,
      'Content-Type': 'application/json',
    };
  }

  function docUrl(path) {
    const encoded = path.split('/').map(encodeURIComponent).join('/');
    return `${baseUrl}/${encoded}`;
  }

  return {
    async getDoc(path) {
      const res = await deps.fetchFn(docUrl(path), {
        method: 'GET',
        headers: await authHeaders(),
      });
      if (res.status === 404) return null;
      if (!res.ok) {
        throw new Error(`Firestore GET ${path} failed (${res.status}): ${await res.text()}`);
      }
      return fromFirestoreDoc(await res.json());
    },

    async patchDoc(path, data, updateMaskFields, preconditionUpdateTime) {
      const params = new URLSearchParams();
      for (const field of updateMaskFields) {
        params.append('updateMask.fieldPaths', field);
      }
      if (preconditionUpdateTime) {
        params.set('currentDocument.updateTime', preconditionUpdateTime);
      }
      const fields = {};
      for (const [k, v] of Object.entries(data)) {
        if (v !== undefined) {
          fields[k] = toFirestoreValue(v);
        }
      }
      const res = await deps.fetchFn(`${docUrl(path)}?${params.toString()}`, {
        method: 'PATCH',
        headers: await authHeaders(),
        body: JSON.stringify({ fields }),
      });
      if (!res.ok) {
        const err = new Error(`Firestore PATCH ${path} failed (${res.status}): ${await res.text()}`);
        err.status = res.status;
        throw err;
      }
      return fromFirestoreDoc(await res.json());
    },
  };
}

// ---------------------------------------------------------------------------
// Pro Fulfillment (mirrors Flutter FirebaseSyncService.recomputeGroupTier)
// ---------------------------------------------------------------------------

function hasAnyProMember(membersMap) {
  if (!membersMap || typeof membersMap !== 'object') return false;
  return Object.values(membersMap).some((m) => m && typeof m === 'object' && m.isPro === true);
}

async function fulfillProOrder({ firestore, orderId, order, statusInfo }) {
  const nowIso = new Date().toISOString();
  const currentMonth = monthKeyFor(new Date());
  const uid = order.uid;

  // 1. Fetch user profile to read existing inviteCode / group membership.
  const userDoc = await firestore.getDoc(`users/${uid}`);
  const userData = userDoc?.data ?? {};
  const inviteCode =
    typeof userData.inviteCode === 'string' && userData.inviteCode.trim()
      ? userData.inviteCode.trim().toUpperCase()
      : null;

  // 2. Elevate group first if the user belongs to one.
  if (inviteCode) {
    for (let attempt = 0; attempt < 3; attempt += 1) {
      const groupDoc = await firestore.getDoc(`groups/${inviteCode}`);
      if (!groupDoc?.data) break;
      const gData = groupDoc.data;
      const members =
        gData.members && typeof gData.members === 'object'
          ? structuredClone(gData.members)
          : {};
      if (!members[uid] || typeof members[uid] !== 'object') break;

      const wasGroupPro = hasAnyProMember(members);
      members[uid].isPro = true;

      const storedRestores =
        typeof gData.restoresLeft === 'number' ? gData.restoresLeft : wasGroupPro ? 5 : 3;
      const storedMonth =
        typeof gData.lastRestoreMonth === 'string' ? gData.lastRestoreMonth : null;

      let nextRestores = storedRestores;
      if (storedMonth !== null && storedMonth !== currentMonth) {
        nextRestores = 5;
      } else if (!wasGroupPro) {
        nextRestores = Math.min(5, Math.max(0, storedRestores) + 2);
      } else {
        nextRestores = Math.min(5, Math.max(0, storedRestores));
      }

      try {
        await firestore.patchDoc(
          `groups/${inviteCode}`,
          {
            members,
            maxMembers: 10,
            restoresLeft: nextRestores,
            lastRestoreMonth: currentMonth,
            updatedAt: nowIso,
          },
          ['members', 'maxMembers', 'restoresLeft', 'lastRestoreMonth', 'updatedAt'],
          groupDoc.updateTime,
        );
        break;
      } catch (err) {
        // Retry once or twice on concurrent group update (409/412).
        if (attempt < 2 && (err.status === 409 || err.status === 412)) {
          continue;
        }
        throw err;
      }
    }
  }

  // 3. Activate Pro on the user document.
  const canExpandOwnMax = !inviteCode || userData.isLeader === true;
  const userPatch = {
    isPro: true,
    proPlan: order.planLabel,
    proOrderId: orderId,
    proUpdatedAt: nowIso,
    restoresLeft: 5,
    updatedAt: nowIso,
    ...(canExpandOwnMax ? { maxMembers: 10 } : {}),
  };
  await firestore.patchDoc(`users/${uid}`, userPatch, Object.keys(userPatch));

  // 4. Mark order fulfilled so duplicate webhooks remain idempotent.
  await firestore.patchDoc(
    `payment_orders/${orderId}`,
    {
      transactionStatus: statusInfo.transactionStatus,
      fraudStatus: statusInfo.fraudStatus ?? null,
      paymentType: statusInfo.paymentType ?? null,
      isPaid: true,
      fulfilled: true,
      fulfilledAt: nowIso,
      updatedAt: nowIso,
    },
    [
      'transactionStatus',
      'fraudStatus',
      'paymentType',
      'isPaid',
      'fulfilled',
      'fulfilledAt',
      'updatedAt',
    ],
  );
}

// ---------------------------------------------------------------------------
// Route Handlers
// ---------------------------------------------------------------------------

async function handleCreateTransaction(request, env, deps) {
  const projectId = String(env.FIREBASE_PROJECT_ID ?? '').trim();
  const serverKey = String(env.MIDTRANS_SERVER_KEY ?? '').trim();
  if (!projectId || !serverKey) {
    return jsonResponse({ error: 'Payment service is not configured yet.' }, 500, env);
  }

  const bearer = extractBearerToken(request);
  if (!bearer) {
    return jsonResponse({ error: 'Sign in required before starting checkout.' }, 401, env);
  }

  let authUser;
  try {
    authUser = await deps.verifyIdToken(bearer, projectId, deps.fetchFn);
  } catch {
    return jsonResponse({ error: 'Your session expired. Please sign in again.' }, 401, env);
  }

  let body;
  try {
    body = await request.json();
  } catch {
    return jsonResponse({ error: 'Invalid request payload.' }, 400, env);
  }

  const plan = resolvePlan(body?.planLabel);
  if (!plan) {
    return jsonResponse({ error: 'Unknown plan selected. Choose Monthly or Yearly.' }, 400, env);
  }

  const customerNameRaw =
    typeof body?.customerName === 'string' && body.customerName.trim()
      ? body.customerName.trim()
      : authUser.name || 'StreakWok User';
  const customerName = customerNameRaw.slice(0, 50);
  const customerEmailRaw =
    typeof body?.customerEmail === 'string' && body.customerEmail.trim()
      ? body.customerEmail.trim()
      : authUser.email;

  const orderId = generateOrderId();
  const snapPayload = {
    transaction_details: {
      order_id: orderId,
      gross_amount: plan.amount,
    },
    item_details: [
      {
        id: `streakwok_pro_${plan.label.toLowerCase()}`,
        price: plan.amount,
        quantity: 1,
        name: `StreakWok Pro (${plan.label})`,
      },
    ],
    customer_details: {
      first_name: customerName,
      ...(customerEmailRaw ? { email: customerEmailRaw } : {}),
    },
  };

  let snapRes;
  try {
    snapRes = await deps.fetchFn(midtransSnapUrl(env), {
      method: 'POST',
      headers: {
        Authorization: basicAuthHeader(serverKey),
        'Content-Type': 'application/json',
        Accept: 'application/json',
      },
      body: JSON.stringify(snapPayload),
    });
  } catch {
    return jsonResponse(
      { error: "Couldn't reach payment provider right now. Try again shortly." },
      502,
      env,
    );
  }

  if (!snapRes.ok) {
    return jsonResponse(
      { error: "Couldn't start checkout right now. Please try again in a moment." },
      snapRes.status === 401 ? 502 : 500,
      env,
    );
  }

  const snapData = await snapRes.json();
  const token = String(snapData?.token ?? '').trim();
  const redirectUrl = String(snapData?.redirect_url ?? '').trim();
  if (!token || !redirectUrl) {
    return jsonResponse({ error: "Checkout link wasn't ready. Please try again." }, 502, env);
  }

  const firestore = createFirestoreClient(env, deps);
  const nowIso = new Date().toISOString();
  const orderDoc = {
    orderId,
    uid: authUser.uid,
    planLabel: plan.label,
    amount: plan.amount,
    transactionStatus: 'pending',
    fraudStatus: null,
    paymentType: null,
    isPaid: false,
    fulfilled: false,
    createdAt: nowIso,
    updatedAt: nowIso,
  };
  await firestore.patchDoc(`payment_orders/${orderId}`, orderDoc, Object.keys(orderDoc));

  return jsonResponse(
    {
      orderId,
      token,
      redirectUrl,
      amount: plan.amount,
      planLabel: plan.label,
    },
    201,
    env,
  );
}

async function handleMidtransWebhook(request, env, deps) {
  const serverKey = String(env.MIDTRANS_SERVER_KEY ?? '').trim();
  if (!serverKey) {
    return jsonResponse({ error: 'Server key not configured.' }, 500, env);
  }

  let payload;
  try {
    payload = await request.json();
  } catch {
    return jsonResponse({ error: 'Invalid JSON payload.' }, 400, env);
  }

  const validSig = await verifyMidtransSignature(payload, serverKey);
  if (!validSig) {
    return jsonResponse({ error: 'Invalid signature_key.' }, 403, env);
  }

  const orderId = String(payload.order_id ?? '').trim();
  const firestore = createFirestoreClient(env, deps);
  const orderDoc = await firestore.getDoc(`payment_orders/${orderId}`);
  if (!orderDoc?.data) {
    return jsonResponse({ error: 'Order not found.' }, 404, env);
  }

  const order = orderDoc.data;
  if (!amountsMatch(payload.gross_amount, order.amount)) {
    return jsonResponse({ error: 'Order amount mismatch.' }, 400, env);
  }

  const transactionStatus = String(payload.transaction_status ?? 'pending').trim();
  const fraudStatus =
    typeof payload.fraud_status === 'string' ? payload.fraud_status.trim() : null;
  const paymentType =
    typeof payload.payment_type === 'string' ? payload.payment_type.trim() : null;
  const paid = isPaidStatus(transactionStatus, fraudStatus);

  if (paid && order.fulfilled !== true) {
    await fulfillProOrder({
      firestore,
      orderId,
      order,
      statusInfo: { transactionStatus, fraudStatus, paymentType },
    });
    return jsonResponse({ ok: true, fulfilled: true }, 200, env);
  }

  await firestore.patchDoc(
    `payment_orders/${orderId}`,
    {
      transactionStatus,
      fraudStatus,
      paymentType,
      isPaid: order.isPaid === true || paid,
      updatedAt: new Date().toISOString(),
    },
    ['transactionStatus', 'fraudStatus', 'paymentType', 'isPaid', 'updatedAt'],
  );

  return jsonResponse({ ok: true, fulfilled: order.fulfilled === true }, 200, env);
}

async function handleOrderStatus(request, env, deps, url) {
  const projectId = String(env.FIREBASE_PROJECT_ID ?? '').trim();
  const serverKey = String(env.MIDTRANS_SERVER_KEY ?? '').trim();
  if (!projectId || !serverKey) {
    return jsonResponse({ error: 'Payment service is not configured yet.' }, 500, env);
  }

  const bearer = extractBearerToken(request);
  if (!bearer) {
    return jsonResponse({ error: 'Sign in required.' }, 401, env);
  }

  let authUser;
  try {
    authUser = await deps.verifyIdToken(bearer, projectId, deps.fetchFn);
  } catch {
    return jsonResponse({ error: 'Your session expired. Please sign in again.' }, 401, env);
  }

  const orderId = String(url.searchParams.get('order_id') ?? '').trim();
  if (!orderId || !/^SWOK-[A-Za-z0-9-]+$/.test(orderId)) {
    return jsonResponse({ error: 'Invalid order_id.' }, 400, env);
  }

  const firestore = createFirestoreClient(env, deps);
  const orderDoc = await firestore.getDoc(`payment_orders/${orderId}`);
  if (!orderDoc?.data) {
    return jsonResponse(
      {
        orderId,
        transactionStatus: 'not_found',
        isPaid: false,
        fulfilled: false,
      },
      200,
      env,
    );
  }

  const order = orderDoc.data;
  if (order.uid !== authUser.uid) {
    return jsonResponse({ error: 'Forbidden.' }, 403, env);
  }

  if (order.isPaid === true && order.fulfilled === true) {
    return jsonResponse(
      {
        orderId,
        transactionStatus: order.transactionStatus ?? 'settlement',
        fraudStatus: order.fraudStatus ?? null,
        paymentType: order.paymentType ?? null,
        isPaid: true,
        fulfilled: true,
      },
      200,
      env,
    );
  }

  // Fallback server-side check in case the webhook hasn't arrived yet.
  let mtRes;
  try {
    mtRes = await deps.fetchFn(midtransStatusUrl(env, orderId), {
      method: 'GET',
      headers: {
        Authorization: basicAuthHeader(serverKey),
        Accept: 'application/json',
      },
    });
  } catch {
    return jsonResponse(
      { error: "Couldn't check payment status right now. Try again shortly." },
      502,
      env,
    );
  }

  if (mtRes.status === 404) {
    return jsonResponse(
      { orderId, transactionStatus: 'not_found', isPaid: false, fulfilled: false },
      200,
      env,
    );
  }
  if (!mtRes.ok) {
    return jsonResponse(
      { error: "Couldn't read payment status right now. Please try again." },
      502,
      env,
    );
  }

  const mtData = await mtRes.json();
  if (String(mtData?.status_code ?? '') === '404') {
    return jsonResponse(
      { orderId, transactionStatus: 'not_found', isPaid: false, fulfilled: false },
      200,
      env,
    );
  }

  const transactionStatus = String(mtData?.transaction_status ?? 'pending').trim();
  const fraudStatus =
    typeof mtData?.fraud_status === 'string' ? mtData.fraud_status.trim() : null;
  const paymentType =
    typeof mtData?.payment_type === 'string' ? mtData.payment_type.trim() : null;
  const paid =
    isPaidStatus(transactionStatus, fraudStatus) &&
    amountsMatch(mtData?.gross_amount, order.amount);

  if (paid && order.fulfilled !== true) {
    await fulfillProOrder({
      firestore,
      orderId,
      order,
      statusInfo: { transactionStatus, fraudStatus, paymentType },
    });
    return jsonResponse(
      {
        orderId,
        transactionStatus,
        fraudStatus,
        paymentType,
        isPaid: true,
        fulfilled: true,
      },
      200,
      env,
    );
  }

  return jsonResponse(
    {
      orderId,
      transactionStatus,
      fraudStatus,
      paymentType,
      isPaid: order.isPaid === true || paid,
      fulfilled: order.fulfilled === true,
    },
    200,
    env,
  );
}

// ---------------------------------------------------------------------------
// Worker Entrypoint & Testable Factory
// ---------------------------------------------------------------------------

export function createHandler(overrides = {}) {
  const deps = {
    fetchFn: overrides.fetchFn ?? ((...args) => fetch(...args)),
    verifyIdToken: overrides.verifyIdToken ?? defaultVerifyFirebaseIdToken,
    getAccessToken: overrides.getAccessToken ?? getServiceAccountAccessToken,
  };

  return async function handleRequest(request, env) {
    if (request.method === 'OPTIONS') {
      return new Response(null, { status: 204, headers: corsHeaders(env) });
    }

    const url = new URL(request.url);
    const path = url.pathname.replace(/\/+$/, '') || '/';

    try {
      if (request.method === 'GET' && path === '/health') {
        return jsonResponse(
          {
            ok: true,
            mode: isProductionMode(env) ? 'production' : 'sandbox',
          },
          200,
          env,
        );
      }
      if (request.method === 'POST' && path === '/create-transaction') {
        return await handleCreateTransaction(request, env, deps);
      }
      if (request.method === 'POST' && path === '/midtrans-webhook') {
        return await handleMidtransWebhook(request, env, deps);
      }
      if (request.method === 'GET' && path === '/order-status') {
        return await handleOrderStatus(request, env, deps, url);
      }
      return jsonResponse({ error: 'Not found.' }, 404, env);
    } catch (err) {
      console.error('Worker unhandled error:', err?.message || err);
      return jsonResponse({ error: 'Internal server error.' }, 500, env);
    }
  };
}

export default {
  fetch: createHandler(),
};
