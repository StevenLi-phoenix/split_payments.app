# 架构

拍账由两部分组成：`ios/` 的 SwiftUI App 和 `backend/` 的 Cloudflare Worker（`splitpay-api`，线上地址 `https://split.lishuyu.app`）。

```
iPhone App ──HTTPS──▶ Worker splitpay-api ──▶ D1 数据库 splitpay
   │                        │
   │                        └──▶ LLM 网关（/chat/completions，视觉模型读小票）
   └── StoreKit 2 ──▶ App Store（订阅），交易凭证交给 Worker 验签
没装 App 的同学 ──浏览器──▶ GET /j/<邀请码>（只读账单网页）
```

## 数据模型

所有金额都是整数分。一个账本（Ledger）里有成员（Member）和账目（Expense）。

- **多人账本**（`group`）和**个人往来**（`personal`）是同一种账本，个人往来固定两个成员。
- 一笔账 = 谁付的（`payerID`）+ 金额 + 每个人应摊多少（`shares`）。分法有均分、按小票项目、自定义金额三种，保存时都换算成 `shares`。
- 借钱 = 一笔由借出方付、借入方承担全额的账。结清时的转账 = `kind: transfer` 的账。所以余额只有一个公式：付款人 `+金额`，每个分摊人 `−自己那份`。
- 结清方案用贪心算法给出最少转账笔数（`SplitEngine.simplify`，服务端 `balance.ts` 是同一算法）。

本机用 SwiftData 存储，记录之间用字符串 ID 关联，方便同步。

## 同步

账本默认只在本机。点“邀请同学”后登记到服务器，得到 8 位邀请码。

- 设备第一次联网时匿名注册（`POST /v1/devices`），token 存钥匙串，服务端只存哈希。
- `POST /v1/ledgers/:id/sync` 一次往返完成推和拉：请求带本机改过的记录和已拉到的序号 `since`，响应返回 `since` 之后的全部变更。
- 冲突按记录的 `updated_at`（毫秒）后写者胜。本机修改记录时时间戳只增不减（`max(now, 旧值 + 1)`），时钟偏慢也不会被旧版本压住。
- 服务端给每次写入分配账本内单调递增的 `seq`；分配和写入在同一个 D1 事务里，拉取不会漏记录。
- 删除是打墓碑（`deleted`），随同步传给其他人。
- 小票照片只存在拍照的那台手机上，不同步。

## 小票识别

App 把照片缩到长边 1800px、压成 JPEG 后发给 `POST /v1/receipts/parse`。Worker 依次尝试 `LLM_MODELS` 里的模型（Claude Haiku 5.5 → GPT-6 Luna → Kimi K3），原始输出先写进 `scans.raw` 再解析，然后清洗成固定形状（金额转整数分、限制条数和长度、校验日期和币种）。读不出小票返回 422，不占额度。

额度按设备、按自然月（UTC）计。计费开关 `BILLING_ENABLED` 关闭时（当前状态），所有设备都是 `FREE_SCANS_PER_MONTH`（300 张），App 不展示订阅入口；打开后免费档用 `FREE_SCANS_PER_MONTH`、Pro 用 `PRO_SCANS_PER_MONTH`（500 张）。开关的值随 `quota.billing_enabled` 下发给 App。

## 订阅

商品 ID：`app.lishuyu.splitpay.pro.monthly`、`app.lishuyu.splitpay.pro.yearly`。App 用 StoreKit 2 购买，把 `Transaction.currentEntitlements` 的 JWS 发给 `POST /v1/entitlement`。Worker 校验 x5c 证书链（根证书按 Apple Root CA G3 的指纹钉死）、ES256 签名、bundle ID、商品 ID、到期和撤销，再把 Pro 到期时间记到设备上。同一个订阅最多绑定 5 台设备。

## Zelle

Zelle 没有公开的转账链接或 API。App 做的是：

- 付款方：显示收款人的 Zelle 账号，一键复制账号和金额，转完后标记结清。
- 收款方：展示自己的收款码、生成催款消息。收款码优先用从银行 App 截图导入的官方码；没有导入时按 `https://enroll.zellepay.com/qr-codes?data=<base64 JSON>` 的通用格式用账号生成。
- 结算页把同一个人（按名字）在所有账本里的往来合并成一个净额，一次转账结清多个账本。

## 接口一览

| 方法 路径 | 说明 |
| --- | --- |
| `POST /v1/devices` | 注册设备，返回 token |
| `GET /v1/me` | 当前套餐和识别额度 |
| `POST /v1/entitlement` | 提交 StoreKit 交易 JWS，更新 Pro 状态 |
| `POST /v1/receipts/parse` | 上传 1–3 张小票图片（base64），返回结构化小票 |
| `POST /v1/ledgers` | 把本机账本登记为共享账本，返回邀请码 |
| `POST /v1/ledgers/join` | 用邀请码加入 |
| `POST /v1/ledgers/:id/sync` | 推送并拉取变更 |
| `DELETE /v1/ledgers/:id/membership` | 退出共享 |
| `GET /j/:code` | 只读的网页版账单 |

除注册和网页外都要 `Authorization: Bearer <token>`。
