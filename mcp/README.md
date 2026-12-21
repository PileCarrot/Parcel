# Parcel MCP

让 Claude、ChatGPT 这类 AI 直接读你在 Parcel 里的任务、某一天的安排、计划和目标、专注记录，帮你找空闲时间，**加任务和固定事件**。它不能改或删你自己建的东西，只能撤回它自己加的。

它是一个在你电脑上运行的小程序（MCP 服务器，stdio），需要 Node 18 以上，没有第三方依赖。

## 能读什么

| 工具 | 内容 |
|---|---|
| `list_tasks` | 任务和步骤：截止、预估分钟、已专注分钟、精力、类型、标签、前置任务、「给下一次的自己」。可以只看必须做 / 想做、某个大类或某个标签 |
| `get_day` | 某一天（从凌晨 4 点算起）的固定事件、当天截止的任务、已经做的专注 |
| `get_goals` | 本周计划、本月计划、年度目标、三到五年目标 |
| `get_focus_history` | 最近几天每天专注多少分钟，按一级任务合计 |

能加什么（只在云端模式；读本地文件时不写）：

| 工具 | 内容 |
|---|---|
| `find_free_time` | 某一天固定事件之间的空档（默认 9:00–22:00、至少 30 分钟，过去的时间不算） |
| `add_event` | 加固定事件：标题、开始、结束或时长、提醒（默认提前 15 和 5 分钟）、闹钟、地点、备注 |
| `add_task` | 加任务：标题、大类、番茄数、截止、最早开始、想做、生活杂事、备注 |
| `undo_added` | 撤回上面加的一项。你自己建的、或加了之后在手机上改过的，不能删 |

加的东西标记为「AI 加的」（source = ai），写到云端，手机打开 Parcel 同步后出现。写之前先读一遍，带着读到的版本号写回；手机正好同步时云端会拒绝，MCP 自动重读再写，不会覆盖手机的改动。

可以这样说：「Parcel 明天挑个有空的时间放一个整理冰箱，半小时」。

读不到的：
- **饮食和睡眠记录**：不通过 MCP 提供。
- **自动排程的结果（几点做什么）**：云端不保存排程结果。读本地文件时可以看到。
- 设置和「我的说明书」也不在云端。

## 数据从哪来

**云端（默认）**：读手机同步上去的数据，所以手机要先登录并同步过。第一次在终端登录：

```sh
node mcp/parcel-mcp.mjs login 你的邮箱
```

在这台电脑上打开邮件里的链接，页面显示「已登录」就好了。登录信息存在 `~/Library/Application Support/ParcelMCP/session.json`（只有你的账户能读，不在仓库里）。`status` 查看是否登录，`logout` 删除登录信息。

> 前提：Supabase 的 Redirect URLs 里要有 `http://127.0.0.1:8765/callback`（Authentication → URL Configuration）。没有的话，邮件链接不会跳回这里。换端口时设 `PARCEL_MCP_PORT`，允许列表也要改。

**本地文件**：不登录也能用，读一份「设置 › 导出备份」得到的文件，或者模拟器的 `state.json`：

```sh
PARCEL_FILE=/path/to/backup.json node mcp/parcel-mcp.mjs
```

## 接到 AI 上

Claude Code：

```sh
claude mcp add parcel -- node /完整路径/Parcel-github/mcp/parcel-mcp.mjs
```

读本地文件时加 `-e PARCEL_FILE=/path/to/backup.json`。

Claude 桌面版：在 `claude_desktop_config.json` 的 `mcpServers` 里加

```json
"parcel": { "command": "node", "args": ["/完整路径/Parcel-github/mcp/parcel-mcp.mjs"] }
```

然后可以问「我今天要做什么」「这周的计划进度怎么样」「最近一周专注了多久」。

ChatGPT 和手机上的 Claude 需要远程 MCP（带 OAuth 登录），还没做。

## 其他

- 时间按电脑的时区显示，可以用 `PARCEL_TZ=Asia/Shanghai` 指定。
- 同一个账号同时在几个 AI 客户端里运行时，登录令牌会轮换，偶尔可能要重新 `login`。
- 测试：`node --test mcp/*.test.mjs`（不联网，用假数据）。
- 数据格式见 [数据规范](../docs/DATA_MODEL.md)。改了格式要同步改 `data.mjs` 和测试。
