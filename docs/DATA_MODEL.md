# Parcel 数据规范 v2

持久化入口为 mobile/Core/Models.swift 的 ParcelData.decode 和 encoded，编解码、变更追踪与合并在 Core/DataModel.swift。今后改字段、语义或版本时，同步更新本文、迁移和 CoreChecks。数据库 RPC 变更还要更新 cloud 测试。问号表示可空且允许缺省，数组用 []，UUID 在 JSON 中是字符串。

## 时间与日期

- Instant 为 ISO 8601 UTC 字符串，以 Z 结尾，支持 0–9 位小数，例如 `2026-12-20T14:00:00.125000000Z`。旧数字只在兼容读取时按 2001-01-01 UTC 起算秒数解释。JSON 中不得用 Unix 秒替代。数据库独立的 life_events 仍用 timestamptz。
- Day 为公历 yyyy-MM-dd，按设备本地日历解释，跨时区保留字面日期。Swift 内部以当地零时表示。v1 只有瞬时值，首次迁移按当时设备时区还原日期，无法推断原时区。旅行后重新加载时按新时区解释。
- 饮食和作息归属以 Meals.day 为准，按当地墙钟 04:00 换日，03:59 属于前一天，夏令时也一样。睡眠的 day 指该晚归属日，起床按用户确认的归属日。周、月、年是日历区间，零时换期，周首日跟随系统。period 存该期第一天，长期目标无 period。日历、导入和助手按同一日历周期定位。不同设备最好设相同周首日。
- AI 解析协议 taskVersion 4 与快照版本独立。客户端发送 UTC now 与 utcOffsetMinutes，网关还原带偏移的 localTime 以理解相对日期，返回客户端的任务时刻统一为 UTC。TaskImport.guide 仍是面向用户的新增格式，支持本地日期和时间，不用于恢复备份，也不接受外部来源标记。

## 公共字段

以下九类均有 id UUID（跨设备不变）、createdAt Instant（创建）、updatedAt Instant（最后变更）、deletedAt Instant?（删除时刻）、source String（最后一次修改者，user / ai / import / system）。界面调用 ParcelStore.change，比较事务前后内容，未改动的行保留原时间。导入和 AI 在确认时标记来源。source 只表示末次修改，不能单独还原历史版本。

| 数组与类型 | 字段、类型及含义 |
|---|---|
| tasks · WorkTask | title String 标题，category String? 大类，parentTaskID UUID? 一级任务，status String 未开始/进行中/已完成，completedAt Instant? 完成时刻，estimate Int 估计分钟，segment Int 分段分钟，priority Int 1–3，isOptional Bool? 想做，unfamiliar Bool? 不熟悉，energy String 低/中/高，kind String 输入/输出/其他/生活，earliest、due Instant? 最早开始和截止，dependencies [UUID] 前置集合，projectID UUID? 旧项目引用，notes String 备注，tags [String]? 标签集合（vibeCoding/commute/tokenHeavy/home/school），nextStep String? 下次提示，nextStepAt Instant? 提示时间，order Int? 拖动后的顺序（步骤在同一项目内，一级任务在拖动时那一页的列表或大类内，从 0 起），pinned Bool?「这次真的要去」（所在大类不计入安排时也参与排程），checks [Instant]? 打卡或记次数的时刻（一天从 04:00 算起），repeats Repeat? 重复（unit day/week/month/year，every Int 每几个，weekdays [Int]? 1 是周日，week Int? 每月第 1–4 个或 -1 最后一个，date Int? 几号，until Instant? 最后一天，left Int? 含这次还剩几次，from UUID?、fromLeft Int? 上一次和它当时的 left，用来撤销完成），countFrom Instant? 这之前的专注属于错过或跳过的那次，不算进度，trip Trip? 行程单（day Day? 哪天去，没有就不进日历；start Int 出发，从 0 点起的分钟；stops 数组，每站 id UUID、title String、minutes Int 预计分钟、at Int? 约好的时间、notes String?、doneAt Instant?、taskID UUID? 来自哪个任务）。行程单的 due、earliest、repeats、parentTaskID 都为空，estimate 是从出发到结束的分钟，每一站的几点由 start 和 minutes 推算，不保存 |

| nodes · BranchNode | title String 标题，parentID UUID? 上级节点，taskID UUID? 关联任务，x、y Double 坐标，collapsed Bool 折叠 |
| events · FixedEvent | title String 名称，start、end Instant 起止，reminders [Int]? 提前几分钟提醒（缺省按 15、5；[] 不提醒），alarm Bool? 开始时响闹钟，location String? 地点，notes String? 备注 |
| records · FocusRecord | taskID、projectID UUID? 任务与一级任务，title String 标题，date Instant 开始，seconds Int 实际秒数，endedAt Instant? 结束，notes String? 备注 |
| planItems · PlanItem | scope String week/month/year/longTerm，period Day? 归属期，text String 单行内容，done Bool 勾选，created Instant 既有排列时间。周月各 10 条，年度和长期各 5 条，单条 60 字 |
| mealLogs · MealLog | slotID UUID 饭点，day Day 归属，status String 吃完了/跳过，at Instant 标记时刻 |
| mealPlans · MealPlan | slotID UUID 饭点，day Day 归属，dish String 菜名，note String? 备注 |
| nights · NightLog | day Day 归属，bedtime Instant 入睡 |
| wakes · WakeLog | day Day 归属，at Instant 起床 |

重复只用于有截止日期的一级番茄钟任务，due 就是这次的日子。只存在当前这一次：完成后规则移到新任务（编号由旧编号推出，各设备相同），错过的在下一次那天 04:00 原地变成下一次。规则在 Core/Repeats.swift。

本地根对象含 version Int、上述九组（后五组可缺省）和 deletions [Deletion]?。另有只留本机的 settings Settings（番茄、排程、饭点、作息偏好），manual String? 说明书（不同步；用户打开开关后，随解析请求以 userManual 发给 AI），sleepDeferral?（day Day、until Instant），active FocusSession?（id UUID、taskID/projectID UUID?、title/mode String、created Instant、total Int 秒、elapsedBeforeRun Double 秒、runningSince Instant?），plan [PlanBlock] 和 previousPlan [PlanBlock]?（id、taskID UUID，start、end Instant）。lists [CategoryList]? 任务页的列表（id UUID，name String，isWish Bool 是不是「想做」），categories [CategoryInfo]? 大类设置（name String，listID UUID，type 番茄钟/打卡/记次数/收藏，planned Bool 计入安排），数组顺序就是显示顺序。lists 和 categories 进本机文件和备份，不同步。排程结果不参与记录合并。

## 迁移与删除

1. 读取文件头，未知版本停止读写并提示更新。v1 补齐缺失元数据，固定基准为 2001-01-01 UTC，来源 user，删除时间空。整理大类、饭点名，调用 mergeProjects，升级至 2 后校验。旧项目转任务时从节点 UUID 翻转最高位派生稳定 ID。再次读取 v2 不重复转换。
2. 自动升级 state.json 前保存 before-v2 副本，恢复前保存 before-restore 副本，写入采用原子替换。备份含私密数据，旧副本不会随当前数据自动清理。
3. 删除从活动数组移入 deletions，包含公共字段、group String 原数组名、archived String? 本地 Base64 编码的原记录 JSON（含删除标记）。界面、排程和 AI 仅读活动数组。30 天后在下次维护或保存时去掉内容，保留最小标记，直到将来有全设备确认机制。云端不收 archived。Base64 不提供加密。

## 同步与隐私

- 登录后自动同步：打开 App、离开 App、登录成功时各一次，本机修改后停 5 秒再同步一次。设置页可关掉「自动同步」，也可以点「立即同步」。合并后和云端内容相同时不写云端、不增加版本号。parcel_sync_v2 在原 accounts 行使用独立 snapshot_v2 / revision_v2，v1 部分字段快照原样保留，二者不互写。无独立记录表。RPC 只操作 auth.uid() 所属账号。快照上限 2 MiB，version 固定为 2。
- 客户端读快照，逐 ID 选 updatedAt 较新者，删除同样参与，相同时间删除优先，两个活动版本时间相同时保留已提交的云端行。缺失不代表删除。时钟严重偏差可能影响先后。分别看没问题、合在一起才冲突的修改，合并后按固定规则修正，再校验：
  - 指向已删除记录的引用清空：分支节点的 taskID、parentID，任务的 parentTaskID 和依赖，排程块，正在计时的 taskID。
  - 任务超过两层时，挂到这条链最上面的任务下；上下级或依赖形成循环时，按 ID 顺序断开环上的第一条边；两个节点关联同一任务时，ID 小的保留关联。
  - 同一饭点同一天、同一天的晚安或起床出现两条时，保留 updatedAt 新的（相同时取 ID 大的），另一条变成删除标记（时间取它自己的 updatedAt，来源 system）。
  - 修正不改 updatedAt。两台设备拿到同样的记录会得到同样的结果，修正后的行上传时不会被服务端当成回退。修正后仍通不过校验时停止并保留本机数据。自定义饭点配置不跨设备同步，另一设备缺少相同 slotID 时对应记录可能无法显示。
- 提交完整合并结果和 expected 版本号。数据库锁定账号，拒绝遗漏、回退及过期写入（PT409）。冲突或等待期间本机又有修改时重新读取，最多三轮。服务端版本过新返回 PT426。恢复旧备份只影响本机，下一次同步仍按时间合并。
- 默认仅同步前五组和对应删除标记。设备开关 syncLifeRecords 独立授权后另含后四组。关闭后双向过滤，保留已经上传的云端副本。开关不随备份迁移。设备换账号前应先确认本机内容归属。
- shareMealPlansAI 默认关闭，打开后发送饭点名称、近期饮食计划和待确认饮食草稿。睡眠与进餐日志不自动给 AI。当前对话、用户主动输入、待确认任务及计划、未完成的本周/本月/今年/长期目标会交给解析服务。用户手写的敏感文字没有自动脱敏。
