import assert from 'node:assert/strict';
import { createPrivateKey, sign } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { APPLE_ROOT_G3_SHA256, entitlementFrom, JwsError, parseCert, verifyTransactionJws } from '../src/appstore.ts';
import { b64ToBytes, bytesToB64url, sha256Hex } from '../src/util.ts';

const chain = JSON.parse(readFileSync(new URL('./fixtures/chain.json', import.meta.url), 'utf8')) as Record<string, string>;
const testRoot = await sha256Hex(b64ToBytes(chain.root));
const opts = { rootFingerprints: [testRoot] };
const b64url = (obj: unknown) => bytesToB64url(new TextEncoder().encode(JSON.stringify(obj)));

function makeJws(payload: Record<string, unknown>, x5c = [chain.leaf, chain.intermediate, chain.root], alg = 'ES256'): string {
  const signingInput = `${b64url({ alg, x5c })}.${b64url(payload)}`;
  const key = createPrivateKey(chain.leaf_private_key_pkcs8_pem);
  const signature = sign('sha256', Buffer.from(signingInput), { key, dsaEncoding: 'ieee-p1363' });
  return `${signingInput}.${bytesToB64url(new Uint8Array(signature))}`;
}

const payload = {
  bundleId: 'app.lishuyu.splitpay',
  productId: 'app.lishuyu.splitpay.pro.monthly',
  transactionId: '2000000123',
  originalTransactionId: '2000000100',
  expiresDate: Date.now() + 86_400_000,
  signedDate: Date.now(),
  environment: 'Sandbox',
};

test('parseCert reads curve, validity and signature hash', () => {
  const leaf = parseCert(b64ToBytes(chain.leaf));
  assert.equal(leaf.curve.name, 'P-256');
  assert.equal(leaf.sigHash, 'SHA-384');
  assert.ok(leaf.notBefore < Date.now() && leaf.notAfter > Date.now());
  assert.equal(parseCert(b64ToBytes(chain.root)).curve.name, 'P-384');
});

test('a correctly signed JWS verifies and yields the payload', async () => {
  const out = await verifyTransactionJws(makeJws(payload), opts);
  assert.equal(out.productId, payload.productId);
  assert.equal(out.originalTransactionId, '2000000100');
});

test('the default trust anchor is Apple Root CA G3, so a test chain is rejected', async () => {
  assert.equal(APPLE_ROOT_G3_SHA256.length, 64);
  await assert.rejects(verifyTransactionJws(makeJws(payload)), /untrusted root/);
});

test('a tampered payload fails the signature check', async () => {
  const [h, , s] = makeJws(payload).split('.');
  const forged = `${h}.${b64url({ ...payload, expiresDate: Date.now() + 10 * 365 * 86_400_000 })}.${s}`;
  await assert.rejects(verifyTransactionJws(forged, opts), /signature mismatch/);
});

test('a leaf that is not signed by the intermediate is rejected', async () => {
  // 把 intermediate 换成 root：leaf 的签发者对不上
  await assert.rejects(verifyTransactionJws(makeJws(payload, [chain.leaf, chain.root, chain.root]), opts), JwsError);
});

test('a leaf without the App Store marker extension is rejected', async () => {
  await assert.rejects(verifyTransactionJws(makeJws(payload, [chain.leaf_without_marker, chain.intermediate, chain.root]), opts), /not an App Store signing cert/);
});

test('alg other than ES256 and malformed input are rejected', async () => {
  await assert.rejects(verifyTransactionJws(makeJws(payload, undefined, 'none'), opts), /ES256/);
  await assert.rejects(verifyTransactionJws('a.b', opts), /not compact/);
  await assert.rejects(verifyTransactionJws(makeJws(payload, [chain.leaf, chain.intermediate]), opts), /3 certs/);
  await assert.rejects(verifyTransactionJws(makeJws(payload, ['AAAA', chain.intermediate, chain.root]), opts), JwsError);
});

test('a JWS signed outside the certificate validity window is rejected', async () => {
  await assert.rejects(verifyTransactionJws(makeJws({ ...payload, signedDate: Date.UTC(2001, 0, 1) }), opts), /not valid at signing time/);
});

test('entitlementFrom applies bundle, product, expiry and revocation rules', () => {
  const ids = ['app.lishuyu.splitpay.pro.monthly', 'app.lishuyu.splitpay.pro.yearly'];
  const bundle = 'app.lishuyu.splitpay';
  assert.deepEqual(entitlementFrom(payload, bundle, ids), {
    productId: payload.productId,
    expiresAt: payload.expiresDate,
    originalTransactionId: '2000000100',
    environment: 'Sandbox',
  });
  assert.equal(entitlementFrom({ ...payload, bundleId: 'com.other.app' }, bundle, ids), null);
  assert.equal(entitlementFrom({ ...payload, productId: 'something.else' }, bundle, ids), null);
  assert.equal(entitlementFrom({ ...payload, expiresDate: Date.now() - 1 }, bundle, ids), null);
  assert.equal(entitlementFrom({ ...payload, revocationDate: Date.now() }, bundle, ids), null);
});
