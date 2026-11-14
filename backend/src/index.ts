import { entitlementFrom, JwsError, verifyTransactionJws } from './appstore.ts';
import { parseReceipt, quotaFor } from './receipts.ts';
import type { DeviceRow } from './receipts.ts';
import { createLedger, joinLedger, leaveLedger, loadLedgerByCode, syncLedger } from './sync.ts';
import { HttpError, json, log, randomToken, safeEqual, sha256Hex } from './util.ts';
import { landingPage, ledgerPage, notFoundPage, privacyPage } from './web.ts';

const MAX_BODY_BYTES = 12_000_000;
const MAX_DEVICES_PER_IP_PER_DAY = 20;
const MAX_DEVICES_PER_SUBSCRIPTION = 5;

async function readJson(request: Request): Promise<unknown> {
  const length = Number(request.headers.get('content-length') ?? '0');
  if (length > MAX_BODY_BYTES) throw new HttpError(413, 'body_too_large');
  const text = await request.text();
  if (text.length > MAX_BODY_BYTES) throw new HttpError(413, 'body_too_large');
  if (!text) return {};
  try {
    return JSON.parse(text);
  } catch {
    throw new HttpError(400, 'invalid_json');
  }
}

async function registerDevice(env: Env, request: Request): Promise<Response> {
  const body = (await readJson(request)) as { name?: unknown };
  const ip = request.headers.get('cf-connecting-ip') ?? 'unknown';
  const ipHash = (await sha256Hex(`splitpay-ip:${ip}`)).slice(0, 32);
  const now = Date.now();
  const recent = await env.DB.prepare(`SELECT COUNT(*) AS n FROM devices WHERE ip_hash = ? AND created_at > ?`).bind(ipHash, now - 86_400_000).first<{ n: number }>();
  if ((recent?.n ?? 0) >= MAX_DEVICES_PER_IP_PER_DAY) throw new HttpError(429, 'too_many_devices', 'too many registrations from this network today');
  const id = crypto.randomUUID();
  const secret = randomToken(32);
  const name = typeof body.name === 'string' ? body.name.slice(0, 60) : null;
  await env.DB.prepare(`INSERT INTO devices (id, token_hash, name, created_at, last_seen_at, ip_hash) VALUES (?, ?, ?, ?, ?, ?)`)
    .bind(id, await sha256Hex(secret), name, now, now, ipHash)
    .run();
  log('device_registered', { device: id });
  return json({ device_id: id, token: `${id}.${secret}` }, 201);
}

async function authenticate(env: Env, request: Request, ctx: ExecutionContext): Promise<DeviceRow> {
  const header = request.headers.get('authorization') ?? '';
  const match = /^Bearer ([0-9a-fA-F-]{36})\.([A-Za-z0-9_-]{20,100})$/.exec(header);
  if (!match) throw new HttpError(401, 'unauthorized');
  const device = await env.DB.prepare(
    `SELECT id, token_hash, last_seen_at, pro_product, pro_expires_at, pro_original_tx, plan_override FROM devices WHERE id = ?`,
  )
    .bind(match[1].toLowerCase())
    .first<DeviceRow>();
  if (!device || !safeEqual(device.token_hash, await sha256Hex(match[2]))) throw new HttpError(401, 'unauthorized');
  const now = Date.now();
  if (!device.last_seen_at || now - device.last_seen_at > 3_600_000) {
    ctx.waitUntil(env.DB.prepare(`UPDATE devices SET last_seen_at = ? WHERE id = ?`).bind(now, device.id).run());
  }
  return device;
}

/** 客户端把 StoreKit 的交易 JWS 发上来，服务端验签后记下 Pro 到期时间。 */
async function updateEntitlement(env: Env, device: DeviceRow, body: unknown): Promise<Response> {
  const list = (body as { transactions?: unknown } | null)?.transactions;
  if (!Array.isArray(list) || list.length > 10 || list.some((t) => typeof t !== 'string' || t.length > 20_000)) {
    throw new HttpError(400, 'invalid_transactions');
  }
  const productIds = env.PRO_PRODUCT_IDS.split(',').map((s) => s.trim()).filter(Boolean);
  const now = Date.now();
  let best: ReturnType<typeof entitlementFrom> = null;
  const rejected: string[] = [];
  for (const jws of list as string[]) {
    try {
      const payload = await verifyTransactionJws(jws, { now });
      const ent = entitlementFrom(payload, env.BUNDLE_ID, productIds, now);
      if (!ent) {
        rejected.push('not_entitled');
        continue;
      }
      if (!best || (ent.expiresAt ?? Infinity) > (best.expiresAt ?? Infinity)) best = ent;
    } catch (e) {
      rejected.push(e instanceof JwsError ? e.message : 'verify_failed');
    }
  }
  if (best) {
    const others = await env.DB.prepare(`SELECT COUNT(*) AS n FROM devices WHERE pro_original_tx = ? AND id != ?`).bind(best.originalTransactionId, device.id).first<{ n: number }>();
    if ((others?.n ?? 0) >= MAX_DEVICES_PER_SUBSCRIPTION) throw new HttpError(409, 'subscription_device_limit');
    await env.DB.prepare(`UPDATE devices SET pro_product = ?, pro_expires_at = ?, pro_original_tx = ? WHERE id = ?`)
      .bind(best.productId, best.expiresAt, best.originalTransactionId, device.id)
      .run();
    device.pro_product = best.productId;
    device.pro_expires_at = best.expiresAt;
    log('entitlement_granted', { device: device.id, product: best.productId, expires: best.expiresAt, env: best.environment });
  } else {
    if (device.pro_product) {
      await env.DB.prepare(`UPDATE devices SET pro_product = NULL, pro_expires_at = NULL, pro_original_tx = NULL WHERE id = ?`).bind(device.id).run();
      device.pro_product = null;
      device.pro_expires_at = null;
    }
    if (rejected.length) log('entitlement_rejected', { device: device.id, reasons: rejected });
  }
  return json({ quota: await quotaFor(env, device, now), rejected });
}

async function route(request: Request, env: Env, ctx: ExecutionContext): Promise<{ response: Response; device?: string }> {
  const url = new URL(request.url);
  const path = url.pathname.replace(/\/+$/, '') || '/';
  const method = request.method;

  if (method === 'GET') {
    if (path === '/') return { response: landingPage() };
    if (path === '/privacy') return { response: privacyPage() };
    if (path === '/health') return { response: json({ ok: true, llm: Boolean(env.LLM_API_KEY) }) };
    const web = /^\/j\/([A-Za-z0-9-]{4,16})$/.exec(path);
    if (web) {
      const ledger = await loadLedgerByCode(env, web[1]);
      return { response: ledger ? ledgerPage(ledger.code, ledger.records, env.APP_SCHEME) : notFoundPage() };
    }
  }
  if (!path.startsWith('/v1/')) throw new HttpError(404, 'not_found');

  if (method === 'POST' && path === '/v1/devices') return { response: await registerDevice(env, request) };

  const device = await authenticate(env, request, ctx);
  const done = (response: Response) => ({ response, device: device.id });

  if (method === 'GET' && path === '/v1/me') return done(json({ device_id: device.id, quota: await quotaFor(env, device) }));
  if (method === 'POST' && path === '/v1/entitlement') return done(await updateEntitlement(env, device, await readJson(request)));
  if (method === 'POST' && path === '/v1/receipts/parse') return done(json(await parseReceipt(env, device, await readJson(request))));
  if (method === 'POST' && path === '/v1/ledgers') return done(json(await createLedger(env, device.id, await readJson(request)), 201));
  if (method === 'POST' && path === '/v1/ledgers/join') return done(json(await joinLedger(env, device.id, await readJson(request))));

  const ledger = /^\/v1\/ledgers\/([A-Za-z0-9-]{8,64})\/(sync|membership)$/.exec(path);
  if (ledger && ledger[2] === 'sync' && method === 'POST') return done(json(await syncLedger(env, device.id, ledger[1], await readJson(request))));
  if (ledger && ledger[2] === 'membership' && method === 'DELETE') {
    await leaveLedger(env, device.id, ledger[1]);
    return done(new Response(null, { status: 204 }));
  }
  throw new HttpError(404, 'not_found');
}

export default {
  async fetch(request: Request, env: Env, ctx: ExecutionContext): Promise<Response> {
    const started = Date.now();
    const path = new URL(request.url).pathname;
    let response: Response;
    let device: string | undefined;
    let errorCode: string | undefined;
    try {
      ({ response, device } = await route(request, env, ctx));
    } catch (e) {
      if (e instanceof HttpError) {
        errorCode = e.code;
        response = json({ error: { code: e.code, message: e.message, ...e.extra } }, e.status);
      } else {
        errorCode = 'internal_error';
        log('unhandled_error', { path, error: String((e as Error)?.stack ?? e).slice(0, 2000) });
        response = json({ error: { code: 'internal_error', message: 'internal error' } }, 500);
      }
    }
    // 邀请码在路径里，日志里打码
    log('request', { method: request.method, path: path.replace(/^\/j\/.*/, '/j/*'), status: response.status, ms: Date.now() - started, device, error: errorCode });
    return response;
  },
};
