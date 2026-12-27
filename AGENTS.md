# Parcel：给 AI 助手的协作说明

所有 AI 助手（Claude、ChatGPT / Codex、Gemini 等）开始工作前先读这份文件，再读 [开发日志](docs/DEVLOG.md) 最上面的「当前状态」。

## 项目是什么

Parcel 是一个面向容易放弃时间管理的人（包括 ADHD 用户）的**状态感知型自适应排程**工具：用户可以用自然语言输入任务，系统自动排程，状态变化后一键重排，计划没完成不算失败。AI 只负责理解输入和解释排程，具体排程由确定性的规则排程器完成。

## 仓库结构

| 目录 | 内容 | 检查方式 |
|---|---|---|
| `desktop/` | Windows / Python（Tkinter）桌面版：番茄钟、自动排程、Notion 同步。设计见 `desktop/DESIGN.md` | `cd desktop && python -m unittest discover -s tests`（需要 Python 3.11+） |
| `mobile/` | SwiftUI 原生 iPhone 版，iOS 18+，说明见 `mobile/README.md` | 见下方 |
| `mcp/` | 本机 MCP 服务器（Node，无依赖）：让 AI 读任务、某一天、目标和专注记录，加任务和固定事件。说明见 `mcp/README.md` | `node --test mcp/*.test.mjs` |
| `supabase/`、`cloud/` | 云函数（小P `parse`、远程 MCP `mcp`）和数据库迁移；`cloud/` 是它们的测试 | `cd cloud && npm test` |
| `web/connect/` | 连接远程 MCP 时的授权页（静态页面） | — |
| `docs/DEVLOG.md` | 开发日志：当前状态、待办、每次工作的记录 | — |

另有一个 Expo / React Native 原型，没有放进这个仓库。

### mobile 检查

```sh
cd mobile
xcrun swiftc Core/*.swift Tests/CoreChecks.swift -o /tmp/parcel-core-checks && /tmp/parcel-core-checks
xcodebuild -project ParcelMobile.xcodeproj -scheme ParcelMobile \
  -destination 'platform=iOS Simulator,name=iPhone 16' CODE_SIGNING_ALLOWED=NO build
```

需要 Xcode 16.3 或更新版本。

## 规则

1. **这是公开仓库。** 不要提交任何个人数据：真实的待办、专注记录、作息或健康数据、Notion token、`*.notion.json`、Apple 开发者团队 ID。产品背景里的个人研究资料存放在仓库之外，由项目所有者按需提供。
2. 改动在新分支上进行，通过 PR 合并进 `main`。不要直接推到 `main`。
3. 推送、合并、发布、删除数据之前，先问项目所有者。
4. 排程逻辑放在 `Core/`（mobile）或 `parcel_core.py`（desktop），界面代码不要直接改排程规则。
5. **界面：Avoid unnecessary secondary labels and descriptions. Let the layout do the explaining.** 不加多余的小标题、副标题和说明文字，让布局自己说明。只有不写用户就会丢数据或误操作时，才加一句。
6. **界面：打字和点按。**
   - 能打字的地方，弹出键盘后，点文字框以外的任何地方都要收起键盘。`KeyboardDismissal` 已经装在整个 App 的窗口上，新页面不用再写；如果点空白处另有用途，先看 `KeyboardDismissal.justHappened`。
   - 能点的文字，如果没有按钮底色或边框，就用蓝色（`Orbital.link`，也是 App 的默认强调色），不能点时变灰。例外：一看就能点的用深色，包括左上角返回、左右箭头、带上下箭头的选项（表单里用 `MenuPicker`，不要直接用 `Picker`）、工具栏图标、整行可点的列表行；删除类用红色。不要给能点的字写死黑色或灰色。
7. 改动完成后，运行对应的检查。没法验证的部分，要明确写出来。
8. **每次工作结束前更新 `docs/DEVLOG.md`**：更新「当前状态」，并在「日志」最上面加一条记录。这样下一个 AI 助手能接着做。
