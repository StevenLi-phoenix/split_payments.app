import { HttpError, ID_RE, inviteCode, log, normalizeCode } from './util.ts';

const KINDS = ['ledger', 'member', 'expense'];
const MAX_PUSH = 200;
const MAX_DATA_BYTES = 32_000;
const PULL_LIMIT = 1000;
const MAX_LEDGERS_PER_DEVICE = 200;

export interface SyncRecord {
  id: string;
  kind: string;
  data: unknown;
  updated_at: number;
  deleted: boolean;
  seq?: number;
}

interface RecordRow {
  id: string;
  kind: string;
  data: string;
  updated_at: number;
  deleted: number;
  seq: number;
}

async function requireMember(env: Env, ledgerId: string, deviceId: string): Promise<{ id: string; invite_code: string; seq: number }> {
  if (!ID_RE.test(ledgerId)) throw new HttpError(400, 'invalid_ledger_id');
  const row = await env.DB.prepare(
    `SELECT l.id, l.invite_code, l.seq FROM ledgers l JOIN ledger_devices d ON d.ledger_id = l.id AND d.device_id = ? WHERE l.id = ?`,
  )
    .bind(deviceId, ledgerId)
    .first<{ id: string; invite_code: string; seq: number }>();
  if (!row) throw new HttpError(404, 'ledger_not_found', 'ledger does not exist or this device has not joined it');
  return row;
}

/** 把本地账本登记成共享账本（幂等：同一设备重复调用返回同一个邀请码）。 */
export async function createLedger(env: Env, deviceId: string, body: unknown): Promise<{ ledger_id: string; invite_code: string; seq: number }> {
  const id = (body as { id?: unknown } | null)?.id;
  if (typeof id !== 'string' || !ID_RE.test(id)) throw new HttpError(400, 'invalid_ledger_id');
  const existing = await env.DB.prepare(`SELECT id, invite_code, seq FROM ledgers WHERE id = ?`).bind(id).first<{ id: string; invite_code: string; seq: number }>();
  if (existing) {
    const joined = await requireMember(env, id, deviceId).catch(() => null);
    if (!joined) throw new HttpError(409, 'ledger_exists', 'ledger id is taken');
    return { ledger_id: id, invite_code: existing.invite_code, seq: existing.seq };
  }
  const owned = await env.DB.prepare(`SELECT COUNT(*) AS n FROM ledger_devices WHERE device_id = ?`).bind(deviceId).first<{ n: number }>();
  if ((owned?.n ?? 0) >= MAX_LEDGERS_PER_DEVICE) throw new HttpError(429, 'too_many_ledgers');
  const now = Date.now();
  for (let attempt = 0; attempt < 5; attempt++) {
    const code = inviteCode(8);
    try {
      await env.DB.batch([
        env.DB.prepare(`INSERT INTO ledgers (id, invite_code, seq, created_by, created_at) VALUES (?, ?, 0, ?, ?)`).bind(id, code, deviceId, now),
        env.DB.prepare(`INSERT INTO ledger_devices (ledger_id, device_id, joined_at) VALUES (?, ?, ?)`).bind(id, deviceId, now),
      ]);
      log('ledger_created', { ledger: id, device: deviceId });
      return { ledger_id: id, invite_code: code, seq: 0 };
    } catch (e) {
      if (!String((e as Error).message).includes('UNIQUE')) throw e;
    }
  }
  throw new HttpError(500, 'invite_code_collision');
}

export async function joinLedger(env: Env, deviceId: string, body: unknown): Promise<{ ledger_id: string; invite_code: string }> {
  const code = normalizeCode((body as { code?: unknown } | null)?.code);
  if (code.length < 6 || code.length > 12) throw new HttpError(400, 'invalid_code');
  const ledger = await env.DB.prepare(`SELECT id, invite_code FROM ledgers WHERE invite_code = ?`).bind(code).first<{ id: string; invite_code: string }>();
  if (!ledger) throw new HttpError(404, 'code_not_found', 'no ledger with this invite code');
  await env.DB.prepare(`INSERT OR IGNORE INTO ledger_devices (ledger_id, device_id, joined_at) VALUES (?, ?, ?)`).bind(ledger.id, deviceId, Date.now()).run();
  log('ledger_joined', { ledger: ledger.id, device: deviceId });
  return { ledger_id: ledger.id, invite_code: ledger.invite_code };
}

export async function leaveLedger(env: Env, deviceId: string, ledgerId: string): Promise<void> {
  await requireMember(env, ledgerId, deviceId);
  await env.DB.prepare(`DELETE FROM ledger_devices WHERE ledger_id = ? AND device_id = ?`).bind(ledgerId, deviceId).run();
  log('ledger_left', { ledger: ledgerId, device: deviceId });
}

function validatePush(push: unknown): { id: string; kind: string; data: string; updated_at: number; deleted: number }[] {
  if (push === undefined || push === null) return [];
  if (!Array.isArray(push) || push.length > MAX_PUSH) throw new HttpError(400, 'invalid_push', `push must be an array of at most ${MAX_PUSH} records`);
  const seen = new Set<string>();
  return push.map((entry) => {
    const r = entry as Partial<SyncRecord> | null;
    if (!r || typeof r.id !== 'string' || !ID_RE.test(r.id) || seen.has(r.id)) throw new HttpError(400, 'invalid_record_id');
    seen.add(r.id);
    if (typeof r.kind !== 'string' || !KINDS.includes(r.kind)) throw new HttpError(400, 'invalid_record_kind');
    if (typeof r.updated_at !== 'number' || !Number.isSafeInteger(r.updated_at) || r.updated_at <= 0) throw new HttpError(400, 'invalid_updated_at');
    if (!r.data || typeof r.data !== 'object' || Array.isArray(r.data)) throw new HttpError(400, 'invalid_record_data');
    const data = JSON.stringify(r.data);
    if (data.length > MAX_DATA_BYTES) throw new HttpError(413, 'record_too_large');
    // 客户端时钟最多允许超前 5 分钟，避免一条“未来”的记录永远赢
    const updatedAt = Math.min(r.updated_at, Date.now() + 300_000);
    return { id: r.id, kind: r.kind, data, updated_at: updatedAt, deleted: r.deleted ? 1 : 0 };
  });
}

/**
 * 一次往返完成推和拉：先按 last-write-wins 写入本设备的改动，再返回 since 之后的全部变更。
 * 序号分配和写入放在同一个 D1 batch（事务）里，保证 seq 单调、拉取不会漏。
 */
export async function syncLedger(
  env: Env,
  deviceId: string,
  ledgerId: string,
  body: unknown,
): Promise<{ records: SyncRecord[]; seq: number; has_more: boolean; invite_code: string; accepted: number }> {
  const ledger = await requireMember(env, ledgerId, deviceId);
  const input = (body ?? {}) as { since?: unknown; push?: unknown };
  const since = typeof input.since === 'number' && Number.isSafeInteger(input.since) && input.since >= 0 ? input.since : 0;
  const push = validatePush(input.push);

  let accepted = 0;
  if (push.length > 0) {
    const n = push.length;
    const statements: D1PreparedStatement[] = [env.DB.prepare(`UPDATE ledgers SET seq = seq + ? WHERE id = ?`).bind(n, ledgerId)];
    push.forEach((r, i) => {
      statements.push(
        env.DB.prepare(
          `INSERT INTO records (ledger_id, id, kind, data, updated_at, deleted, seq, updated_by)
           VALUES (?1, ?2, ?3, ?4, ?5, ?6, (SELECT seq FROM ledgers WHERE id = ?1) - ?7, ?8)
           ON CONFLICT (ledger_id, id) DO UPDATE SET
             kind = excluded.kind, data = excluded.data, updated_at = excluded.updated_at,
             deleted = excluded.deleted, seq = excluded.seq, updated_by = excluded.updated_by
           WHERE excluded.updated_at > records.updated_at`,
        ).bind(ledgerId, r.id, r.kind, r.data, r.updated_at, r.deleted, n - 1 - i, deviceId),
      );
    });
    const results = await env.DB.batch(statements);
    accepted = results.slice(1).reduce((sum, res) => sum + (res.meta.changes ?? 0), 0);
  }

  const rows = await env.DB.prepare(`SELECT id, kind, data, updated_at, deleted, seq FROM records WHERE ledger_id = ? AND seq > ? ORDER BY seq LIMIT ?`)
    .bind(ledgerId, since, PULL_LIMIT + 1)
    .all<RecordRow>();
  const hasMore = rows.results.length > PULL_LIMIT;
  const page = rows.results.slice(0, PULL_LIMIT);
  const head = await env.DB.prepare(`SELECT seq FROM ledgers WHERE id = ?`).bind(ledgerId).first<{ seq: number }>();
  const seq = hasMore ? page[page.length - 1].seq : (head?.seq ?? ledger.seq);
  if (push.length > 0 || page.length > 0) {
    log('sync', { ledger: ledgerId, device: deviceId, since, pushed: push.length, accepted, pulled: page.length, seq });
  }
  return {
    records: page.map((r) => ({ id: r.id, kind: r.kind, data: safeParse(r.data), updated_at: r.updated_at, deleted: r.deleted === 1, seq: r.seq })),
    seq,
    has_more: hasMore,
    invite_code: ledger.invite_code,
    accepted,
  };
}

function safeParse(text: string): unknown {
  try {
    return JSON.parse(text);
  } catch {
    return {};
  }
}

/** 网页版账单用：按邀请码读出账本的全部有效记录。 */
export async function loadLedgerByCode(env: Env, rawCode: string): Promise<{ id: string; code: string; records: SyncRecord[] } | null> {
  const code = normalizeCode(rawCode);
  if (code.length < 6 || code.length > 12) return null;
  const ledger = await env.DB.prepare(`SELECT id, invite_code FROM ledgers WHERE invite_code = ?`).bind(code).first<{ id: string; invite_code: string }>();
  if (!ledger) return null;
  const rows = await env.DB.prepare(`SELECT id, kind, data, updated_at, deleted, seq FROM records WHERE ledger_id = ? AND deleted = 0 ORDER BY seq LIMIT 5000`)
    .bind(ledger.id)
    .all<RecordRow>();
  return {
    id: ledger.id,
    code: ledger.invite_code,
    records: rows.results.map((r) => ({ id: r.id, kind: r.kind, data: safeParse(r.data), updated_at: r.updated_at, deleted: false, seq: r.seq })),
  };
}
