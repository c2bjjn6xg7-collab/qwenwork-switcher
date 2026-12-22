#!/usr/bin/env bash
set -euo pipefail

CERT_NAME="${CODESIGN_IDENTITY:-QwenWorkSwitcher Local Dev}"
CERT_DAYS=3650
PROBE_BUNDLE_ID="com.qwenworkswitcher.app"
TMP_DIR=""

cleanup_tmp_dir() {
  if [[ -n "${TMP_DIR}" && -d "${TMP_DIR}" ]]; then
    rm -rf "${TMP_DIR}"
  fi
}

trap cleanup_tmp_dir EXIT INT TERM

# 解析用户 login keychain 路径
resolve_login_keychain() {
  local default_path="${HOME}/Library/Keychains/login.keychain-db"
  if [[ -f "${default_path}" ]]; then
    printf '%s\n' "${default_path}"
    return 0
  fi

  local legacy_path="${HOME}/Library/Keychains/login.keychain"
  if [[ -f "${legacy_path}" ]]; then
    printf '%s\n' "${legacy_path}"
    return 0
  fi

  local detected
  detected="$(security default-keychain -d user 2>/dev/null | sed -E 's/^[[:space:]]*"//; s/"[[:space:]]*$//' || true)"
  if [[ -n "${detected}" ]]; then
    printf '%s\n' "${detected}"
    return 0
  fi

  echo "错误：未找到用户 login keychain（${default_path}）" >&2
  return 1
}

# 查找指定名称的代码签名身份 SHA-1 列表（去重，包含未标记“始终信任”的自签名证书）
find_matching_hashes() {
  local keychain="$1"
  local identity_name="$2"
  security find-identity -p codesigning "${keychain}" 2>/dev/null \
    | awk -v target="\"${identity_name}\"" '
        index($0, target) > 0 && $2 ~ /^[0-9A-Fa-f]{40}$/ {
          if (!seen[$2]++) {
            print $2
          }
        }
      '
}

# 检查指定名称是否已处于系统受信任代码签名身份列表中（security find-identity -v）
is_valid_trusted_identity() {
  local keychain="$1"
  local identity_name="$2"
  security find-identity -v -p codesigning "${keychain}" 2>/dev/null \
    | awk -v target="\"${identity_name}\"" '
        index($0, target) > 0 && $2 ~ /^[0-9A-Fa-f]{40}$/ { found = 1 }
        END { exit(found ? 0 : 1) }
      '
}

# 使用临时二进制验证 codesign 签名与 Designated Requirement 稳定性
verify_signing_capability() {
  local identity_name="$1"
  local tmp_dir="$2"
  local probe_bin="${tmp_dir}/codesign-probe"

  cp /usr/bin/true "${probe_bin}"
  chmod +x "${probe_bin}"

  echo "==> 验证使用固定证书执行本地代码签名..."
  local sign_output
  if ! sign_output="$(codesign --force --deep --sign "${identity_name}" -i "${PROBE_BUNDLE_ID}" "${probe_bin}" 2>&1)"; then
    echo "错误：使用证书 \"${identity_name}\" 执行 codesign 失败：" >&2
    echo "${sign_output}" >&2
    echo "" >&2
    echo "若系统钥匙串尚未授权 /usr/bin/codesign 访问私钥，或证书信任策略限制签名，请手动完成一步操作：" >&2
    echo "  1. 打开「钥匙串访问」→ 左侧选择「登录」→「我的证书」" >&2
    echo "  2. 双击「${identity_name}」→ 展开「信任」→ 将「代码签名」设为「始终信任」" >&2
    echo "  3. 若弹窗提示访问私钥，请点击「始终允许」，然后重新运行本脚本验证。" >&2
    return 1
  fi

  local dv_output req_output verify_output
  dv_output="$(codesign -dvv "${probe_bin}" 2>&1)"
  req_output="$(codesign -d -r - "${probe_bin}" 2>&1)"

  if grep -qE "Signature=adhoc|flags=.*\(adhoc\)" <<<"${dv_output}"; then
    echo "错误：签名校验失败，结果仍为 ad-hoc 签名。" >&2
    echo "${dv_output}" >&2
    return 1
  fi

  if ! grep -q "Authority=${identity_name}" <<<"${dv_output}"; then
    echo "错误：签名校验失败，未检测到预期的 Authority=${identity_name}。" >&2
    echo "${dv_output}" >&2
    return 1
  fi

  if grep -qi "cdhash" <<<"${req_output}"; then
    echo "错误：Designated Requirement 仍包含易变 cdhash，无法稳定保留辅助功能权限：" >&2
    echo "${req_output}" >&2
    return 1
  fi

  if ! grep -q "identifier \"${PROBE_BUNDLE_ID}\"" <<<"${req_output}"; then
    echo "错误：Designated Requirement 缺少 Bundle Identifier 锚定：" >&2
    echo "${req_output}" >&2
    return 1
  fi

  if ! verify_output="$(codesign --verify --deep --strict "${probe_bin}" 2>&1)"; then
    echo "错误：codesign --verify --deep --strict 未通过：" >&2
    echo "${verify_output}" >&2
    return 1
  fi

  echo "    Designated Requirement 预览："
  echo "${req_output}" | sed 's/^/      /'
  return 0
}

main() {
  if ! command -v security >/dev/null 2>&1 || ! command -v codesign >/dev/null 2>&1; then
    echo "错误：本脚本仅支持 macOS（需要 security 与 codesign 命令）。" >&2
    exit 1
  fi

  local openssl_bin="/usr/bin/openssl"
  if [[ ! -x "${openssl_bin}" ]]; then
    openssl_bin="$(command -v openssl || true)"
  fi
  if [[ -z "${openssl_bin}" ]]; then
    echo "错误：未找到 openssl 命令。" >&2
    exit 1
  fi

  local login_keychain
  login_keychain="$(resolve_login_keychain)"

  # 在临时目录中操作，结束时自动彻底清理（严禁向仓库写入任何密钥或证书文件）
  umask 077
  TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/qwenwork-signing-cert.XXXXXX")"

  local existing_hashes
  existing_hashes="$(find_matching_hashes "${login_keychain}" "${CERT_NAME}" || true)"
  local hash_count=0
  if [[ -n "${existing_hashes}" ]]; then
    hash_count="$(printf '%s\n' "${existing_hashes}" | wc -l | tr -d ' ')"
  fi

  if [[ "${hash_count}" -gt 1 ]]; then
    echo "错误：在 ${login_keychain} 中发现 ${hash_count} 张同名证书 \"${CERT_NAME}\"，会导致 codesign 产生歧义：" >&2
    printf '%s\n' "${existing_hashes}" | sed 's/^/  - /' >&2
    echo "请打开「钥匙串访问」→「登录」删除多余重复项，仅保留一张后再重新运行。" >&2
    exit 1
  fi

  if [[ "${hash_count}" -eq 1 ]]; then
    echo "✅ 已存在固定代码签名证书：\"${CERT_NAME}\" (${existing_hashes})，直接复用，不重复生成。"
  else
    echo "==> 在临时目录生成自签名代码签名证书：\"${CERT_NAME}\"..."
    local cnf_path="${TMP_DIR}/openssl.cnf"
    local key_path="${TMP_DIR}/cert.key"
    local cert_path="${TMP_DIR}/cert.pem"
    local p12_path="${TMP_DIR}/cert.p12"

    cat > "${cnf_path}" <<EOF
[ req ]
default_bits       = 2048
distinguished_name = req_dn
x509_extensions    = v3_codesign
prompt             = no

[ req_dn ]
CN = ${CERT_NAME}

[ v3_codesign ]
basicConstraints       = critical,CA:FALSE
keyUsage               = critical,digitalSignature
extendedKeyUsage       = critical,codeSigning
subjectKeyIdentifier   = hash
EOF

    "${openssl_bin}" req -x509 -newkey rsa:2048 -sha256 -days "${CERT_DAYS}" -nodes \
      -keyout "${key_path}" \
      -out "${cert_path}" \
      -config "${cnf_path}" >/dev/null 2>&1

    # 生成一次性随机密码，仅在内存中传递，不落盘、不输出
    local p12_pass
    p12_pass="$("${openssl_bin}" rand -hex 24)"

    local pkcs12_args=(
      pkcs12 -export
      -inkey "${key_path}"
      -in "${cert_path}"
      -name "${CERT_NAME}"
      -passout "pass:${p12_pass}"
      -out "${p12_path}"
    )
    # 兼容 OpenSSL 3.x：macOS security import 默认依赖传统 PKCS#12 加密算法
    if "${openssl_bin}" version 2>/dev/null | grep -qE '^OpenSSL 3\.'; then
      pkcs12_args+=(-legacy)
    fi

    "${openssl_bin}" "${pkcs12_args[@]}" >/dev/null 2>&1

    echo "==> 导入证书到用户登录钥匙串 (${login_keychain})..."
    security import "${p12_path}" \
      -k "${login_keychain}" \
      -P "${p12_pass}" \
      -f pkcs12 \
      -T /usr/bin/codesign \
      -T /usr/bin/security >/dev/null

    existing_hashes="$(find_matching_hashes "${login_keychain}" "${CERT_NAME}" || true)"
    if [[ -z "${existing_hashes}" ]]; then
      echo "错误：证书已导入但未能通过 security find-identity -p codesigning 检索到 \"${CERT_NAME}\"。" >&2
      exit 1
    fi
    echo "✅ 证书导入成功：\"${CERT_NAME}\" (${existing_hashes})"
  fi

  verify_signing_capability "${CERT_NAME}" "${TMP_DIR}"

  if is_valid_trusted_identity "${login_keychain}" "${CERT_NAME}"; then
    echo "✅ 证书已标记为受信任代码签名身份（security find-identity -v -p codesigning 可见）。"
  else
    echo ""
    echo "ℹ️  说明：该自签名证书已可用于稳定本地签名与生成固定 Designated Requirement。"
    echo "   由于 macOS 修改证书信任设置需要人工认证弹窗，本脚本不自动调用 security add-trusted-cert（避免卡死）。"
    echo "   若希望在「钥匙串访问」中将其设为代码签名始终信任（使 security find-identity -v -p codesigning 显示为 1 valid），"
    echo "   可执行以下一步手动操作："
    echo "     打开「钥匙串访问」→「登录」→「我的证书」→ 双击「${CERT_NAME}」→ 展开「信任」→ 将「代码签名」设为「始终信任」。"
  fi

  echo "✅ 固定本机代码签名证书已就绪，临时私钥与证书文件将在退出时自动彻底清除。"
}

main "$@"
