#!/bin/bash
# 回归测试，使用临时数据库。无需改动系统代理、路由或已有应用实例。
set -euo pipefail
cd "$(dirname "$0")/.."
swift run --disable-sandbox channelmon-tests
./Scripts/test-cli.sh
./Scripts/test-app-model.sh
./Scripts/test-app-model.sh --preview
./Scripts/smoke-app.sh --sample
# 图标与签名在 smoke-app.sh 内对临时应用包验证。
echo "✅ 回归测试通过"
