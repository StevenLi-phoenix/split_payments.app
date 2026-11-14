import assert from 'node:assert/strict';
import { test } from 'node:test';
import { computeTotals, simplifyDebts } from '../src/balance.ts';
import { extractJson, normalizeReceipt, toCents } from '../src/normalize.ts';
import { escapeHtml, inviteCode, monthKey, nextMonthStart, normalizeCode } from '../src/util.ts';
import { ledgerPage } from '../src/web.ts';

test('toCents handles numbers, formatted strings and junk', () => {
  assert.equal(toCents(3.99), 399);
  assert.equal(toCents('$1,234.56'), 123456);
  assert.equal(toCents('7.98 USD'), 798);
  assert.equal(toCents(0.1 + 0.2), 30);
  assert.equal(toCents('abc'), null);
  assert.equal(toCents(null), null);
  assert.equal(toCents(Infinity), null);
  assert.equal(toCents(1e15), null);
});

test('extractJson tolerates fences and chatter', () => {
  assert.deepEqual(extractJson('```json\n{"a":1}\n```'), { a: 1 });
  assert.deepEqual(extractJson('Sure! {"a":{"b":2}} hope it helps'), { a: { b: 2 } });
  assert.equal(extractJson('no json here'), null);
  assert.equal(extractJson('{broken'), null);
});

test('normalizeReceipt converts a model reply into cents and a fixed shape', () => {
  const r = normalizeReceipt(
    {
      is_receipt: true,
      merchant: "  Trader\nJoe's ",
      date: '2026-11-12',
      currency: 'usd',
      items: [
        { name: 'ORG BANANAS', quantity: 1, total: 1.29 },
        { name: 'GREEK YOGURT', quantity: 2, total: '7.98' },
        { name: '', total: 5 },
        { name: 'FREE THING', total: 0 },
        'garbage',
      ],
      subtotal: 9.27,
      tax: 0.82,
      total: 10.09,
      category: 'groceries',
    },
    'USD',
  );
  assert.ok(r);
  assert.equal(r.merchant, "Trader Joe's");
  assert.equal(r.currency, 'USD');
  assert.equal(r.items.length, 2);
  assert.equal(r.items_sum_cents, 927);
  assert.equal(r.tax_cents, 82);
  assert.equal(r.total_cents, 1009);
  assert.equal(r.category, 'groceries');
});

test('normalizeReceipt fills a missing total and rejects non-receipts', () => {
  const r = normalizeReceipt({ items: [{ name: 'A', total: 10 }], tax: 1, tip: 2, date: '2026-13-40', category: 'weird' });
  assert.ok(r);
  assert.equal(r.total_cents, 1300);
  assert.equal(r.date, null);
  assert.equal(r.category, 'other');
  assert.equal(normalizeReceipt({ is_receipt: false }), null);
  assert.equal(normalizeReceipt({ items: [] }), null);
  assert.equal(normalizeReceipt('text'), null);
  assert.equal(normalizeReceipt(null), null);
});

test('normalizeReceipt caps item count and string length', () => {
  const items = Array.from({ length: 400 }, (_, i) => ({ name: 'x'.repeat(300) + i, total: 1 }));
  const r = normalizeReceipt({ items, total: 400 });
  assert.ok(r);
  assert.equal(r.items.length, 150);
  assert.equal(r.items[0].name.length, 80);
});

test('computeTotals: payer is credited, sharers are debited, transfers settle', () => {
  const totals = computeTotals(
    ['a', 'b', 'c'],
    [
      { kind: 'expense', amount_cents: 3000, payer_id: 'a', shares: [{ member_id: 'a', cents: 1000 }, { member_id: 'b', cents: 1000 }, { member_id: 'c', cents: 1000 }] },
      { kind: 'expense', amount_cents: 900, payer_id: 'b', shares: [{ member_id: 'a', cents: 450 }, { member_id: 'b', cents: 450 }] },
      { kind: 'transfer', amount_cents: 1000, payer_id: 'c', shares: [{ member_id: 'a', cents: 1000 }] },
    ],
  );
  assert.deepEqual(totals.get('a'), { paid: 3000, owed: 1450, net: 550 });
  assert.deepEqual(totals.get('b'), { paid: 900, owed: 1450, net: -550 });
  assert.deepEqual(totals.get('c'), { paid: 0, owed: 1000, net: 0 });
  const sum = [...totals.values()].reduce((s, t) => s + t.net, 0);
  assert.equal(sum, 0);
});

test('simplifyDebts settles everyone with at most n-1 transfers', () => {
  const nets = new Map([['a', 5000], ['b', -2000], ['c', -2500], ['d', -500], ['e', 0]]);
  const transfers = simplifyDebts(nets);
  assert.ok(transfers.length <= 3);
  const after = new Map(nets);
  for (const t of transfers) {
    after.set(t.from, (after.get(t.from) ?? 0) + t.cents);
    after.set(t.to, (after.get(t.to) ?? 0) - t.cents);
  }
  assert.ok([...after.values()].every((v) => v === 0));
  assert.deepEqual(simplifyDebts(new Map([['a', 0]])), []);
});

test('invite codes avoid ambiguous characters and normalise user input', () => {
  for (let i = 0; i < 50; i++) assert.match(inviteCode(8), /^[A-HJKMNP-Z2-9]{8}$/);
  assert.equal(normalizeCode(' abcd-2345 '), 'ABCD2345');
});

test('month helpers use UTC', () => {
  const t = Date.UTC(2026, 11, 31, 23, 59);
  assert.equal(monthKey(t), '2026-12');
  assert.equal(nextMonthStart(t), Date.UTC(2027, 0, 1));
});

test('the web ledger page escapes user content', async () => {
  const res = ledgerPage(
    'ABCD2345',
    [
      { id: 'l', kind: 'ledger', data: { name: '<script>alert(1)</script>', currency: 'USD' }, updated_at: 1, deleted: false },
      { id: 'm1', kind: 'member', data: { name: 'Ann "<b>"', zelle: 'ann@example.com' }, updated_at: 1, deleted: false },
      { id: 'm2', kind: 'member', data: { name: 'Bo' }, updated_at: 1, deleted: false },
      { id: 'e1', kind: 'expense', data: { kind: 'expense', title: '<img src=x>', amount_cents: 2000, payer_id: 'm1', date: 1, shares: [{ member_id: 'm1', cents: 1000 }, { member_id: 'm2', cents: 1000 }] }, updated_at: 1, deleted: false },
    ],
    'splitpay',
  );
  const html = await res.text();
  assert.ok(!html.includes('<script>alert'));
  assert.ok(!html.includes('<img src=x>'));
  assert.ok(html.includes('&lt;script&gt;'));
  assert.ok(html.includes('$10.00'));
  assert.ok(html.includes('ann@example.com'));
  assert.ok(html.includes('splitpay://join?code=ABCD2345'));
  assert.equal(escapeHtml(`<>&"'`), '&lt;&gt;&amp;&quot;&#39;');
});
