# 拍账

> **Moved.** This project now lives in the api monorepo at [`workers/split-payments`](https://github.com/StevenLi-phoenix/api/tree/main/workers/split-payments); its README there says how it deploys now. This repository is archived; its history stays here.

![拍账的四个主要界面：账本列表、账本详情、按小票项目分账、Zelle 结清](docs/screenshots.jpg)

拍一张小票就能记账的 iOS App：和同学一起记谁付了多少，最后算出谁该给谁转多少，用 Zelle 一次结清。

## 能做什么

- **拍小票记账**：对着小票拍照，AI 读出商家、日期、每一项和税，确认后入账。可以把某一项只归给某个人，税和小费按比例摊。
- **多人账本**：旅行、合租、聚餐。均分、按项目分、自定义金额三种分法。
- **个人往来**：只和某一个人的借钱、还钱、垫付，随时看到谁欠谁多少。
- **一起记**：生成邀请码，装了 App 的同学加入后实时同步；没装的同学打开链接，在网页上看账单。
- **结清**：给出最少转账笔数的方案；同一个人在多个账本里的往来合并成一个数。付款时一键复制对方的 Zelle 账号和金额，收款时展示自己的 Zelle 收款码或发催款消息。
- **目前全部免费**：每台设备每月可以识别 300 张小票。订阅（StoreKit 2）已经接好，由服务端开关控制，现在是关闭的。

## 仓库结构

| 目录 | 内容 |
| --- | --- |
| `ios/` | SwiftUI App（iOS 18+），工程由 [xcodegen](https://github.com/yonaskolb/XcodeGen) 从 `project.yml` 生成 |
| `backend/` | Cloudflare Worker + D1：小票识别、同步、订阅校验、网页账单 |
| `docs/architecture.md` | 架构、数据模型、同步和接口说明 |

## 运行

```bash
# iOS：生成工程后用 Xcode 打开，或直接命令行跑测试
cd ios
xcodegen generate
xcodebuild -project SplitPay.xcodeproj -scheme SplitPay \
  -destination 'platform=iOS Simulator,name=iPhone 17' test

# 后端：单元测试（Node 23.6+ 直接运行 TypeScript）
cd backend
node --test test/*.test.ts

# 后端：本地运行，需要在 backend/.dev.vars 里放 LLM_API_KEY
npx wrangler d1 migrations apply splitpay --local
npx wrangler dev
./test/e2e.sh http://127.0.0.1:8787            # 端到端冒烟测试
```

App 连接的后端地址在 `ios/project.yml` 的 `SplitPayAPIBaseURL`。

## 发 TestFlight

```bash
./scripts/testflight.sh        # 跑测试 → archive → 签名 → 上传
```

用的是 Xcode 里登录的 Apple 账号。第一次上传前，App Store Connect 里要有 bundle ID 为 `app.lishuyu.splitpay` 的 App 记录。

App Store Connect 里有两个测试组：

- **内部测试**：新构建自动分发，不用审核。
- **朋友**（外部）：公开链接 <https://testflight.apple.com/join/mrFUQyX1>，上限 50 人。新构建上传后要在这个组的 Builds 里手动添加；每个版本号的第一个构建要过 Beta 审核，通过后链接才能安装。

## 以后开启订阅

1. 在 App Store Connect 签好付费应用协议，建一个订阅组，添加两个自动续期订阅：`app.lishuyu.splitpay.pro.monthly` 和 `app.lishuyu.splitpay.pro.yearly`。
2. 把 `backend/wrangler.jsonc` 里的 `BILLING_ENABLED` 改成 `"true"`、`FREE_SCANS_PER_MONTH` 调回免费档的数字，重新部署。App 会在下次联网后显示订阅入口，不用发新版。

用 Xcode 运行时可以通过 `Products.storekit` 在本地测试购买。
