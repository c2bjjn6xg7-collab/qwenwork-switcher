#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
APP_NAME="QwenWorkSwitcher"
BUNDLE_ID="com.qwenworkswitcher.app"
INSTALL_PATH="/Applications/${APP_NAME}.app"
STAGING_DIR="${REPO_ROOT}/.build/app-bundle"
STAGING_APP="${STAGING_DIR}/${APP_NAME}.app"
DEFAULT_CODESIGN_IDENTITY="QwenWorkSwitcher Local Dev"
CODESIGN_IDENTITY="${CODESIGN_IDENTITY:-${DEFAULT_CODESIGN_IDENTITY}}"
LAUNCH_AFTER_INSTALL=false
ALLOW_ADHOC=false

usage() {
  cat <<EOF
用法: $0 [--launch] [--allow-adhoc]

选项:
  --launch        安装完成后立即启动 ${INSTALL_PATH}
  --allow-adhoc   当未找到固定签名证书时，显式允许回退到 ad-hoc 签名（不推荐，重编译后可能丢失辅助功能权限）
  -h, --help      显示此帮助信息

环境变量:
  CODESIGN_IDENTITY  指定代码签名证书名称（默认: "${DEFAULT_CODESIGN_IDENTITY}"）
EOF
}

for arg in "$@"; do
  case "$arg" in
    --launch)
      LAUNCH_AFTER_INSTALL=true
      ;;
    --allow-adhoc)
      ALLOW_ADHOC=true
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "未知参数: $arg" >&2
      usage >&2
      exit 1
      ;;
  esac
done

# 查找指定名称的本机代码签名证书 SHA-1 列表（去重，兼容未手动标记“始终信任”的自签名证书）
find_codesign_hashes() {
  local identity_name="$1"
  security find-identity -p codesigning 2>/dev/null \
    | awk -v target="\"${identity_name}\"" '
        index($0, target) > 0 && $2 ~ /^[0-9A-Fa-f]{40}$/ {
          if (!seen[$2]++) {
            print $2
          }
        }
      '
}

SIGN_MODE="fixed"
SIGN_HASH=""

if ! command -v codesign >/dev/null 2>&1 || ! command -v security >/dev/null 2>&1; then
  echo "错误：未找到 codesign 或 security 命令，无法完成 macOS 打包签名。" >&2
  exit 1
fi

if [[ "${CODESIGN_IDENTITY}" == "-" ]]; then
  if [[ "${ALLOW_ADHOC}" == "true" ]]; then
    SIGN_MODE="adhoc"
  else
    echo "错误：CODESIGN_IDENTITY 设为 \"-\"（ad-hoc 签名），但未显式传入 --allow-adhoc。" >&2
    echo "提示：如需稳定保留辅助功能权限，请先运行 ./scripts/setup-signing-cert.sh 并使用默认固定证书；" >&2
    echo "      若仅临时调试需要 ad-hoc 签名，请显式追加 --allow-adhoc。" >&2
    exit 1
  fi
else
  MATCHING_HASHES="$(find_codesign_hashes "${CODESIGN_IDENTITY}" || true)"
  MATCH_COUNT=0
  if [[ -n "${MATCHING_HASHES}" ]]; then
    MATCH_COUNT="$(printf '%s\n' "${MATCHING_HASHES}" | wc -l | tr -d ' ')"
  fi

  if [[ "${MATCH_COUNT}" -gt 1 ]]; then
    echo "错误：钥匙串中存在 ${MATCH_COUNT} 张同名代码签名证书 \"${CODESIGN_IDENTITY}\"，会导致签名歧义：" >&2
    printf '%s\n' "${MATCHING_HASHES}" | sed 's/^/  - /' >&2
    echo "请打开「钥匙串访问」→「登录」删除多余重复证书后再重试。" >&2
    exit 1
  elif [[ "${MATCH_COUNT}" -eq 1 ]]; then
    SIGN_MODE="fixed"
    SIGN_HASH="${MATCHING_HASHES}"
    echo "==> 已检测到固定代码签名证书: \"${CODESIGN_IDENTITY}\" (${SIGN_HASH})"
  else
    if [[ "${ALLOW_ADHOC}" == "true" ]]; then
      SIGN_MODE="adhoc"
      echo "⚠️  警告：未在钥匙串中找到固定证书 \"${CODESIGN_IDENTITY}\"，已按 --allow-adhoc 回退到 ad-hoc 签名。"
      echo "   注意：ad-hoc 签名每次重编译都会改变 CDHash，可能导致辅助功能权限失效。"
    else
      echo "错误：未在本机钥匙串中找到固定代码签名证书 \"${CODESIGN_IDENTITY}\"。" >&2
      echo "" >&2
      echo "请先执行以下命令初始化本机固定代码签名证书（首次使用或迁移到新 Mac 只需执行一次）：" >&2
      echo "  ./scripts/setup-signing-cert.sh" >&2
      echo "" >&2
      echo "若仅为临时测试且明确接受重编译后辅助功能权限失效，可显式回退 ad-hoc 签名：" >&2
      echo "  $0 --allow-adhoc" >&2
      exit 1
    fi
  fi
fi

echo "==> 编译 Release 版本 (${APP_NAME})..."
cd "${REPO_ROOT}"
swift build -c release

BIN_DIR="$(swift build -c release --show-bin-path)"
BINARY_PATH="${BIN_DIR}/${APP_NAME}"
if [[ ! -x "${BINARY_PATH}" ]]; then
  echo "错误：未找到编译产物 ${BINARY_PATH}" >&2
  exit 1
fi

echo "==> 组装 .app Bundle..."
rm -rf "${STAGING_DIR}"
mkdir -p "${STAGING_APP}/Contents/MacOS" "${STAGING_APP}/Contents/Resources"
cp "${BINARY_PATH}" "${STAGING_APP}/Contents/MacOS/${APP_NAME}"
chmod +x "${STAGING_APP}/Contents/MacOS/${APP_NAME}"
cp "${REPO_ROOT}/Resources/Info.plist" "${STAGING_APP}/Contents/Info.plist"
printf 'APPL????' > "${STAGING_APP}/Contents/PkgInfo"

if [[ "${SIGN_MODE}" == "fixed" ]]; then
  echo "==> 使用固定证书执行代码签名 (\"${CODESIGN_IDENTITY}\")..."
  codesign --force --deep --sign "${CODESIGN_IDENTITY}" "${STAGING_APP}"
else
  echo "==> 执行 ad-hoc 代码签名 (--allow-adhoc)..."
  codesign --force --deep --sign - "${STAGING_APP}"
fi

# 仅退出旧版 QwenWorkSwitcher 自身，绝不触碰千问办公与豆包进程
if pgrep -x "${APP_NAME}" >/dev/null 2>&1; then
  echo "==> 停止运行中的旧版 ${APP_NAME}..."
  pkill -x "${APP_NAME}" || true
  sleep 0.5
fi

echo "==> 安装到 ${INSTALL_PATH}..."
rm -rf "${INSTALL_PATH}"
ditto "${STAGING_APP}" "${INSTALL_PATH}"

echo "==> 校验已安装应用签名 (${INSTALL_PATH})..."
DV_OUTPUT="$(codesign -dv "${INSTALL_PATH}" 2>&1)"
DVV_OUTPUT="$(codesign -dvv "${INSTALL_PATH}" 2>&1)"
REQ_OUTPUT="$(codesign -d -r - "${INSTALL_PATH}" 2>&1)"

if [[ "${SIGN_MODE}" == "fixed" ]]; then
  if grep -qE "Signature=adhoc|flags=.*\(adhoc\)" <<<"${DV_OUTPUT}"; then
    echo "错误：安装后签名校验失败，${INSTALL_PATH} 仍为 ad-hoc 签名！" >&2
    echo "${DV_OUTPUT}" >&2
    exit 1
  fi

  if ! grep -q "Identifier=${BUNDLE_ID}" <<<"${DV_OUTPUT}"; then
    echo "错误：安装后签名校验失败，未检测到 Identifier=${BUNDLE_ID}。" >&2
    echo "${DV_OUTPUT}" >&2
    exit 1
  fi

  if ! grep -q "Authority=${CODESIGN_IDENTITY}" <<<"${DVV_OUTPUT}"; then
    echo "错误：安装后签名校验失败，未检测到 Authority=${CODESIGN_IDENTITY}。" >&2
    echo "${DVV_OUTPUT}" >&2
    exit 1
  fi

  if grep -qi "cdhash" <<<"${REQ_OUTPUT}"; then
    echo "错误：安装后 Designated Requirement 仍依赖易变 cdhash，未能稳定绑定证书：" >&2
    echo "${REQ_OUTPUT}" >&2
    exit 1
  fi

  if ! grep -q "identifier \"${BUNDLE_ID}\"" <<<"${REQ_OUTPUT}"; then
    echo "错误：安装后 Designated Requirement 缺少 Bundle Identifier 锚定：" >&2
    echo "${REQ_OUTPUT}" >&2
    exit 1
  fi

  codesign --verify --deep --strict "${INSTALL_PATH}"

  echo "✅ 固定代码签名校验通过："
  echo "${DVV_OUTPUT}" | grep -E '^(Identifier|CodeDirectory|Signature|Authority|Signed Time)[= ]' | sed 's/^/    /'
  echo "${REQ_OUTPUT}" | sed 's/^/    /'
else
  codesign --verify --deep --strict "${INSTALL_PATH}"
  echo "⚠️  已完成 ad-hoc 签名校验（非固定证书）："
  echo "${DV_OUTPUT}" | grep -E '^(Identifier|CodeDirectory|Signature)[= ]' | sed 's/^/    /'
fi

echo "✅ 安装完成: ${INSTALL_PATH}"

if [[ "${LAUNCH_AFTER_INSTALL}" == "true" ]]; then
  echo "==> 启动 ${INSTALL_PATH}..."
  open "${INSTALL_PATH}"
fi
