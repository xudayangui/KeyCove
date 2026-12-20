<div align="center">

<img src="docs/app-icon.png" width="128" height="128" alt="KeyCove Icon" />

<h1>KeyCove</h1>

<p><strong>原生 macOS 纯本地离线密码与虚拟钱包助记词管理器</strong></p>
<p>Native, zero-network macOS password &amp; crypto wallet mnemonic manager built with SwiftUI &amp; CryptoKit.</p>

<p>
  <img src="https://img.shields.io/badge/macOS-14%2B-111827?style=flat-square&logo=apple&logoColor=white" alt="macOS 14+" />
  <img src="https://img.shields.io/badge/Arch-Apple%20Silicon%20%26%20Intel-0f766e?style=flat-square" alt="Apple Silicon & Intel" />
  <img src="https://img.shields.io/badge/Version-v1.0.0-10b981?style=flat-square" alt="Version v1.0.0" />
  <img src="https://img.shields.io/badge/Network-Zero--Network%20Offline-2563eb?style=flat-square" alt="Zero-Network Offline" />
  <img src="https://img.shields.io/badge/License-MIT-64748b?style=flat-square" alt="MIT License" />
</p>

<h3>
  <a href="https://github.com/xudayangui/KeyCove/releases/download/v1.0.0/KeyCove-v1.0.0-macOS-universal.dmg">⬇️ 下载 macOS 安装包（DMG · Universal 2）</a>
  &nbsp;·&nbsp;
  <a href="https://github.com/xudayangui/KeyCove/releases/download/v1.0.0/KeyCove-v1.0.0-macOS-universal.zip">下载压缩包（ZIP）</a>
  &nbsp;·&nbsp;
  <a href="https://github.com/xudayangui/KeyCove/releases">全部版本与校验和</a>
</h3>

</div>

---

## 为什么做 KeyCove

很多主流密码管理器需要注册账号、按年订阅、强制云端同步，或者基于 Electron 占用大量内存；而在管理高敏感的**虚拟钱包助记词**与核心账号时，不少人更希望拥有一款**绝对离线、零第三方依赖、开源可审计、拿来就能用**的 macOS 原生工具。

KeyCove 正是为此而生：完全使用系统原生 Swift + SwiftUI + CryptoKit 编写，不申请网络权限、不连接任何服务器，所有密文仅保存在你的本机磁盘，同时兼顾手机谷歌验证器二次保护与 A4 纸质离线备份。

## 核心特性

- **本地强加密存储**：采用 `PBKDF2-HMAC-SHA256`（600,000 次迭代 + 32 字节随机盐）派生密钥，配合 `AES-256-GCM` 认证加密与信封头 AAD 防篡改；密文以 `0600` 权限保存在 `~/Library/Application Support/KeyCove/vault.keycove`。
- **谷歌验证器（Google Authenticator）登录保护**：设置页支持原生二维码扫码绑定与 6 个一次性应急恢复码；开启后解锁页同卡验证主密码与 6 位动态码，支持 2 分钟超时自动清零与连续输错锁定。
- **两栏极简桌面体验**：左侧导航 + 右侧宽敞列表，行内一键复制账号/密码/助记词，单击弹窗查看详情，`⌘/⇧` 多选支持共同编辑；电脑右上角系统菜单栏常驻盾牌小图标。
- **虚拟钱包助记词管理**：专属「钱包助记词」分类，支持 12/24 词自动清洗校验、BIP-39 额外口令与防肩窥 3 列编号网格展示。
- **智能导入、查重与聚合**：两步极简导入，支持 Chrome / Safari / Edge / Firefox CSV 以及 `.txt` / `.rtf` / `.md` 自由文本；自动按「标题 + 账号」标注重复条目，支持按分类或按标题聚合展示。
- **加密备份 & 纸质备份**：支持 `.keycove` 加密备份导出与恢复，以及标准 A4 排版「导出 PDF（`0600` 权限）」与「一键打印」离线纸质保存。
- **使用期安全防护**：剪贴板写入隐私标记并定时自动清空（锁定或退出应用时立即清空）、闲置自动锁定、切后台可选锁定、历史密码记录与回收站。

## 下载与安装

1. 点击上方链接下载 `KeyCove-v1.0.0-macOS-universal.dmg`（或 `.zip`），也可前往 [Releases 页面](https://github.com/xudayangui/KeyCove/releases/latest) 获取对应 `.sha256` 校验文件。
2. （推荐）在终端核对文件完整性：
   ```bash
   shasum -a 256 -c KeyCove-v1.0.0-macOS-universal.dmg.sha256
   ```
3. 双击 `.dmg`（或解压 `.zip`），将 **KeyCove.app** 拖入 **Applications（应用程序）** 文件夹。
4. **首次打开说明**：由于开源免费版未使用付费 Apple Developer 账号公证，macOS 首次启动会拦截提示“无法验证开发者”或“文件已损坏”。任选以下一种方式放行即可：
   - **终端一行命令（推荐）**：
     ```bash
     xattr -cr /Applications/KeyCove.app
     ```
   - **系统设置放行**：先双击一次 KeyCove，再打开「系统设置 → 隐私与安全性」，在底部点击「仍要打开」。

## 从源码构建与打包

```bash
# 本地快速构建（自动运行 14 组单元测试并生成 KeyCove.app）
bash build.sh
open KeyCove.app

# 构建通用双架构（Apple Silicon + Intel）并打包 .dmg / .zip 与 .sha256（产物在 dist/）
bash release.sh
```

## 开源协议

本项目基于 [MIT License](LICENSE) 开源。
