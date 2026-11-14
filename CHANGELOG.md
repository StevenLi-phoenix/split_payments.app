# Changelog

格式遵循 [Keep a Changelog](https://keepachangelog.com/)。

## [0.2.0] - 2026-11-13

### Added

- 服务端计费开关 `BILLING_ENABLED`：关闭时 App 不展示订阅入口，所有设备按 `FREE_SCANS_PER_MONTH` 计额度。
- `scripts/testflight.sh`：跑测试、打包、签名并上传 App Store Connect。
- 隐私清单 `PrivacyInfo.xcprivacy`（UserDefaults 的使用原因、上传的数据类型）。
- 两台设备对真实后端的同步集成测试（`SyncLiveTests`，默认跳过）。

### Changed

- 测试期全免费：计费开关关闭，每台设备每月可识别 300 张小票。
- 调试启动参数（`-uiDemo` 等）只在 Debug 构建里生效。
- `Products.storekit` 只打进测试包，不再进入 App 包。

## [0.1.0] - 2026-11-13

### Added

- iOS App「拍账」：多人账本和个人往来（借钱、垫付），本机用 SwiftData 存储。
- 拍小票记账：系统文档相机或相册 → 后端调视觉 LLM → 逐项明细，可按项目分给不同的人，税和小费按比例分摊。
- 三种分法：均分、按小票项目、自定义金额；每种分法都保证各份之和等于总额。
- 余额和最少转账笔数的结清方案；结算页把同一个人在所有账本里的往来合并成一个净额。
- Zelle 结清：复制收款账号和金额、展示收款码（可导入银行 App 的官方码）、生成催款消息、标记结清。
- 多人同步：邀请码加入共享账本，推拉合一的同步接口，冲突按最后修改时间取舍；没装 App 的同学用网页版账单 `/j/<邀请码>`。
- App 内订阅（StoreKit 2）：Pro 月付/年付，服务端校验交易 JWS 后发放识别额度（免费每月 10 张，Pro 每月 500 张）。
- 后端 Cloudflare Worker `splitpay-api`（D1 数据库 `splitpay`，域名 `split.lishuyu.app`）：设备注册、小票识别、同步、订阅校验、网页账单。
- 测试：后端 19 个单元测试 + 42 项端到端脚本；iOS 单元测试覆盖分账算法、金额解析、Zelle 码和订阅购买流程。
