# agys

轻量级原生 macOS 15+ 菜单栏应用，用于查看多账号 Gemini 剩余额度、按需展开全部模型分项额度并一键切换账号。

`agys` 仅提供独立实现的 SwiftUI / AppKit 菜单栏前端界面，不包含任何第三方登录或接口源码，运行时通过调用你本机已安装的 `agyx` CLI 完成账号列表、额度查询与切换操作。

## 特性

- **清晰稳固的菜单栏状态**：以原生 `@2x` 模板图渲染状态栏图标与当前账号的 Gemini 最低剩余额度（`<20%` 低额度与异常状态自动切换图标），始终清晰不丢图。
- **多账号一目了然**：默认展示本地昵称 / 别名 / 邮箱前缀，并以醒目的胶囊标签区分 **Ultra**、**Pro** 与 **Starter / Free** 档位。
- **数字与圆环双视图**：`7d` 与 `5h` 限额严格右对齐；点击顶栏进度环图标可在**数字**与**内嵌百分比圆环**之间一键切换；鼠标悬停在圆环或数字上即可实时查看剩余比例与重置倒计时。
- **单账号独立展开详情**：简洁模式下点击任意账号或右侧箭头即可单独展开，查看 `Gemini`、`Claude/GPT` 等所有模型分组的 `7d` / `5h` 额度、进度条（或圆环）与重置倒计时；右上角按钮支持全局展开 / 收起。
- **一键隐私打码**：点击顶栏小眼睛图标原地打码账号名与邮箱，便于截屏或录屏分享。
- **本地缓存与防风控错峰刷新**：自动持久化缓存账号列表与最近一次额度快照（`~/Library/Application Support/agys/cache.json`），冷启动秒显、网络失败自动保留上次结果不留空；多账号批量刷新采用串行错峰队列（活跃账号优先，其余账号间隔 1.2–2.0 秒依次拉取），避免并发轰炸触发限流。
- **中英文多语言适配**：默认跟随 macOS 系统语言（简体中文 / English），也可在右上角 `•••` 菜单中实时热切换。
- **顶边锚定原生浮动面板**：基于 `NSStatusItem` + 顶边锚定 `NSPanel` 实现，展开或收起时面板顶边紧贴菜单栏不漂移。

## 界面预览

| 圆环模式（深色） | 单账号展开详情（深色） |
| --- | --- |
| ![圆环模式](docs/rings-compact-dark.png) | ![单账号展开](docs/expanded-dark.png) |

| 隐私打码模式（深色） | 紧凑数字模式（浅色） |
| --- | --- |
| ![隐私打码](docs/privacy-dark.png) | ![紧凑模式](docs/compact-light.png) |

## 环境要求

- macOS 15.0+（Apple Silicon 或 Intel）
- Xcode 16+ / Swift 6.0+（仅源码编译时需要）
- 本机已安装可用的 `agyx` CLI（支持 `ls`、`usage <account> --json`、`use`、`add`、`import`、`rm` 子命令）

`agys` 会按以下顺序自动探测 CLI 路径：

1. 环境变量 `AGYS_CLI`（如设置）
2. `~/.local/bin/agyx`
3. `/opt/homebrew/bin/agyx`
4. `/usr/local/bin/agyx`
5. `/Applications/Agyx.app/Contents/MacOS/agyx`
6. `$PATH` 中的 `agyx`

## 构建与安装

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
  - 眼睛：一键打码 / 显示账号名与邮箱
  - 进度环：切换数字 / 圆环展示
  - 布局按钮：全局全部展开 / 切换为简洁列表
  - 刷新按钮：刷新全部账号额度
  - `•••` 菜单：添加账号、导入当前账号、移除备用账号、显示选项、自动刷新周期、退出
- **账号行交互**：
  - 点击左侧圆形编号：编辑该账号的本地昵称（留空恢复默认）
  - 点击账号卡片或最右侧箭头：单独展开 / 收起该账号的各项详细额度
  - 点击行内刷新按钮：仅刷新当前这一账号

## 许可证

本项目代码采用 [MIT License](LICENSE) 开源。`agys` 仅作为本地 CLI 的独立前端封装，不包含也不再分发任何上游 CLI 程序或源码。
