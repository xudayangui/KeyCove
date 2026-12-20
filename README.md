# KeyCove

纯本地、零联网的 macOS 原生密码与虚拟钱包助记词管理器（Swift + SwiftUI + CryptoKit，零第三方依赖）。

> **立即下载**：[**点击前往最新版下载页（GitHub Releases）**](https://github.com/xudayangui/KeyCove/releases/latest) · [**直接下载 v1.0.0 安装包 (.dmg)**](https://github.com/xudayangui/KeyCove/releases/download/v1.0.0/KeyCove-v1.0.0-macOS-universal.dmg)
> 支持 Apple Silicon 与 Intel（macOS 14.0+），安装后首次打开如被系统拦截，请在终端运行 `xattr -cr /Applications/KeyCove.app`。

## 核心特性

- **本地强加密存储**：`PBKDF2-HMAC-SHA256`（600,000 次迭代 + 32 字节随机盐）派生密钥，`AES-256-GCM` 认证加密（信封头部 AAD 防篡改），以 `0600` 权限保存在 `~/Library/Application Support/KeyCove/vault.keycove`。
- **谷歌验证器（Google Authenticator）登录保护**：设置页支持原生二维码扫码绑定与 6 个一次性应急恢复码；开启后主密码与 6 位动态码同卡验证解锁（支持 2 分钟超时清零与连续输错锁定）。
- **两栏极简桌面体验**：左侧导航 + 右侧宽敞列表，行内一键复制账号/密码/助记词，单击弹窗查看详情，`⌘/⇧` 多选支持共同编辑；右上角系统菜单栏常驻盾牌小图标。
- **虚拟钱包助记词管理**：专属「钱包助记词」分类，支持 12/24 词自动清洗校验、BIP-39 额外口令、防肩窥 3 列编号网格展示。
- **智能导入、查重与聚合**：两步极简导入，支持 Chrome / Safari / Edge / Firefox CSV 以及 `.txt` / `.rtf` / `.md` 自由文本；自动按「标题 + 账号」标注重复条目，支持按分类或按标题聚合展示。
- **加密备份 & 纸质备份**：支持 `.keycove` 加密备份导出与恢复，以及标准 A4 排版「导出 PDF（`0600` 权限）」与「一键打印」离线纸质保存。
- **使用期安全防护**：剪贴板写入隐私标记并定时自动清空（锁定或退出应用时立即清空）、闲置自动锁定、切后台可选锁定、历史密码记录与回收站。

## 下载与安装（macOS 14.0+，支持 Apple Silicon 与 Intel）

1. 前往 [**Releases 下载页**](https://github.com/xudayangui/KeyCove/releases/latest)，下载最新的 `KeyCove-vX.Y.Z-macOS-universal.dmg`（以及可选的 `.sha256` 校验文件）。
2. （推荐）在终端核对完整性：
   ```bash
   shasum -a 256 -c KeyCove-v1.0.0-macOS-universal.dmg.sha256
   ```
3. 双击 `.dmg`，将 **KeyCove.app** 拖入 **Applications（应用程序）** 文件夹。
4. **首次打开说明**：由于开源免费版未使用付费 Apple Developer 账号公证，macOS 首次启动会拦截提示“无法验证开发者”或“文件已损坏”。任选以下一种方式放行即可：
   - **终端一行命令（推荐）**：
     ```bash
     xattr -cr /Applications/KeyCove.app
     ```
   - **系统设置放行**：先双击一次 KeyCove，再打开「系统设置 → 隐私与安全性」，在底部点击「仍要打开」。

> 所有数据仅加密存储在你本机的 `~/Library/Application Support/KeyCove/vault.keycove`，不联网、不上传，完全开源可审计。

## 从源码构建与打包

```bash
# 本地快速构建（自动运行 14 组单元测试并生成 KeyCove.app）
bash build.sh
open KeyCove.app

# 构建通用双架构（Apple Silicon + Intel）并打包 .dmg 与 .sha256（产物在 dist/）
bash release.sh
```

## 开源协议

本项目基于 [MIT License](LICENSE) 开源。
