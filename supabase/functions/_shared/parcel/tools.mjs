// The MCP tools and protocol, shared by the server on your computer (mcp/) and the one in the cloud (functions/mcp).
import { day, focusHistory, goals, listTasks, localTime, TAGS } from './data.mjs'
import { addEvent, addTask, addTrip, freeTime, removeAdded, tripPlan } from './write.mjs'

const VERSION = '0.4.0'

const readOnly = { readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: false }
const adds = { readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: false }
const TIME = { type: 'string', pattern: '^\\d{4}-\\d{2}-\\d{2} \\d{2}:\\d{2}$', description: '本地时间 yyyy-MM-dd HH:mm' }
const summary = (kind, row, tz) => ({
  added: kind, id: row.id, title: row.title,
  ...(row.start ? { start: localTime(row.start, tz), end: localTime(row.end, tz) } : {}),
  ...(row.due ? { due: localTime(row.due, tz) } : {}),
  note: '已写到云端，手机打开 Parcel 同步后就能看到。想撤回就用 undo_added 和这个 id。',
})
const DATE = { type: 'string', pattern: '^\\d{4}-\\d{2}-\\d{2}$', description: '日期 yyyy-MM-dd。不填就是今天（凌晨 4 点前算前一天）。' }

const TOOLS = [
  {
    name: 'list_tasks',
    title: '任务列表',
    description: '列出 Parcel 里的任务（一级任务和它的步骤），按截止时间排序。每项有截止、预估分钟、已专注分钟、精力、类型、标签和「给下一次的自己」的留言；行程单带 trip（日期和每一站几点到几点）。默认只列没做完的「必须做」。',
    inputSchema: {
      type: 'object', additionalProperties: false,
      properties: {
        list: { type: 'string', enum: ['must', 'wish', 'all'], description: 'must 必须做（默认），wish 想做，all 全部' },
        include_done: { type: 'boolean', description: '包括已完成的任务，默认否' },
        category: { type: 'string', description: '只看这个大类，比如「课程作业」' },
        tag: { type: 'string', enum: Object.keys(TAGS), description: `只看有这个标签的任务：${Object.entries(TAGS).map(([k, v]) => `${k}=${v}`).join('，')}` },
      },
    },
    annotations: { title: '任务列表', ...readOnly },
    run: (data, a, tz) => listTasks(data, { list: a.list, includeDone: a.include_done, category: a.category, tag: a.tag }, tz),
  },
  {
    name: 'get_day',
    title: '某一天',
    description: '某一天的固定事件、行程单、当天截止的任务和已经做的专注记录。Parcel 的一天从凌晨 4 点开始。云端不保存自动排程结果，所以没有「几点做什么」，除非读的是本地文件。',
    inputSchema: { type: 'object', additionalProperties: false, properties: { date: DATE } },
    annotations: { title: '某一天', ...readOnly },
    run: (data, a, tz) => day(data, a.date, tz),
  },
  {
    name: 'get_goals',
    title: '计划和目标',
    description: '用户自己写的本周计划、本月计划、年度目标和三到五年目标（含指定日期所在的周、月、年）。这些是用户的方向，用来参考，不要拿来批评用户。',
    inputSchema: { type: 'object', additionalProperties: false, properties: { date: DATE, include_done: { type: 'boolean', description: '包括已打勾的条目，默认否' } } },
    annotations: { title: '计划和目标', ...readOnly },
    run: (data, a, tz) => goals(data, { includeDone: a.include_done, date: a.date }, tz),
  },
  {
    name: 'get_focus_history',
    title: '专注记录',
    description: '最近几天每天专注了多少分钟，以及按一级任务合计的分钟数。',
    inputSchema: { type: 'object', additionalProperties: false, properties: { days: { type: 'integer', minimum: 1, maximum: 90, description: '最近几天，默认 7' } } },
    annotations: { title: '专注记录', ...readOnly },
    run: (data, a, tz) => focusHistory(data, { days: a.days ?? 7 }, tz),
  },
  {
    name: 'find_free_time',
    title: '找空闲时间',
    description: '某一天在固定事件和行程单之间的空档（默认 9:00–22:00，至少 30 分钟），已经过去的时间不算。用来给新的固定事件挑时间。自动排程的任务块不在云端，挑的时候留点余量。',
    inputSchema: {
      type: 'object', additionalProperties: false,
      properties: {
        date: DATE,
        minutes: { type: 'integer', minimum: 5, maximum: 720, description: '至少要多长，分钟，默认 30' },
        from: { type: 'string', pattern: '^\\d{2}:\\d{2}$', description: '从几点开始找，HH:mm，默认 09:00' },
        until: { type: 'string', pattern: '^\\d{2}:\\d{2}$', description: '找到几点，HH:mm，默认 22:00' },
      },
    },
    annotations: { title: '找空闲时间', ...readOnly },
    run: (data, a, tz) => freeTime(data, a, tz),
  },
  {
    name: 'add_event',
    title: '加固定事件',
    description: '在 Parcel 里加一个固定事件（有确定时间的事，比如整理冰箱、看牙、开会）。默认提前 15 和 5 分钟提醒。加之前先跟用户确认时间；不确定什么时候有空，先用 find_free_time。',
    inputSchema: {
      type: 'object', additionalProperties: false, required: ['title', 'start'],
      properties: {
        title: { type: 'string', description: '名称，最多 100 字' },
        start: TIME,
        end: { ...TIME, description: '结束，本地时间 yyyy-MM-dd HH:mm。不填就用 minutes' },
        minutes: { type: 'integer', minimum: 5, maximum: 1440, description: '时长，分钟，默认 60（不填 end 时用）' },
        reminders: { type: 'array', items: { type: 'integer', minimum: 0, maximum: 10080 }, description: '提前几分钟提醒，比如 [15, 5]；[] 不提醒；不填用默认 15 和 5' },
        alarm: { type: 'boolean', description: '开始时响闹钟' },
        location: { type: 'string' },
        notes: { type: 'string' },
      },
    },
    annotations: { title: '加固定事件', ...adds },
    write: (payload, a, now, tz) => summary('固定事件', addEvent(payload, a, now, tz), tz),
  },
  {
    name: 'add_task',
    title: '加任务',
    description: '在 Parcel 里加一个待办任务（没有固定时间、让 App 自动排程的事）。有固定时间的用 add_event。',
    inputSchema: {
      type: 'object', additionalProperties: false, required: ['title'],
      properties: {
        title: { type: 'string', description: '标题，最多 100 字' },
        category: { type: 'string', description: '大类，比如「生活」「课程作业」。不填就是「待分类」' },
        pomodoros: { type: 'integer', minimum: 1, maximum: 20, description: '大概几个番茄（每个 25 分钟），默认 1' },
        due: { type: 'string', description: '截止：yyyy-MM-dd（那天 23:59）或 yyyy-MM-dd HH:mm' },
        earliest: { ...TIME, description: '最早什么时候开始，本地时间 yyyy-MM-dd HH:mm' },
        wish: { type: 'boolean', description: '放进「想做」而不是「必须做」' },
        chore: { type: 'boolean', description: '生活类杂事（打扫、买东西）' },
        notes: { type: 'string' },
      },
    },
    annotations: { title: '加任务', ...adds },
    write: (payload, a, now, tz) => summary('任务', addTask(payload, a, now, tz), tz),
  },
  {
    name: 'add_trip',
    title: '加行程单',
    description: '在 Parcel 里加一张行程单：一天里按顺序去的几站，每站有预计时长。没定哪天去就不填 date，它只放在任务里；填了 date 会放进日历并占住那段时间。每站的几点由 App 按顺序推算，只有约好的时间（订位、车票）才填 at。加之前先把每一站念给用户确认。',
    inputSchema: {
      type: 'object', additionalProperties: false, required: ['title', 'stops'],
      properties: {
        title: { type: 'string', description: '名称，比如「剑桥一日」，最多 100 字' },
        date: { type: 'string', pattern: '^\\d{4}-\\d{2}-\\d{2}$', description: '哪天去，yyyy-MM-dd。没定就不填' },
        start: { type: 'string', pattern: '^\\d{2}:\\d{2}$', description: '几点出发，HH:mm，默认 10:00' },
        category: { type: 'string', description: '大类。不填就是「待分类」' },
        wish: { type: 'boolean', description: '放进「想做」而不是「必须做」' },
        stops: {
          type: 'array', minItems: 1, maxItems: 50,
          items: {
            type: 'object', additionalProperties: false,
            properties: {
              title: { type: 'string', description: '这一站做什么。填了 task 可以不填' },
              minutes: { type: 'integer', minimum: 5, maximum: 1440, description: '预计多久，分钟，默认 30' },
              at: { type: 'string', pattern: '^\\d{2}:\\d{2}$', description: '约好的时间，HH:mm。没约就不填' },
              notes: { type: 'string' },
              task: { type: 'string', description: '用户已有的、没做完的任务或步骤的完整标题。这一站做完，那个任务也算完成' },
            },
          },
        },
      },
    },
    annotations: { title: '加行程单', ...adds },
    write: (payload, a, now, tz) => {
      const task = addTrip(payload, a, now, tz)
      return { ...summary('行程单', task, tz), date: task.trip.day ?? '日期待定', stops: tripPlan(task.trip) }
    },
  },
  {
    name: 'undo_added',
    title: '撤回助手加的内容',
    description: '撤回用 add_task、add_event 或 add_trip 加的一项（用加的时候返回的 id）。用户自己建的、或加了之后在手机上改过的，不能在这里删。',
    inputSchema: { type: 'object', additionalProperties: false, required: ['id'], properties: { id: { type: 'string' } } },
    annotations: { title: '撤回助手加的内容', readOnlyHint: false, destructiveHint: true, idempotentHint: true, openWorldHint: false },
    write: (payload, a, now, tz) => ({ removed: removeAdded(payload, a.id, now) }),
  },
]

const instructions = tz => `Parcel 是用户的时间管理 App。可以读任务、某一天、目标和专注记录，可以加任务（add_task）、固定事件（add_event）和行程单（add_trip），
加之前先跟用户确认内容和时间。不能改或删用户自己建的东西，只能用 undo_added 撤回助手加的；用户想改别的，请他在手机上改。
时间都是本地时间（${tz}）。计划没完成不算失败：回答时不要列「逾期」清单、不要批评，给一个现在能做的最小下一步。
饮食和睡眠记录不会通过这里提供。`

const PROTOCOLS = ['2025-06-18', '2025-03-26', '2024-11-05']

/** `tz`: the user's time zone. `load()`: normalized data. `mutate(change)`: read, change, write back. */
export async function handle(message, { tz, load, mutate }) {
  const { id, method, params = {} } = message
  const reply = result => ({ jsonrpc: '2.0', id, result })
  switch (method) {
    case 'initialize':
      return reply({
        protocolVersion: PROTOCOLS.includes(params.protocolVersion) ? params.protocolVersion : PROTOCOLS[0],
        capabilities: { tools: { listChanged: false } },
        serverInfo: { name: 'parcel', title: 'Parcel Planner', version: VERSION },
        instructions: instructions(tz),
      })
    case 'ping': return reply({})
    case 'tools/list':
      return reply({ tools: TOOLS.map(({ run, write, ...tool }) => tool) })
    case 'tools/call': {
      const tool = TOOLS.find(t => t.name === params.name)
      if (!tool) return { jsonrpc: '2.0', id, error: { code: -32602, message: `没有这个工具：${params.name}` } }
      try {
        const args = params.arguments ?? {}
        const result = tool.write ? await mutate((payload, now) => tool.write(payload, args, now, tz)) : tool.run(await load(), args, tz)
        return reply({ content: [{ type: 'text', text: JSON.stringify(result, null, 1) }], structuredContent: result })
      } catch (e) {
        return reply({ content: [{ type: 'text', text: e.message }], isError: true })
      }
    }
    default:
      if (id === undefined) return null // notifications such as notifications/initialized
      return { jsonrpc: '2.0', id, error: { code: -32601, message: `不支持：${method}` } }
  }
}
