# agys

[English](README.md) | 简体中文

[![License: MITNC-1.0](https://img.shields.io/badge/License-MITNC--1.0-red.svg)](LICENSE)

轻量级原生 macOS 15+ 菜单栏应用，用于查看多账号 Gemini 剩余额度、按需展开全部模型分项额度，并支持一键切换账号。

`agys` 仅提供独立实现的 SwiftUI / AppKit 菜单栏前端界面，自 v0.8.7 起不再依赖任何外部 CLI（包括旧版 `agyx`）：账号列表、额度查询、切换、登录、导入与删除均由 App 原生实现，并自带 `agys` 命令行工具。

## 界面预览

| 圆环模式（深色） | 单账号展开详情（深色） |
| --- | --- |
| ![圆环模式](docs/rings-compact-dark.png) | ![单账号展开](docs/expanded-dark.png) |

| 隐私打码模式（深色） | 紧凑数字模式（浅色） |
| --- | --- |
| ![隐私打码](docs/privacy-dark.png) | ![紧凑模式](docs/compact-light.png) |

## 功能特性

### 菜单栏与原生面板
- **清晰稳固的状态栏显示**：以原生 `@2x` 模板图渲染状态栏图标与当前账号的 Gemini 最低剩余额度（低于 20% 或刷新异常时自动切换图标），高分屏下清晰不模糊。
- **账号头像与额度变色**：每个账号行显示 Google 头像（本地缓存，拉取失败回退数字圆圈，隐私模式下隐藏）。额度圆环/进度条默认蓝色，≤30% 变橙，≤10% 变红。
- **顶边锚定浮动面板**：基于 `NSStatusItem` + 顶边锚定 `NSPanel` 实现，展开或收起账号详情时面板顶边紧贴菜单栏不漂移，点击状态栏图标顺畅显隐切换。

### 额度展示与隐私保护
- **多账号一目了然**：展示本地昵称 / 别名 / 邮箱前缀，并以胶囊标签区分 **Ultra**、**Pro** 与 **Starter** 档位。
- **数字与圆环双视图**：`7d` 与 `5h` 限额严格右对齐，一键在数字与内嵌百分比圆环之间切换；悬停即可查看精确剩余比例与重置倒计时。
- **单账号按需展开详情**：点击任意账号卡片或右侧箭头可单独展开查看 `Gemini`、`Claude/GPT` 等模型分组详情；顶栏按钮支持一键全局展开或收起。
- **一键隐私打码**：原地打码账号名与邮箱，便于截屏或录屏分享。

### 本地缓存与防风控刷新
- **本地持久化缓存**：自动保存账号列表与最近一次额度快照（`~/Library/Application Support/agys/cache.json`），冷启动秒显、断网或失败时保留上次数据。
- **错峰串行队列与防重**：批量刷新按活跃账号优先、其余账号间隔 1.2–2.0 秒串行拉取，实时显示刷新队列进度并防止重复点击入队。
- **打开面板自动重刷失败项**：点击菜单栏打开面板时，自动将上次刷新失败（带 `⚠️` 标记）的账号重新加入错峰队列刷一遍；后台定时轮询仍保持指数退避。

### 多账号防串号与多语言
- **切号前风险确认与原生进程精准识别**：点击切换账号前通过 `Darwin/libproc` 与日志头扫描实时检测 `Antigravity` 桌面端及运行中的 `agy` 终端进程（精准过滤已在目标账号下的会话），弹出确认框提醒中断风险（默认取消不切）；切号后横幅分级展示已确认旧账号与未知会话，混合列表下提供「关闭旧账号」避免误杀未知终端。
- **可选账号锁定（防旧终端覆写）**：在 `•••` 菜单开启**「锁定当前账号（防旧终端覆写）」**后，每 10 秒纯本地校验 Keychain（不请求远端额度接口），被旧 `agy` 刷新 token 覆写时自动恢复锁定账号，同时兼容终端主动 `agys use` 切号。
- **中英文双语**：默认跟随 macOS 系统语言（English / 简体中文），可在 `•••` 菜单实时热切换。
- **内置应用内自动更新**：每 12 小时静默检查 GitHub Releases（也可在 `•••` 菜单手动点击检查更新），点击「更新并重启」后自动下载 Universal 压缩包，完成 SHA-256、Bundle ID 与签名校验后原子替换并重启新版（失败自动回滚）。

## 环境要求

- macOS 15.0 及以上（Apple Silicon 与 Intel 通用）
- 已安装 [Antigravity](https://antigravity.google) 的 `agy`，并至少登录过一次（agys 切换的就是 `agy` 使用的账号）
- Xcode 16+ / Swift 6.0+（仅源码编译时需要）

### 命令行工具

`agys.app` 自带 `agys` 命令行，位于 `agys.app/Contents/MacOS/agys-cli`。在 `•••` 菜单点「安装命令行工具 agys」，会在 `~/.local/bin/agys` 建立指向它的链接（原有同名文件会先改名为 `agys.bak-<时间>`），App 更新后自动跟随。请确认 `~/.local/bin` 在 `PATH` 中。

```text
agys ls                      列出账号（* 为 agy 当前使用的账号）
agys usage [账号…] [--json]   查询额度
agys use 账号 [-y]            把 agy 切到该账号
agys 账号 [agy 参数…]          切号并启动 agy（同 agys run）
agys start                   用当前账号启动 agy
agys restart 账号             在 agys 启动的 agy 会话里切号并接着原对话重启
agys add [--alias 名字]       在浏览器登录新的 Google 账号
agys import [--alias 名字]    保存 agy 当前登录的账号
agys alias 账号 名字          设置简称
agys rm 账号                  删除已保存的账号
```

> **请用「添加账号」/ `agys add` 添加账号。** 只在新版 `agy`（1.5.30+，如 `agy login`）里登录过、再导入进来的账号，查不到 Gemini / Claude 额度：Google 对这种登录不返回分组额度。遇到这种情况 agys 会提示，用「添加账号」把同一个账号重新登录一次即可。

「账号」可以是 `agys ls` 里的序号、邮箱、简称、唯一前缀或 `next`。数据与旧版兼容（`~/.config/agys/` 与钥匙串中的 `agys` 条目；旧的 `~/.config/agyx/` 作为兜底读取）。

> **只有一个账号，菜单栏却只显示 `—`？** 菜单栏跟随 `agys ls` 里带 `*` 的账号（即 `agy` 当前登录的账号）。若没有任何账号带 `*`（比如只执行过 `add`），会退回显示所有账号里最低的剩余额度。执行 `agys use 1` 可把该账号设为当前账号。

## 安装方式

### 方式一：从 GitHub Releases 下载安装包（推荐）

1. 前往 [GitHub Releases](https://github.com/gongchunru/agys/releases/latest) 下载最新的 `.dmg` 或 `.zip` 安装包。
2. 打开 `.dmg` 将 `agys.app` 拖入「应用程序」目录（或解压 `.zip` 放入 `~/Applications` / `/Applications`）。
3. 启动 `agys.app`。

> **关于 macOS 安全提示（Gatekeeper）**：Release 安装包采用本地临时签名（未经过 Apple 公证）。若首次打开提示“无法验证开发者”或“已损坏”，请执行以下命令移除隔离属性后重新打开：
>
> ```bash
> xattr -dr com.apple.quarantine /Applications/agys.app
> ```
>
> *（如安装在用户目录，请将路径替换为 `~/Applications/agys.app`。）*

### 方式二：源码编译安装

```bash
git clone https://github.com/gongchunru/agys.git
cd agys

# 运行单元测试
swift test

# 编译 Release 版本并本地临时签名
./build.sh

# 安装到用户应用目录并启动
ditto .build/agys.app ~/Applications/agys.app
open ~/Applications/agys.app
```

## 常用操作

- **顶栏图标（从左到右）**：
  - **眼睛**：一键打码 / 恢复显示账号名与邮箱
  - **进度环**：切换数字 / 圆环视图
  - **布局按钮**：全局展开全部账号 / 切回简洁列表
  - **刷新按钮**：按错峰队列刷新全部账号额度
  - **`•••` 菜单**：添加账号、导入当前账号、移除备用账号、显示选项、锁定当前账号、自动检查更新与手动检查更新、自动刷新周期、界面语言、退出
- **账号行操作**：
  - **左侧圆形编号**：点击编辑本地昵称（留空恢复默认）
  - **账号卡片或最右侧箭头**：单独展开 / 收起该账号的全部模型分项额度
  - **行内刷新按钮**：仅刷新当前这一账号
  - **切换按钮**：调用 `agys use` 切换当前激活账号

## 许可证

本项目代码采用 [MIT + NO CLAUDE License (MITNC-1.0)](LICENSE)（`LicenseRef-MITNC-1.0`，source-available）许可发布。`agys` 为独立实现，不包含也不分发任何上游程序或源码；运行时从本机已安装的 `agy` 中读取 OAuth 客户端信息。
