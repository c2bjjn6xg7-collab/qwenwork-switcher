#!/usr/bin/env bash
set -euo pipefail

# 构建干净的 macOS 对外分享版（Universal Binary + ad-hoc 签名 + ZIP + 安装说明）
# 红线承诺：仅输出到本仓库 .build/ 与 dist/ 目录，绝不触碰 /Applications/、本机钥匙串或任何真实账号目录。

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
APP_NAME="QwenWorkSwitcher"
EXPECTED_BUNDLE_ID="com.qwenworkswitcher.app"

BUILD_WORK_DIR="${REPO_ROOT}/.build/share-release"
PACKAGE_DIR="${BUILD_WORK_DIR}/${APP_NAME}-macOS-Universal"
STAGING_APP="${PACKAGE_DIR}/${APP_NAME}.app"
GUIDE_FILENAME="安装与使用说明.txt"
DIST_DIR="${REPO_ROOT}/dist"
ZIP_PATH="${DIST_DIR}/${APP_NAME}-macOS-Universal.zip"
DIST_GUIDE_PATH="${DIST_DIR}/${GUIDE_FILENAME}"

cd "${REPO_ROOT}"

if ! command -v swift >/dev/null 2>&1 || ! command -v codesign >/dev/null 2>&1 || ! command -v lipo >/dev/null 2>&1 || ! command -v ditto >/dev/null 2>&1; then
  echo "错误：缺少 swift / codesign / lipo / ditto 命令，无法打包。" >&2
  exit 1
fi

echo "==> 校验 Info.plist Bundle Identifier..."
ACTUAL_BUNDLE_ID="$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "${REPO_ROOT}/Resources/Info.plist")"
if [[ "${ACTUAL_BUNDLE_ID}" != "${EXPECTED_BUNDLE_ID}" ]]; then
  echo "错误：Resources/Info.plist 中的 CFBundleIdentifier 为 \"${ACTUAL_BUNDLE_ID}\"，预期为 \"${EXPECTED_BUNDLE_ID}\"。" >&2
  exit 1
fi

echo "==> 编译 Apple Silicon (arm64) Release 版本..."
swift build -c release --arch arm64
ARM64_BIN="$(swift build -c release --arch arm64 --show-bin-path)/${APP_NAME}"
if [[ ! -x "${ARM64_BIN}" ]]; then
  echo "错误：未找到 arm64 编译产物 ${ARM64_BIN}" >&2
  exit 1
fi

echo "==> 编译 Intel (x86_64) Release 版本..."
X86_64_BUILT=false
X86_64_BIN=""
if swift build -c release --arch x86_64; then
  X86_64_BIN="$(swift build -c release --arch x86_64 --show-bin-path)/${APP_NAME}"
  if [[ -x "${X86_64_BIN}" ]]; then
    X86_64_BUILT=true
  fi
fi

echo "==> 准备干净的打包目录 (${PACKAGE_DIR})..."
rm -rf "${BUILD_WORK_DIR}"
mkdir -p "${STAGING_APP}/Contents/MacOS" "${STAGING_APP}/Contents/Resources" "${DIST_DIR}"

FINAL_BIN="${STAGING_APP}/Contents/MacOS/${APP_NAME}"
if [[ "${X86_64_BUILT}" == "true" ]]; then
  echo "==> 使用 lipo 合并 arm64 + x86_64 Universal Binary..."
  lipo -create "${ARM64_BIN}" "${X86_64_BIN}" -output "${FINAL_BIN}"
else
  echo "⚠️  警告：本机 SDK 未能编译 x86_64，回退为单架构 arm64。" >&2
  cp "${ARM64_BIN}" "${FINAL_BIN}"
  ZIP_PATH="${DIST_DIR}/${APP_NAME}-macOS-arm64.zip"
fi
chmod +x "${FINAL_BIN}"

echo "==> 剥离本地调试符号表（防止二进制残留本机源码路径）..."
strip -u -r "${FINAL_BIN}" || strip "${FINAL_BIN}"

cp "${REPO_ROOT}/Resources/Info.plist" "${STAGING_APP}/Contents/Info.plist"
printf 'APPL????' > "${STAGING_APP}/Contents/PkgInfo"

echo "==> 执行纯净 ad-hoc 签名（绝不使用本机私有证书）..."
codesign --force --deep --sign - "${STAGING_APP}"

echo "==> 验证二进制架构与代码签名..."
LIPO_INFO="$(lipo -info "${FINAL_BIN}")"
echo "    ${LIPO_INFO}"
if [[ "${X86_64_BUILT}" == "true" ]]; then
  if ! grep -q "arm64" <<<"${LIPO_INFO}" || ! grep -q "x86_64" <<<"${LIPO_INFO}"; then
    echo "错误：Universal Binary 架构校验失败：${LIPO_INFO}" >&2
    exit 1
  fi
fi

codesign --verify --deep --strict "${STAGING_APP}"
SIGN_INFO="$(codesign -dvv "${STAGING_APP}" 2>&1)"
if ! grep -qE "Signature=adhoc|flags=.*\(adhoc\)" <<<"${SIGN_INFO}"; then
  echo "错误：签名校验失败，预期为 ad-hoc 签名：" >&2
  echo "${SIGN_INFO}" >&2
  exit 1
fi
if grep -q "Authority=" <<<"${SIGN_INFO}"; then
  echo "错误：检测到私有签名证书 Authority，对外分享包严禁包含本机开发证书：" >&2
  echo "${SIGN_INFO}" >&2
  exit 1
fi
echo "    codesign --verify --deep --strict: PASSED"
echo "${SIGN_INFO}" | grep -E '^(Identifier|CodeDirectory|Signature)[= ]' | sed 's/^/    /'

echo "==> 生成《${GUIDE_FILENAME}》..."
cat > "${PACKAGE_DIR}/${GUIDE_FILENAME}" <<'EOF'
==================================================
  千问 & 豆包多账号菜单栏切号工具（QwenWorkSwitcher）
  macOS 安装与使用说明
==================================================

一、适用环境
- 支持 Apple Silicon（M1/M2/M3/M4）与 Intel 芯片 Mac（Universal 通用版）
- 需 macOS 14.0 及以上系统
- 需已安装「千问办公」或「豆包」桌面端（两个任选其一或同时使用均可）

二、安装步骤（2 步搞定）
1. 解压后，将「QwenWorkSwitcher.app」拖进系统的「应用程序（Applications）」文件夹。
2. 双击打开「应用程序」中的 QwenWorkSwitcher，屏幕顶部菜单栏右上角会出现一个极简「双人圆圈」图标（本工具为纯菜单栏应用，不会在底部程序坞 Dock 显示图标）。

三、首次打开如果被 macOS 安全拦截怎么办？
因为这是个人自制开源小工具、未走 Apple 商店公证，首次打开时 macOS 可能会提示：
「已损坏，无法打开」或「无法验证开发者」。

解决方法（执行一行命令即可）：
1. 打开系统自带的「终端（Terminal）」应用；
2. 复制并粘贴下面这行命令，按回车执行：

   xattr -cr /Applications/QwenWorkSwitcher.app

3. 再次双击「应用程序」里的 QwenWorkSwitcher.app 即可正常打开。

四、首次切换千问办公账号前的必要授权
切换「千问办公」账号时，工具会先帮你优雅退出应用（自动确认退出弹窗）再切换账号目录，因此首次使用需要授予一次「辅助功能」权限：
1. 打开「系统设置」→「隐私与安全性」→「辅助功能」；
2. 点击左下角「+」或直接在列表中勾选允许「QwenWorkSwitcher」；
3. 若切换账号时系统弹出「允许控制 System Events / Doubao」的自动化权限提示，点击「允许」即可。

五、日常怎么用？
- 点击顶部菜单栏图标：分别显示【千问办公】和【豆包桌面端】分区，点击任意账号即可一键切换。
- 鼠标悬停在图标上：直接浮窗查看两个应用的当前账号与运行状态。
- 新增账号：点击对应分区的「+ 新增账号登录…」，工具会自动保存当前账号并弹出全新登录页；登录完成后，再点「保存当前新账号…」起个名字（如手机号后四位或昵称）即可。
- 取消新增：如果临时不想登新号，点「放弃新增并切回主力」即可一键恢复。
- 开机自启：直接在菜单底部勾选「开机自启」即可。

六、豆包桌面端温馨提示
- 切换或新增豆包账号时，工具会自动清理豆包外层防串扰缓存，确保不同账号互不串号。
- 为降低风控或登录态异常风险，豆包桌面端单台 Mac 建议不超过 3 个账号。

七、数据安全说明
- 本工具纯本地运行，不联网、不收集或上传任何账号信息。
- 账号目录仅按原格式存放在本机 ~/Library/Application Support/ 下，切号状态记录在 ~/.qwenwork-switcher/。
EOF

cp "${PACKAGE_DIR}/${GUIDE_FILENAME}" "${DIST_GUIDE_PATH}"

echo "==> 打包 ZIP (${ZIP_PATH})..."
rm -f "${ZIP_PATH}"
# 清理可能产生的 Finder 垃圾文件
find "${PACKAGE_DIR}" -name ".DS_Store" -delete
ditto -c -k --sequesterRsrc --keepParent "${PACKAGE_DIR}" "${ZIP_PATH}"

echo ""
echo "✅ 对外分享版打包完成！"
echo "   ZIP 压缩包: ${ZIP_PATH}"
echo "   使用说明:   ${DIST_GUIDE_PATH}"
ls -lh "${ZIP_PATH}" "${DIST_GUIDE_PATH}"
