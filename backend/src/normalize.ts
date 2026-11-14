// LLM 输出不可信：这里把它清洗成固定形状、金额转成整数分。

export interface ReceiptItem {
  name: string;
  quantity: number;
  total_cents: number;
}

export interface ParsedReceipt {
  merchant: string;
  date: string | null;
  currency: string;
  items: ReceiptItem[];
  items_sum_cents: number;
  subtotal_cents: number | null;
  tax_cents: number;
  tip_cents: number;
  discount_cents: number;
  total_cents: number;
  category: string;
}

export const CATEGORIES = ['food', 'groceries', 'transport', 'lodging', 'shopping', 'entertainment', 'utilities', 'other'];
const MAX_CENTS = 100_000_000_00;
const MAX_ITEMS = 150;

/** 从模型回复里取出 JSON 对象：容忍 ```json 围栏和前后闲话。 */
export function extractJson(text: string): unknown {
  const trimmed = text.trim();
  const start = trimmed.indexOf('{');
  const end = trimmed.lastIndexOf('}');
  if (start < 0 || end <= start) return null;
  try {
    return JSON.parse(trimmed.slice(start, end + 1));
  } catch {
    return null;
  }
}

/** 数字或 "$1,234.56" 这样的字符串 → 整数分；无法识别返回 null。 */
export function toCents(value: unknown): number | null {
  let n: number;
  if (typeof value === 'number') n = value;
  else if (typeof value === 'string') {
    const cleaned = value.replace(/[^0-9.\-]/g, '');
    if (!cleaned || cleaned === '-' || cleaned === '.') return null;
    n = Number(cleaned);
  } else return null;
  if (!Number.isFinite(n)) return null;
  const cents = Math.round(n * 100);
  if (Math.abs(cents) > MAX_CENTS) return null;
  return cents;
}

function cleanText(value: unknown, max: number): string {
  if (typeof value !== 'string') return '';
  // 去控制字符，压缩空白
  return value.replace(/[\u0000-\u001f\u007f]/g, ' ').replace(/\s+/g, ' ').trim().slice(0, max);
}

function cleanDate(value: unknown): string | null {
  if (typeof value !== 'string') return null;
  const m = /^(\d{4})-(\d{2})-(\d{2})/.exec(value.trim());
  if (!m) return null;
  const [y, mo, d] = [Number(m[1]), Number(m[2]), Number(m[3])];
  if (y < 2000 || y > 2100 || mo < 1 || mo > 12 || d < 1 || d > 31) return null;
  const date = new Date(Date.UTC(y, mo - 1, d));
  if (date.getUTCMonth() !== mo - 1) return null;
  return `${m[1]}-${m[2]}-${m[3]}`;
}

function cleanCurrency(value: unknown, hint: string): string {
  const s = typeof value === 'string' ? value.trim().toUpperCase() : '';
  if (/^[A-Z]{3}$/.test(s)) return s;
  return /^[A-Z]{3}$/.test(hint) ? hint : 'USD';
}

/** 返回 null 表示“不是小票 / 读不出来”。 */
export function normalizeReceipt(raw: unknown, currencyHint = 'USD'): ParsedReceipt | null {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) return null;
  const r = raw as Record<string, unknown>;
  if (r.is_receipt === false) return null;

  const items: ReceiptItem[] = [];
  if (Array.isArray(r.items)) {
    for (const entry of r.items.slice(0, MAX_ITEMS)) {
      if (!entry || typeof entry !== 'object') continue;
      const e = entry as Record<string, unknown>;
      const name = cleanText(e.name, 80);
      const total = toCents(e.total ?? e.price ?? e.amount);
      if (!name || total === null || total === 0) continue;
      const q = typeof e.quantity === 'number' && Number.isFinite(e.quantity) && e.quantity > 0 && e.quantity < 10000 ? e.quantity : 1;
      items.push({ name, quantity: Math.round(q * 1000) / 1000, total_cents: total });
    }
  }
  const itemsSum = items.reduce((s, i) => s + i.total_cents, 0);
  const subtotal = toCents(r.subtotal);
  const tax = Math.max(0, toCents(r.tax) ?? 0);
  const tip = Math.max(0, toCents(r.tip) ?? 0);
  const discount = Math.abs(toCents(r.discount) ?? 0);
  let total = toCents(r.total);
  if (total === null || total <= 0) {
    const base = subtotal ?? itemsSum;
    total = base + tax + tip - (subtotal === null ? discount : 0);
  }
  if (total <= 0 && items.length === 0) return null;

  const category = typeof r.category === 'string' && CATEGORIES.includes(r.category) ? r.category : 'other';
  return {
    merchant: cleanText(r.merchant, 60),
    date: cleanDate(r.date),
    currency: cleanCurrency(r.currency, currencyHint),
    items,
    items_sum_cents: itemsSum,
    subtotal_cents: subtotal,
    tax_cents: tax,
    tip_cents: tip,
    discount_cents: discount,
    total_cents: Math.max(0, total),
    category,
  };
}
