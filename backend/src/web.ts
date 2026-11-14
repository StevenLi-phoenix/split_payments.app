// 网页版账单：没装 App 的同学打开邀请链接，只读地看到谁该给谁转多少。
import { computeTotals, simplifyDebts } from './balance.ts';
import type { ExpenseData } from './balance.ts';
import type { SyncRecord } from './sync.ts';
import { escapeHtml } from './util.ts';

interface MemberData {
  name?: string;
  zelle?: string;
}

function money(cents: number, currency: string): string {
  try {
    return new Intl.NumberFormat('en-US', { style: 'currency', currency }).format(cents / 100);
  } catch {
    return `${(cents / 100).toFixed(2)} ${currency}`;
  }
}

const STYLE = `
:root{--bg:#f4f1ea;--card:#fffdf8;--ink:#1d1b16;--muted:#6f6a5f;--line:#e4dfd3;--pos:#12715b;--neg:#b4432f;--accent:#12715b}
@media(prefers-color-scheme:dark){:root{--bg:#141310;--card:#1e1c18;--ink:#f1ede3;--muted:#a09a8c;--line:#322f28;--pos:#5fd0b0;--neg:#f08a74;--accent:#5fd0b0}}
*{box-sizing:border-box}
body{margin:0;background:var(--bg);color:var(--ink);font:16px/1.5 -apple-system,BlinkMacSystemFont,"PingFang SC","Helvetica Neue",sans-serif;-webkit-text-size-adjust:100%}
main{max-width:560px;margin:0 auto;padding:28px 16px 56px}
h1{font-size:28px;line-height:1.2;margin:0 0 4px;letter-spacing:-.01em}
.sub{color:var(--muted);font-size:14px;margin:0 0 20px}
h2{font-size:13px;font-weight:600;color:var(--muted);letter-spacing:.08em;margin:28px 4px 8px}
.card{background:var(--card);border:1px solid var(--line);border-radius:16px;overflow:hidden}
.row{display:flex;align-items:center;gap:12px;padding:14px 16px;border-top:1px solid var(--line)}
.row:first-child{border-top:0}
.grow{flex:1;min-width:0}
.t{font-weight:600;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.d{color:var(--muted);font-size:13px;overflow-wrap:anywhere}
.amt{font-variant-numeric:tabular-nums;font-weight:600;white-space:nowrap}
.pos{color:var(--pos)}.neg{color:var(--neg)}
.arrow{color:var(--muted);padding:0 2px}
.empty{padding:22px 16px;color:var(--muted);text-align:center}
.cta{display:block;margin:28px 0 0;padding:14px;border-radius:14px;background:var(--accent);color:var(--bg);text-align:center;font-weight:600;text-decoration:none}
.foot{margin-top:14px;color:var(--muted);font-size:12px;text-align:center}
.zelle{display:inline-block;margin-top:2px;padding:1px 8px;border-radius:999px;border:1px solid var(--line);font-size:12px;color:var(--muted);user-select:all;-webkit-user-select:all}
`;

function page(title: string, body: string, status = 200): Response {
  const html = `<!doctype html><html lang="zh-CN"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><meta name="robots" content="noindex"><title>${escapeHtml(title)}</title><style>${STYLE}</style></head><body><main>${body}</main></body></html>`;
  return new Response(html, {
    status,
    headers: {
      'content-type': 'text/html; charset=utf-8',
      'cache-control': 'no-store',
      'content-security-policy': "default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'",
      'referrer-policy': 'no-referrer',
      'x-content-type-options': 'nosniff',
    },
  });
}

export function notFoundPage(): Response {
  return page('找不到账本', `<h1>找不到这个账本</h1><p class="sub">邀请码可能输错了，或者账本已被删除。请向发链接的同学确认。</p>`, 404);
}

export function landingPage(): Response {
  return page('拍账', `<h1>拍账</h1><p class="sub">拍小票记账，和同学 AA，最后用 Zelle 一次结清。</p>`);
}

export function ledgerPage(code: string, records: SyncRecord[], scheme: string): Response {
  const meta = (records.find((r) => r.kind === 'ledger')?.data ?? {}) as { name?: string; currency?: string };
  const currency = typeof meta.currency === 'string' && /^[A-Z]{3}$/.test(meta.currency) ? meta.currency : 'USD';
  const name = typeof meta.name === 'string' && meta.name.trim() ? meta.name.trim().slice(0, 60) : '共享账本';

  const members = new Map<string, MemberData>();
  for (const r of records) if (r.kind === 'member') members.set(r.id, (r.data ?? {}) as MemberData);
  const expenses = records.filter((r) => r.kind === 'expense').map((r) => r.data as ExpenseData);
  const nameOf = (id: string) => escapeHtml((members.get(id)?.name ?? '').trim().slice(0, 30) || '已移除的成员');

  const totals = computeTotals([...members.keys()], expenses);
  const transfers = simplifyDebts(new Map([...totals].map(([id, t]) => [id, t.net])));
  const spent = expenses.filter((e) => e.kind !== 'transfer').reduce((s, e) => s + (Number.isFinite(e.amount_cents) ? (e.amount_cents as number) : 0), 0);
  const count = expenses.filter((e) => e.kind !== 'transfer').length;

  const settle = transfers.length
    ? transfers
        .map((t) => {
          const zelle = (members.get(t.to)?.zelle ?? '').trim().slice(0, 80);
          return `<div class="row"><div class="grow"><div class="t">${nameOf(t.from)}<span class="arrow"> → </span>${nameOf(t.to)}</div>${
            zelle ? `<div class="d">Zelle <span class="zelle">${escapeHtml(zelle)}</span></div>` : ''
          }</div><div class="amt">${escapeHtml(money(t.cents, currency))}</div></div>`;
        })
        .join('')
    : `<div class="empty">已经两清，没有人需要转账。</div>`;

  const people = [...totals]
    .filter(([id]) => members.has(id))
    .sort((a, b) => b[1].net - a[1].net)
    .map(([id, t]) => {
      const cls = t.net > 0 ? 'pos' : t.net < 0 ? 'neg' : '';
      const label = t.net > 0 ? `应收 ${money(t.net, currency)}` : t.net < 0 ? `应付 ${money(-t.net, currency)}` : '已结清';
      return `<div class="row"><div class="grow"><div class="t">${nameOf(id)}</div><div class="d">付了 ${escapeHtml(money(t.paid, currency))} · 应摊 ${escapeHtml(
        money(t.owed, currency),
      )}</div></div><div class="amt ${cls}">${escapeHtml(label)}</div></div>`;
    })
    .join('');

  const recent = expenses
    .filter((e) => Number.isFinite(e.amount_cents))
    .sort((a, b) => (b.date ?? 0) - (a.date ?? 0))
    .slice(0, 40)
    .map((e) => {
      const day = e.date ? new Date(e.date).toISOString().slice(5, 10).replace('-', '/') : '';
      const isTransfer = e.kind === 'transfer';
      const to = isTransfer && e.shares?.[0] ? nameOf(e.shares[0].member_id) : '';
      const title = isTransfer ? `${nameOf(e.payer_id ?? '')}<span class="arrow"> → </span>${to} 转账` : escapeHtml((e.title ?? '').slice(0, 60) || '未命名');
      const detail = isTransfer ? day : `${day} · ${nameOf(e.payer_id ?? '')} 付`;
      return `<div class="row"><div class="grow"><div class="t">${title}</div><div class="d">${detail}</div></div><div class="amt">${escapeHtml(
        money(e.amount_cents as number, currency),
      )}</div></div>`;
    })
    .join('');

  const body = `
<h1>${escapeHtml(name)}</h1>
<p class="sub">${members.size} 人 · ${count} 笔 · 共 ${escapeHtml(money(spent, currency))}</p>
<h2>怎么结清</h2><div class="card">${settle}</div>
<h2>每个人</h2><div class="card">${people || '<div class="empty">还没有成员。</div>'}</div>
<h2>账目</h2><div class="card">${recent || '<div class="empty">还没有记账。</div>'}</div>
<a class="cta" href="${escapeHtml(scheme)}://join?code=${escapeHtml(code)}">在「拍账」App 里打开并一起记账</a>
<p class="foot">邀请码 ${escapeHtml(code)} · 此页面只读，刷新即可看到最新数据</p>`;
  return page(`${name} · 拍账`, body);
}
