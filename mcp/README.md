# Parcel MCP

让 Claude、ChatGPT 这类 AI 直接读你在 Parcel 里的任务、某一天的安排、计划和目标、专注记录，帮你找空闲时间，**加任务和固定事件**。它不能改或删你自己建的东西，只能撤回它自己加的。

有两种接法，工具一样：

- **本机版**（下面大部分内容）：在你电脑上运行的小程序（stdio），需要 Node 18 以上，没有第三方依赖。
- **远程版**：放在云端，给网页和手机上的 AI 用，见「远程版」。

## 能读什么

| 工具 | 内容 |
|---|---|
| `list_tasks` | 任务和步骤：截止、预估分钟、已专注分钟、精力、类型、标签、前置任务、「给下一次的自己」；行程单的日期和每一站。可以只看必须做 / 想做、某个大类或某个标签 |
| `get_day` | 某一天（从凌晨 4 点算起）的固定事件、行程单、当天截止的任务、已经做的专注 |
| `get_goals` | 本周计划、本月计划、年度目标、三到五年目标 |
| `get_focus_history` | 最近几天每天专注多少分钟，按一级任务合计 |

能加什么（只在云端模式；读本地文件时不写）：

| 工具 | 内容 |
|---|---|
| `find_free_time` | 某一天固定事件和行程单之间的空档（默认 9:00–22:00、至少 30 分钟，过去的时间不算） |
| `add_event` | 加固定事件：标题、开始、结束或时长、提醒（默认提前 15 和 5 分钟）、闹钟、地点、备注 |
| `add_task` | 加任务：标题、大类、番茄数、截止、最早开始、想做、生活杂事、备注 |
| `add_trip` | 加行程单：标题、哪天去（没定就不填，不进日历）、几点出发、大类、想做，和每一站（名字、预计分钟、约好的时间、备注；也可以写用户已有任务的标题，这一站做完那个任务也算完成） |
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

ChatGPT 桌面版：在 `~/.codex/config.toml` 里加下面几行，然后重开 ChatGPT。

```toml
[mcp_servers.parcel]
command = "/完整路径/node"
args = ["/完整路径/Parcel-github/mcp/parcel-mcp.mjs"]
```

## 远程版

地址：`https://eqrwymylblbcehfeseka.supabase.co/functions/v1/mcp`（2026-12-27 上线）。

连接时在 AI 里填这个地址，登录方式选 OAuth，浏览器会打开「连接 Parcel」页：用 Parcel 账号的邮箱登录，看清要连的是哪个 AI，点「允许」。

- 只给任务、固定事件、计划和专注记录。AI 拿到的令牌读不到饮食和睡眠，也用不了小P的次数（数据库里挡住，见 `20261227000100_assistant_tokens.sql`）。
- 断开：直接打开[「连接 Parcel」页](https://pilecarrot.github.io/Parcel/connect/)登录，点「断开」。
- 时区：ChatGPT 会带上当前时区；其他 AI 用点「允许」时浏览器的时区。换了时区就断开重连一次。
- 能不能加自定义 MCP 由 AI 那边的套餐决定：Claude 各档都可以（免费版 1 个）；ChatGPT 帮助页只写了 Business、Enterprise 和 Edu 的网页版，实测个人套餐也可以。
- ChatGPT 里在 Plugins › Add › Add custom MCP server 添加，名字不能只叫「Parcel」（已被占用），统一叫「Parcel Planner」；对话里打 @ 选它。
- 登录邮件里只有链接时，要在同一个浏览器里打开。整个项目每小时最多发 2 封。

### 代码在哪

| 位置 | 内容 |
|---|---|
| `supabase/functions/_shared/parcel/` | 工具、数据整理、读写云端，两个版本共用 |
| `supabase/functions/mcp/` | 远程版入口：检查登录、选时区、HTTP |
| `web/connect/` | 「连接 Parcel」页，由 `.github/workflows/pages.yml` 发布到 GitHub Pages |

### 上线步骤（2026-12-27 已做完；重做时每一步都要项目所有者同意）

1. 部署数据库迁移 `20261227000100_assistant_tokens.sql`。**必须最先做**：没有它，AI 的令牌能读到饮食和睡眠。不要带上没部署的 `20261218000200_life_events.sql`；以后要部署它时，也得先挡住带 `client_id` 的令牌。
2. 部署函数：`supabase functions deploy mcp --remote=<ref> --use-api --no-verify-jwt`。
3. GitHub 仓库 Settings › Pages，Source 选 GitHub Actions，运行一次 `pages` 工作流。
4. Supabase › Authentication › URL Configuration：Site URL 改成 `https://pilecarrot.github.io/Parcel`。原来是 `http://localhost:3000`；App 和本机版的登录都自带回跳地址，允许列表不动。
5. Supabase › Authentication › OAuth Server：打开，Authorization Path 填 `/connect/`，打开 Dynamic Client Registration。

第 4、5 步可以在控制台改，也可以用命令行：在仓库外的空目录里 `config pull` 读出线上全部设置，只改这几项，`config diff` 确认没有别的差异，再 `config push`。**不要推仓库里的 `supabase/config.toml`**，它不全。出问题时关掉第 5 步的开关，所有 AI 就都连不上了，App 不受影响。

## 其他

- 时间按电脑的时区显示，可以用 `PARCEL_TZ=Asia/Shanghai` 指定。
- 同一个账号同时在几个 AI 客户端里运行时，登录令牌会轮换，偶尔可能要重新 `login`。
- 测试：`node --test mcp/*.test.mjs`；远程版在 `cloud/mcp.test.mjs`（`cd cloud && npm test`）。都不联网，用假数据。
- 数据格式见 [数据规范](../docs/DATA_MODEL.md)。改了格式要同步改 `supabase/functions/_shared/parcel/data.mjs` 和测试。
