#!/bin/bash
# 发 TestFlight：跑测试 → archive → 签名 → 上传 App Store Connect。
#   ./scripts/testflight.sh            完整流程
#   ./scripts/testflight.sh --archive  只打包不上传（archive 路径会打印出来）
#   ./scripts/testflight.sh --upload <xcarchive>  上传一个已有的 archive
# 鉴权用 Xcode 的登录态（Xcode → Settings → Accounts）。
# 首次上传前 App Store Connect 里要有 bundle id 为 app.lishuyu.splitpay 的 App 记录。
set -euo pipefail
cd "$(dirname "$0")/../ios"
MODE="${1:-all}"
ARCHIVE="${2:-/tmp/SplitPay-$(date +%Y%m%d%H%M%S).xcarchive}"

if [[ "$MODE" != "--upload" ]]; then
    echo "== 生成工程 =="
    xcodegen generate >/dev/null
    echo "== 单元测试 =="
    xcodebuild -project SplitPay.xcodeproj -scheme SplitPay -destination 'platform=iOS Simulator,name=iPhone 17' \
        -derivedDataPath build test 2>&1 | grep -E "Executed [0-9]+ tests|TEST (SUCCEEDED|FAILED)|error:" | tail -3
    echo "== Archive =="
    xcodebuild archive -project SplitPay.xcodeproj -scheme SplitPay -destination 'generic/platform=iOS' \
        -archivePath "$ARCHIVE" -derivedDataPath build -allowProvisioningUpdates 2>&1 \
        | grep -E "error:|Signing Identity|ARCHIVE (SUCCEEDED|FAILED)" || true
    [[ -d "$ARCHIVE" ]] || { echo "archive 失败"; exit 1; }
    echo "archive: $ARCHIVE"
fi

if [[ "$MODE" != "--archive" ]]; then
    echo "== 导出并上传 =="
    xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportOptionsPlist ../scripts/exportOptions.plist \
        -exportPath "${ARCHIVE%.xcarchive}-export" -allowProvisioningUpdates 2>&1 \
        | grep -E "error:|Upload|EXPORT (SUCCEEDED|FAILED)|Progress 100|package" || true
    echo "== 完成：几分钟后在 App Store Connect → TestFlight 里出现构建 =="
fi
