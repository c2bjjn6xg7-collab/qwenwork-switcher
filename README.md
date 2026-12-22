# QwenWorkSwitcher（千问办公 & 豆包桌面端纯菜单栏切号小工具）

原生 macOS 纯菜单栏下拉切号工具（Swift + AppKit `NSStatusBar` / `NSMenu`，无 Dock 图标 `LSUIElement = true`，零第三方依赖），在**同一个顶部菜单栏图标下**同时支持：
- **千问办公**（`cn.qwenwork.desktop.mac`）多账号切换、新增登录、保存命名与放弃恢复主力；
- **豆包桌面端**（`com.bot.pc.doubao`）多账号切换、新增登录、保存命名、放弃恢复主力与每日签到页便捷入口。

## 目录与数据约定

- **数据根目录**：`~/Library/Application Support/`
- **千问办公**：
  - 当前活跃目录：`~/Library/Application Support/QwenWorkCN`
  - 归档槽位目录：`~/Library/Application Support/QwenWorkCN.<槽位名>`
  - 状态文件：`~/.qwenwork-switcher/state.json`
- **豆包桌面端**：
  - 当前活跃目录：`~/Library/Application Support/Doubao`
  - 归档槽位目录：`~/Library/Application Support/Doubao.<槽位名>`（支持完整手机号或自定义简称）
  - 状态文件：`~/.qwenwork-switcher/doubao-state.json`
  - 切号/新增时同步清理外层防串扰缓存：
    - `~/Library/Caches/Doubao`
    - `~/Library/Caches/com.bot.pc.doubao.browser`
    - `~/Library/HTTPStorages/com.bot.pc.doubao.browser`
- **开机自启配置**：`~/Library/LaunchAgents/com.qwenwork.switcher.plist`

## 核心特性与安全红线

- **极简纯图标与双应用分区菜单栏**：顶部状态栏采用固定窄宽度（`NSStatusItem.squareLength`）极简纯图标显示（不拼接账号文字，避免被 MacBook 屏幕刘海挤出视野）；鼠标悬停时通过 `toolTip` 多行展示双应用完整当前账号与运行状态（切号进行中切换为同步图标并更新悬停提示）；点击展开的下拉菜单按【千问办公】与【豆包桌面端】分区，主力账号置顶，当前账号带勾选 `✓`。
- **千问办公优雅退出加固**：
  - 严禁向千问办公主进程发送 `SIGTERM`，通过 `System Events` 点击菜单栏「退出」项，并结合 AX 与 `System Events` 遍历 `windows of process "QwenWorkCN"` 点击无标题确认窗中的 `button "退出"`，确认全进程退出后再原子改名。
- **豆包桌面端优雅退出与隔离**：
  - 通过 AppleScript `tell application id "com.bot.pc.doubao" to quit` 优雅退出豆包主进程（最长等待 10 秒）；
  - 仅精准匹配 `/Applications/Doubao.app/Contents/Helpers/豆包.app` 温和结束菜单栏常驻助手进程（绝不宽泛匹配 `doubao`，**严禁触碰 `doubao_cli` 进程与目录**）；
  - 严禁触碰 `~/Doubao`、`~/.doubao` 与 macOS Keychain；
  - 严禁使用 `--user-data-dir`，始终通过默认路径携带 `--force-renderer-accessibility` 启动。
- **原子改名与冲突保护**：改名前强制校验源目录存在、目标目录不存在且无命名冲突；第二步改名失败时自动回滚第一步，绝不覆盖已有账号。

## 构建、测试与安装

```bash
# 1. 运行基于临时目录的自动化单元测试（绝不触碰真实账号与缓存目录）
./scripts/run-tests.sh
# 或直接使用：swift run QwenWorkSwitcherTests

# 2. 首次在本机初始化固定代码签名证书（幂等，已存在会自动复用）
./scripts/setup-signing-cert.sh

# 3. 编译 Release 并使用固定签名安装到 /Applications/QwenWorkSwitcher.app
./scripts/build-and-install.sh

# 或安装并立即启动
./scripts/build-and-install.sh --launch
# 4. 仅构建对外分享版 Universal Binary ZIP（输出到 dist/，不触碰 /Applications 与本机钥匙串）
./scripts/build-share-release.sh
```

### 固定本机代码签名证书与新 Mac（如 Mac mini）迁移说明

- **为什么需要固定签名**：如果使用 `codesign -s -`（ad-hoc 签名），每次重新编译后二进制的 `CDHash` 都会改变，macOS TCC 辅助功能权限会失效，被迫删除并重新授权。使用固定自签名证书 `QwenWorkSwitcher Local Dev` 后，应用会生成稳定的 Designated Requirement（绑定 `identifier "com.qwenworkswitcher.app"` 与固定证书指纹），后续重复编译安装不再掉落辅助功能权限。
- **证书生成与安全约定**：`./scripts/setup-signing-cert.sh` 仅在系统临时目录中生成 10 年期（3650 天、RSA 2048、SHA-256、Code Signing）自签名证书，导入当前用户的 `login.keychain-db`（自动授权 `/usr/bin/codesign` 与 `/usr/bin/security`），退出时自动彻底删除临时私钥与 `.p12` 文件，**绝不写入仓库或提交进 Git**。
- **自定义证书或临时回退**：
  - 可通过环境变量 `CODESIGN_IDENTITY="<证书名>"` 指定自定义代码签名证书（默认 `QwenWorkSwitcher Local Dev`）。
  - 若目标证书不存在，`build-and-install.sh` 默认会中止并提示先执行 `./scripts/setup-signing-cert.sh`；若仅为临时调试且接受重编译掉权限，可显式传入 `./scripts/build-and-install.sh --allow-adhoc` 回退到 ad-hoc 签名。
- **可选的一步钥匙串信任操作**：证书导入后即可直接完成本地固定签名与严格校验。由于 `security add-trusted-cert` 会触发系统认证弹窗，脚本不会自动调用以免阻塞；如希望 `security find-identity -v -p codesigning` 亦将其显示为受信任身份，可打开「钥匙串访问」→「登录」→「我的证书」→ 双击 `QwenWorkSwitcher Local Dev` → 展开「信任」→ 将「代码签名」设为「始终信任」。
- **迁移到新 Mac（例如 Mac mini）**：
  1. 在新 Mac 拉取仓库后，先运行一次 `./scripts/setup-signing-cert.sh` 初始化该机器上的固定证书（或从旧 Mac 钥匙串导出 `.p12` 并在新 Mac 登录钥匙串导入同名证书）。
  2. 运行 `./scripts/build-and-install.sh --launch` 完成固定签名编译安装。
  3. 在新 Mac 的「系统设置 → 隐私与安全性 → 辅助功能」中授予 `QwenWorkSwitcher` 权限一次即可，此后在该机器上反复更新重编译均无需重复授权。

## 权限说明

- **辅助功能权限**：千问办公退出时会弹出原生确认窗口，需要在「系统设置 → 隐私与安全性 → 辅助功能」中允许 `QwenWorkSwitcher`。从旧版 ad-hoc 签名首次切换到固定本机签名证书后，请在「辅助功能」列表中移除并重新添加一次 `QwenWorkSwitcher`；此后使用同一固定证书重编译安装将保持稳定的签名与 Designated Requirement，不再丢失辅助功能授权（仅当使用 `--allow-adhoc` 回退时才会在重编译后失效）。
- **自动化权限**：首次触发千问办公或豆包桌面端退出时，如系统提示允许控制 `System Events` 或 `Doubao`，点击允许即可。未授予权限时，工具不会强制结束进程或修改任何账号目录。
