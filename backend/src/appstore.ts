// StoreKit 2 交易 JWS 校验：x5c 证书链 → Apple Root CA G3（按指纹钉死）→ ES256 签名。
// 只依赖 WebCrypto，Workers 和 Node 都能跑。
import { b64ToBytes, b64urlToBytes, sha256Hex } from './util.ts';
import type { Bytes } from './util.ts';

/** Apple Root CA - G3 的 SHA-256 指纹（由系统钥匙串里的证书算出，见 test/appstore.test.ts）。 */
export const APPLE_ROOT_G3_SHA256 = '63343abfb89a6a03ebb57e9b3f5fa7be7c4f5c756f3017b3a8c488c3653e9179';

// Apple 在 App Store 签名证书上打的标记扩展
const OID_LEAF_MARKER = [0x06, 0x0a, 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x63, 0x64, 0x06, 0x0b, 0x01]; // 1.2.840.113635.100.6.11.1
const OID_INTERMEDIATE_MARKER = [0x06, 0x0a, 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x63, 0x64, 0x06, 0x02, 0x01]; // 1.2.840.113635.100.6.2.1

const CURVES: Record<string, { name: string; size: number }> = {
  '1.2.840.10045.3.1.7': { name: 'P-256', size: 32 },
  '1.3.132.0.34': { name: 'P-384', size: 48 },
};
const SIG_HASH: Record<string, string> = {
  '1.2.840.10045.4.3.2': 'SHA-256',
  '1.2.840.10045.4.3.3': 'SHA-384',
};

export class JwsError extends Error {}

interface Tlv {
  tag: number;
  start: number; // 整个 TLV 的起点
  body: number; // 内容起点
  end: number; // 内容终点（不含）
}

function readTlv(buf: Bytes, pos: number): Tlv {
  if (pos + 2 > buf.length) throw new JwsError('der: truncated');
  const tag = buf[pos];
  let len = buf[pos + 1];
  let body = pos + 2;
  if (len & 0x80) {
    const n = len & 0x7f;
    if (n === 0 || n > 4 || body + n > buf.length) throw new JwsError('der: bad length');
    len = 0;
    for (let i = 0; i < n; i++) len = len * 256 + buf[body + i];
    body += n;
  }
  const end = body + len;
  if (end > buf.length) throw new JwsError('der: overrun');
  return { tag, start: pos, body, end };
}

function children(buf: Bytes, parent: Tlv): Tlv[] {
  const out: Tlv[] = [];
  let pos = parent.body;
  while (pos < parent.end) {
    const tlv = readTlv(buf, pos);
    out.push(tlv);
    pos = tlv.end;
  }
  return out;
}

function decodeOid(buf: Bytes, tlv: Tlv): string {
  if (tlv.tag !== 0x06) throw new JwsError('der: expected OID');
  const parts: number[] = [];
  let value = 0;
  for (let i = tlv.body; i < tlv.end; i++) {
    value = value * 128 + (buf[i] & 0x7f);
    if (!(buf[i] & 0x80)) {
      if (parts.length === 0) parts.push(Math.min(2, Math.floor(value / 40)), value - 40 * Math.min(2, Math.floor(value / 40)));
      else parts.push(value);
      value = 0;
    }
  }
  return parts.join('.');
}

function decodeTime(buf: Bytes, tlv: Tlv): number {
  const s = new TextDecoder().decode(buf.subarray(tlv.body, tlv.end));
  let m: RegExpExecArray | null;
  if (tlv.tag === 0x17 && (m = /^(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})Z$/.exec(s))) {
    const yy = Number(m[1]);
    return Date.UTC(yy < 50 ? 2000 + yy : 1900 + yy, Number(m[2]) - 1, Number(m[3]), Number(m[4]), Number(m[5]), Number(m[6]));
  }
  if (tlv.tag === 0x18 && (m = /^(\d{4})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})Z$/.exec(s))) {
    return Date.UTC(Number(m[1]), Number(m[2]) - 1, Number(m[3]), Number(m[4]), Number(m[5]), Number(m[6]));
  }
  throw new JwsError('der: bad time');
}

export interface ParsedCert {
  raw: Bytes;
  tbs: Bytes;
  sigHash: string;
  sigDer: Bytes;
  spki: Bytes;
  curve: { name: string; size: number };
  notBefore: number;
  notAfter: number;
}

export function parseCert(der: Bytes): ParsedCert {
  const cert = readTlv(der, 0);
  if (cert.tag !== 0x30) throw new JwsError('cert: not a sequence');
  const [tbs, sigAlg, sigValue] = children(der, cert);
  if (!tbs || !sigAlg || !sigValue || tbs.tag !== 0x30 || sigValue.tag !== 0x03) throw new JwsError('cert: bad structure');
  const sigHash = SIG_HASH[decodeOid(der, children(der, sigAlg)[0])];
  if (!sigHash) throw new JwsError('cert: unsupported signature algorithm');

  const fields = children(der, tbs);
  const base = fields[0]?.tag === 0xa0 ? 1 : 0; // 可选的 [0] version
  const validity = fields[base + 3];
  const spki = fields[base + 5];
  if (!validity || !spki || validity.tag !== 0x30 || spki.tag !== 0x30) throw new JwsError('cert: bad tbs');
  const [notBefore, notAfter] = children(der, validity);
  const spkiAlg = children(der, children(der, spki)[0]);
  if (decodeOid(der, spkiAlg[0]) !== '1.2.840.10045.2.1') throw new JwsError('cert: not an EC key');
  const curve = CURVES[decodeOid(der, spkiAlg[1])];
  if (!curve) throw new JwsError('cert: unsupported curve');

  return {
    raw: der,
    tbs: der.subarray(tbs.start, tbs.end),
    sigHash,
    sigDer: der.subarray(sigValue.body + 1, sigValue.end), // 跳过 BIT STRING 的 unused-bits 字节
    spki: der.subarray(spki.start, spki.end),
    curve,
    notBefore: decodeTime(der, notBefore),
    notAfter: decodeTime(der, notAfter),
  };
}

/** DER 的 ECDSA-Sig-Value → WebCrypto 要的定长 r||s。 */
export function ecdsaDerToRaw(der: Bytes, size: number): Bytes {
  const seq = readTlv(der, 0);
  const [r, s] = children(der, seq);
  if (seq.tag !== 0x30 || !r || !s || r.tag !== 0x02 || s.tag !== 0x02) throw new JwsError('sig: bad encoding');
  const out = new Uint8Array(size * 2);
  const put = (tlv: Tlv, offset: number) => {
    let start = tlv.body;
    while (start < tlv.end - 1 && der[start] === 0) start++;
    const len = tlv.end - start;
    if (len > size) throw new JwsError('sig: integer too large');
    out.set(der.subarray(start, tlv.end), offset + size - len);
  };
  put(r, 0);
  put(s, size);
  return out;
}

async function importKey(cert: ParsedCert): Promise<CryptoKey> {
  return crypto.subtle.importKey('spki', cert.spki, { name: 'ECDSA', namedCurve: cert.curve.name }, false, ['verify']);
}

async function signedBy(child: ParsedCert, parent: ParsedCert): Promise<boolean> {
  const key = await importKey(parent);
  const sig = ecdsaDerToRaw(child.sigDer, parent.curve.size);
  return crypto.subtle.verify({ name: 'ECDSA', hash: child.sigHash }, key, sig, child.tbs);
}

function includesBytes(haystack: Bytes, needle: number[]): boolean {
  outer: for (let i = 0; i <= haystack.length - needle.length; i++) {
    for (let j = 0; j < needle.length; j++) if (haystack[i + j] !== needle[j]) continue outer;
    return true;
  }
  return false;
}

export interface TransactionPayload {
  bundleId?: string;
  productId?: string;
  transactionId?: string;
  originalTransactionId?: string;
  purchaseDate?: number;
  expiresDate?: number;
  revocationDate?: number;
  signedDate?: number;
  environment?: string;
  type?: string;
}

export interface VerifyOptions {
  /** 允许的根证书 SHA-256 指纹（hex）。默认只认 Apple Root CA G3。 */
  rootFingerprints?: string[];
  now?: number;
}

/** 校验一条 StoreKit 2 交易 JWS，返回可信的 payload；任何一步不过都抛 JwsError。 */
export async function verifyTransactionJws(jws: string, options: VerifyOptions = {}): Promise<TransactionPayload> {
  const parts = jws.split('.');
  if (parts.length !== 3) throw new JwsError('jws: not compact');
  let header: { alg?: string; x5c?: unknown };
  try {
    header = JSON.parse(new TextDecoder().decode(b64urlToBytes(parts[0])));
  } catch {
    throw new JwsError('jws: bad header');
  }
  if (header.alg !== 'ES256') throw new JwsError('jws: alg must be ES256');
  if (!Array.isArray(header.x5c) || header.x5c.length !== 3 || header.x5c.some((c) => typeof c !== 'string')) {
    throw new JwsError('jws: x5c must have 3 certs');
  }
  let leaf: ParsedCert, intermediate: ParsedCert, root: ParsedCert;
  try {
    [leaf, intermediate, root] = (header.x5c as string[]).map((c) => parseCert(b64ToBytes(c)));
  } catch (e) {
    throw e instanceof JwsError ? e : new JwsError('jws: bad certificate');
  }

  const allowedRoots = options.rootFingerprints ?? [APPLE_ROOT_G3_SHA256];
  if (!allowedRoots.includes(await sha256Hex(root.raw))) throw new JwsError('chain: untrusted root');
  if (!(await signedBy(intermediate, root))) throw new JwsError('chain: intermediate not signed by root');
  if (!(await signedBy(leaf, intermediate))) throw new JwsError('chain: leaf not signed by intermediate');
  if (!includesBytes(leaf.raw, OID_LEAF_MARKER)) throw new JwsError('chain: leaf is not an App Store signing cert');
  if (!includesBytes(intermediate.raw, OID_INTERMEDIATE_MARKER)) throw new JwsError('chain: intermediate is not an Apple WWDR cert');

  if (leaf.curve.name !== 'P-256') throw new JwsError('jws: leaf key must be P-256');
  const signature = b64urlToBytes(parts[2]);
  if (signature.length !== 64) throw new JwsError('jws: bad signature length');
  const ok = await crypto.subtle.verify(
    { name: 'ECDSA', hash: 'SHA-256' },
    await importKey(leaf),
    signature,
    new TextEncoder().encode(`${parts[0]}.${parts[1]}`),
  );
  if (!ok) throw new JwsError('jws: signature mismatch');

  let payload: TransactionPayload;
  try {
    payload = JSON.parse(new TextDecoder().decode(b64urlToBytes(parts[1])));
  } catch {
    throw new JwsError('jws: bad payload');
  }
  // 证书有效期按签名时刻算（设备可能缓存了旧的 JWS）
  const at = typeof payload.signedDate === 'number' ? payload.signedDate : (options.now ?? Date.now());
  for (const cert of [leaf, intermediate, root]) {
    if (at < cert.notBefore || at > cert.notAfter) throw new JwsError('chain: certificate not valid at signing time');
  }
  return payload;
}

export interface Entitlement {
  productId: string;
  expiresAt: number | null; // null = 永久
  originalTransactionId: string;
  environment: string;
}

/** payload 可信之后的业务判断：是不是本 App 的、有效的 Pro 权益。 */
export function entitlementFrom(payload: TransactionPayload, bundleId: string, productIds: string[], now = Date.now()): Entitlement | null {
  if (payload.bundleId !== bundleId) return null;
  if (!payload.productId || !productIds.includes(payload.productId)) return null;
  if (payload.revocationDate) return null;
  if (typeof payload.expiresDate === 'number' && payload.expiresDate <= now) return null;
  const original = payload.originalTransactionId ?? payload.transactionId;
  if (!original) return null;
  return {
    productId: payload.productId,
    expiresAt: typeof payload.expiresDate === 'number' ? payload.expiresDate : null,
    originalTransactionId: String(original),
    environment: payload.environment ?? 'unknown',
  };
}
