#!/bin/bash
# 端到端冒烟测试：对一个正在运行的后端（本地 wrangler dev 或线上）走一遍主流程。
#   ./test/e2e.sh http://127.0.0.1:8787 [小票图片.jpg]
# 带图片时会真的调用一次 LLM（消耗 1 次识别额度）。
set -euo pipefail
BASE="${1:?usage: e2e.sh <base-url> [receipt.jpg]}"
IMG="${2:-}"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
pass=0
fail=0
check() { # check <说明> <期望> <实际>
  if [ "$2" = "$3" ]; then pass=$((pass + 1)); echo "  ok   $1"; else fail=$((fail + 1)); echo "  FAIL $1: expected [$2] got [$3]"; fi
}
# req <METHOD> <path> <token|-> [json-body|@file] → 响应体写到 $TMP/body，返回状态码
req() {
  local args=(-sS -m 120 -o "$TMP/body" -w '%{http_code}' -X "$1" "$BASE$2")
  [ "$3" != "-" ] && args+=(-H "authorization: Bearer $3")
  [ -n "${4:-}" ] && args+=(-H 'content-type: application/json' --data-binary "$4")
  curl "${args[@]}"
}
uuid() { uuidgen | tr 'A-Z' 'a-z'; }

echo "== health"
check "GET /health" 200 "$(req GET /health -)"
check "unauthenticated /v1/me" 401 "$(req GET /v1/me -)"
check "bad token" 401 "$(req GET /v1/me "$(uuid).$(printf 'x%.0s' {1..43})")"

echo "== devices"
check "register A" 201 "$(req POST /v1/devices - '{"name":"e2e-A"}')"
A=$(jq -r .token "$TMP/body")
check "register B" 201 "$(req POST /v1/devices - '{"name":"e2e-B"}')"
B=$(jq -r .token "$TMP/body")
check "GET /v1/me" 200 "$(req GET /v1/me "$A")"
check "plan is free" free "$(jq -r .quota.plan "$TMP/body")"
check "nothing used yet" 0 "$(jq -r .quota.used "$TMP/body")"
check "quota reports the billing switch" boolean "$(jq -r '.quota.billing_enabled|type' "$TMP/body")"

echo "== ledger create + push"
L=$(uuid); M1=$(uuid); M2=$(uuid); E1=$(uuid)
check "create ledger" 201 "$(req POST /v1/ledgers "$A" "{\"id\":\"$L\"}")"
CODE=$(jq -r .invite_code "$TMP/body")
check "create is idempotent" "$CODE" "$(req POST /v1/ledgers "$A" "{\"id\":\"$L\"}" >/dev/null; jq -r .invite_code "$TMP/body")"
check "B cannot claim A's ledger id" 409 "$(req POST /v1/ledgers "$B" "{\"id\":\"$L\"}")"
check "B cannot sync before joining" 404 "$(req POST "/v1/ledgers/$L/sync" "$B" '{"since":0}')"
NOW=$(($(date +%s) * 1000))
jq -n --arg l "$L" --arg m1 "$M1" --arg m2 "$M2" --arg e1 "$E1" --argjson t "$NOW" '{since:0, push:[
  {id:$l, kind:"ledger", updated_at:$t, deleted:false, data:{name:"E2E 测试账本", currency:"USD", kind:"group"}},
  {id:$m1, kind:"member", updated_at:$t, deleted:false, data:{name:"Ann", zelle:"ann@example.com"}},
  {id:$m2, kind:"member", updated_at:$t, deleted:false, data:{name:"Bo", zelle:""}},
  {id:$e1, kind:"expense", updated_at:$t, deleted:false, data:{kind:"expense", title:"晚饭", amount_cents:3000, payer_id:$m1, date:$t, shares:[{member_id:$m1,cents:1500},{member_id:$m2,cents:1500}]}}
]}' > "$TMP/push.json"
check "A pushes 4 records" 200 "$(req POST "/v1/ledgers/$L/sync" "$A" "@$TMP/push.json")"
check "all accepted" 4 "$(jq -r .accepted "$TMP/body")"
check "seq advanced to 4" 4 "$(jq -r .seq "$TMP/body")"
check "echo contains 4 records" 4 "$(jq -r '.records|length' "$TMP/body")"

echo "== join + pull"
check "wrong code" 404 "$(req POST /v1/ledgers/join "$B" '{"code":"ZZZZZZZZ"}')"
check "B joins (lowercase, dashed code)" 200 "$(req POST /v1/ledgers/join "$B" "{\"code\":\"$(echo "$CODE" | tr 'A-Z' 'a-z' | sed 's/^\(....\)/\1-/')\"}")"
check "join returns the ledger id" "$L" "$(jq -r .ledger_id "$TMP/body")"
check "B pulls everything" 200 "$(req POST "/v1/ledgers/$L/sync" "$B" '{"since":0}')"
check "B sees 4 records" 4 "$(jq -r '.records|length' "$TMP/body")"
check "B pulls nothing after cursor" 0 "$(req POST "/v1/ledgers/$L/sync" "$B" '{"since":4}' >/dev/null; jq -r '.records|length' "$TMP/body")"

echo "== conflict resolution (last write wins)"
jq -n --arg e1 "$E1" --arg m2 "$M2" --arg m1 "$M1" --argjson t "$((NOW + 5000))" '{since:4, push:[
  {id:$e1, kind:"expense", updated_at:$t, deleted:false, data:{kind:"expense", title:"晚饭（B 改）", amount_cents:4000, payer_id:$m1, date:$t, shares:[{member_id:$m1,cents:2000},{member_id:$m2,cents:2000}]}}]}' > "$TMP/b.json"
check "B edits the expense" 1 "$(req POST "/v1/ledgers/$L/sync" "$B" "@$TMP/b.json" >/dev/null; jq -r .accepted "$TMP/body")"
jq -n --arg e1 "$E1" --arg m1 "$M1" --argjson t "$((NOW + 1000))" '{since:4, push:[
  {id:$e1, kind:"expense", updated_at:$t, deleted:false, data:{kind:"expense", title:"晚饭（A 旧改动）", amount_cents:9999, payer_id:$m1, date:$t, shares:[]}}]}' > "$TMP/a.json"
check "A's older edit is rejected" 0 "$(req POST "/v1/ledgers/$L/sync" "$A" "@$TMP/a.json" >/dev/null; jq -r .accepted "$TMP/body")"
check "A receives B's version instead" "晚饭（B 改）" "$(jq -r '.records[0].data.title' "$TMP/body")"
# 被拒绝的推送也会占用一个序号（序号只保证单调，不保证连续）
check "seq moved past the rejected push" 6 "$(jq -r .seq "$TMP/body")"

echo "== validation"
check "bad record kind" 400 "$(req POST "/v1/ledgers/$L/sync" "$A" '{"since":0,"push":[{"id":"abcdefgh","kind":"nope","updated_at":1,"data":{}}]}')"
check "bad json" 400 "$(req POST "/v1/ledgers/$L/sync" "$A" '{nope')"
check "unknown route" 404 "$(req GET /v1/nothing "$A")"

echo "== web page"
check "GET /j/<code>" 200 "$(req GET "/j/$CODE" -)"
check "page shows the settlement" 1 "$(grep -c 'Bo<span class="arrow"> → </span>Ann' "$TMP/body" || true)"
check "page shows \$20.00 owed" 1 "$(grep -c '\$20.00' "$TMP/body" | sed 's/^[1-9][0-9]*$/1/')"
check "unknown code → 404" 404 "$(req GET /j/NOPE2345 -)"

echo "== entitlement"
check "garbage JWS is rejected, plan stays free" free "$(req POST /v1/entitlement "$A" '{"transactions":["a.b.c"]}' >/dev/null; jq -r .quota.plan "$TMP/body")"

echo "== receipt"
check "missing images" 400 "$(req POST /v1/receipts/parse "$A" '{}')"
check "non-image payload" 400 "$(req POST /v1/receipts/parse "$A" '{"images":["aGVsbG8gd29ybGQ="]}')"
if [ -n "$IMG" ]; then
  jq -n --rawfile img <(base64 -i "$IMG" | tr -d '\n') '{images:[$img], currency_hint:"USD"}' > "$TMP/scan.json"
  check "parse receipt (real LLM call)" 200 "$(req POST /v1/receipts/parse "$A" "@$TMP/scan.json")"
  jq -c '{model, merchant:.receipt.merchant, date:.receipt.date, items:(.receipt.items|length), items_sum:.receipt.items_sum_cents, tax:.receipt.tax_cents, total:.receipt.total_cents, quota}' "$TMP/body"
  check "total is 40.03" 4003 "$(jq -r .receipt.total_cents "$TMP/body")"
  check "8 line items" 8 "$(jq -r '.receipt.items|length' "$TMP/body")"
  check "quota used = 1" 1 "$(jq -r .quota.used "$TMP/body")"
fi

echo "== leave"
check "B leaves" 204 "$(req DELETE "/v1/ledgers/$L/membership" "$B")"
check "B can no longer sync" 404 "$(req POST "/v1/ledgers/$L/sync" "$B" '{"since":0}')"

echo
echo "passed $pass, failed $fail"
[ "$fail" -eq 0 ]
