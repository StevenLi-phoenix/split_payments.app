// 余额与结清方案。与 iOS 端 SplitEngine 保持同一算法（网页版账单用）。

export interface ShareEntry {
  member_id: string;
  cents: number;
}

export interface ExpenseData {
  kind?: string; // 'expense' | 'transfer'
  title?: string;
  amount_cents?: number;
  payer_id?: string;
  date?: number;
  category?: string;
  shares?: ShareEntry[];
}

export interface Transfer {
  from: string;
  to: string;
  cents: number;
}

export interface MemberTotals {
  paid: number;
  owed: number;
  net: number; // >0 别人欠 TA，<0 TA 欠别人
}

/** 付款人 +金额，每个分摊人 −自己那份。转账（transfer）是同一个公式。 */
export function computeTotals(memberIds: string[], expenses: ExpenseData[]): Map<string, MemberTotals> {
  const totals = new Map<string, MemberTotals>();
  const get = (id: string) => {
    let t = totals.get(id);
    if (!t) totals.set(id, (t = { paid: 0, owed: 0, net: 0 }));
    return t;
  };
  for (const id of memberIds) get(id);
  for (const e of expenses) {
    const amount = Number.isFinite(e.amount_cents) ? Math.round(e.amount_cents as number) : 0;
    if (!e.payer_id || amount <= 0 || !Array.isArray(e.shares)) continue;
    const isTransfer = e.kind === 'transfer';
    const payer = get(e.payer_id);
    payer.net += amount;
    if (!isTransfer) payer.paid += amount;
    for (const s of e.shares) {
      if (!s || typeof s.member_id !== 'string' || !Number.isFinite(s.cents)) continue;
      const m = get(s.member_id);
      m.net -= Math.round(s.cents);
      if (!isTransfer) m.owed += Math.round(s.cents);
    }
  }
  return totals;
}

/** 贪心配对最大债主和最大欠款人，转账笔数最多 n-1。 */
export function simplifyDebts(nets: Map<string, number>): Transfer[] {
  const creditors: [string, number][] = [];
  const debtors: [string, number][] = [];
  for (const [id, net] of nets) {
    if (net > 0) creditors.push([id, net]);
    else if (net < 0) debtors.push([id, -net]);
  }
  const order = (a: [string, number], b: [string, number]) => b[1] - a[1] || (a[0] < b[0] ? -1 : 1);
  creditors.sort(order);
  debtors.sort(order);
  const out: Transfer[] = [];
  let i = 0;
  let j = 0;
  while (i < creditors.length && j < debtors.length) {
    const cents = Math.min(creditors[i][1], debtors[j][1]);
    if (cents > 0) out.push({ from: debtors[j][0], to: creditors[i][0], cents });
    creditors[i][1] -= cents;
    debtors[j][1] -= cents;
    if (creditors[i][1] === 0) i++;
    if (debtors[j][1] === 0) j++;
  }
  return out;
}
