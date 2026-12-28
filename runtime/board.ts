import { DatabaseSync } from 'node:sqlite'
import { randomUUID } from 'node:crypto'

export type Task = { id: string; prompt: string; files: string[]; needs?: string[] }
export type Plan = {
  dynamic?: boolean
  goal: string
  tasks: Task[]
  concurrency: number
  attempts: number
  leaseMs: number
  budget: number
  reserve: number
  knowledge?: string
  required?: string[]
  timeoutMs?: number
}
export type Source = { repo: string; commit: string }
export type Files = Record<string, string>
export type Usage = { input: number; cached: number; output: number }
export type Job = { task: Task; key: string; inputs: Files; notes: Record<string, string> }
type State = { id: string; status: string; tries: number; until: number }

function positive(n: number) {
  return Number.isSafeInteger(n) && n > 0
}
function safePath(f: unknown): f is string {
  return (
    typeof f === 'string' &&
    f.split('/').every((part) => /^[a-zA-Z0-9_][a-zA-Z0-9_.-]*$/.test(part))
  )
}

export function validate(p: Plan) {
  if (
    (p.dynamic !== undefined && typeof p.dynamic !== 'boolean') ||
    !p.goal?.trim() ||
    !Array.isArray(p.required ?? []) ||
    !(p.required ?? []).every(safePath) ||
    (p.timeoutMs !== undefined && (!positive(p.timeoutMs) || p.timeoutMs > 2147483647)) ||
    !Array.isArray(p.tasks) ||
    !p.tasks.length ||
    ![p.concurrency, p.attempts, p.leaseMs, p.reserve, p.budget].every(positive) ||
    p.leaseMs < 1000 ||
    p.leaseMs > 2147483647 ||
    p.concurrency > 32 ||
    p.reserve > p.budget ||
    (p.knowledge !== undefined && typeof p.knowledge !== 'string')
  )
    throw Error('invalid plan')
  const ids = new Set<string>(),
    files = new Set<string>()
  for (const t of p.tasks) {
    if (
      typeof t.id !== 'string' ||
      !/^[a-z][a-z0-9_-]*$/.test(t.id) ||
      ids.has(t.id) ||
      typeof t.prompt !== 'string' ||
      !t.prompt.trim() ||
      !Array.isArray(t.files) ||
      !t.files.length ||
      !Array.isArray(t.needs ?? [])
    )
      throw Error('invalid task')
    ids.add(t.id)
    for (const f of t.files) {
      if (!safePath(f)) throw Error('unsafe output')
      const normalized = f.toLowerCase()
      if (
        [...files].some(
          (x) =>
            x === normalized || x.startsWith(normalized + '/') || normalized.startsWith(x + '/'),
        )
      )
        throw Error('unsafe or overlapping output')
      files.add(normalized)
    }
  }
  const ready = new Set<string>()
  while (ready.size < ids.size) {
    const n = ready.size
    for (const t of p.tasks) if ((t.needs ?? []).every((id) => ready.has(id))) ready.add(t.id)
    if (n === ready.size) throw Error('cycle or missing dependency')
  }
}

/** 一つの DB は一つの実行。状態遷移と履歴を同じトランザクションで確定する。 */
export class Board {
  db: DatabaseSync
  plan: Plan
  source: Source
  constructor(path: string, init?: { plan: Plan; source: Source }) {
    if (init) validate(init.plan)
    this.db = new DatabaseSync(path)
    this.db.exec('PRAGMA busy_timeout=5000')
    if (init) {
      this.db.exec('PRAGMA journal_mode=WAL')
      this.tx(() => {
        this.db.exec(`
          CREATE TABLE run(config TEXT, spent INTEGER DEFAULT 0);
          CREATE TABLE task(id TEXT PRIMARY KEY,status TEXT DEFAULT 'pending',tries INTEGER DEFAULT 0,
            key TEXT,until INTEGER DEFAULT 0,files TEXT,note TEXT);
          CREATE TABLE event(seq INTEGER PRIMARY KEY,at INTEGER,id TEXT,kind TEXT,detail TEXT);
        `)
        this.db.prepare('INSERT INTO run(config) VALUES (?)').run(JSON.stringify(init))
        for (const t of init.plan.tasks)
          this.db.prepare('INSERT INTO task(id) VALUES (?)').run(t.id)
        this.event('', 'init', {})
      })
    }
    const row = this.db.prepare('SELECT config FROM run').get()
    if (!row) throw Error('missing run configuration')
    const config = JSON.parse(String(row.config))
    validate(config.plan)
    this.plan = config.plan
    this.source = config.source
  }
  private tx<T>(fn: () => T): T {
    this.db.exec('BEGIN IMMEDIATE')
    try {
      if (this.plan?.dynamic) {
        const row = this.db.prepare('SELECT config FROM run').get()
        this.plan = JSON.parse(String(row?.config)).plan
      }
      const result = fn()
      this.db.exec('COMMIT')
      return result
    } catch (e) {
      this.db.exec('ROLLBACK')
      throw e
    }
  }
  private event(id: string, kind: string, detail: unknown) {
    this.db
      .prepare('INSERT INTO event(at,id,kind,detail) VALUES(?,?,?,?)')
      .run(Date.now(), id, kind, JSON.stringify(detail))
  }
  private states() {
    return this.db.prepare('SELECT id,status,tries,until FROM task').all() as State[]
  }
  private spent() {
    const row = this.db.prepare('SELECT spent FROM run').get()
    if (!row) throw Error('missing budget')
    return Number(row.spent)
  }
  private reap(now: number) {
    const expired = this.db
      .prepare("SELECT id,tries FROM task WHERE status='running' AND until<=?")
      .all(now)
    for (const { id, tries } of expired) {
      const t = { id: String(id), tries: Number(tries) }
      this.db
        .prepare('UPDATE task SET status=?,key=NULL,until=0 WHERE id=?')
        .run(t.tries >= this.plan.attempts ? 'failed' : 'pending', t.id)
      this.event(t.id, 'expired', { attempt: t.tries })
    }
  }
  /** 失効した試行の消費量は不明なので、予約分を使い切ったものとして扱う。 */
  claim(worker: string): Job | 'wait' | 'done' | 'blocked' {
    return this.tx(() => {
      const now = Date.now()
      this.reap(now)
      const { state, task } = this.schedule()
      if (!task) return state === 'running' ? 'wait' : state === 'done' ? 'done' : 'blocked'
      const p = this.plan
      const key = randomUUID()
      this.db
        .prepare("UPDATE task SET status='running',tries=tries+1,key=?,until=? WHERE id=?")
        .run(key, now + p.leaseMs, task.id)
      this.db.prepare('UPDATE run SET spent=spent+?').run(p.reserve)
      this.event(task.id, 'claim', { worker, key })
      const inputs: Files = Object.create(null),
        notes: Record<string, string> = Object.create(null)
      const ancestors = new Set(task.needs ?? [])
      for (const id of ancestors) {
        for (const parent of this.task(id).needs ?? []) ancestors.add(parent)
        const dep = this.db.prepare('SELECT files,note FROM task WHERE id=?').get(id) as {
          files: string
          note: string
        }
        Object.assign(inputs, JSON.parse(dep.files))
        notes[id] = dep.note
      }
      return { task, key, inputs, notes }
    })
  }
  /** 分割は所有権の移転。各自に最低1ファイル残るので総タスク数は出力数を超えない。 */
  split(job: Job, requests: Task[]) {
    const updated = this.tx(() => {
      if (!this.plan.dynamic || !Array.isArray(requests) || !requests.length)
        throw Error('invalid split')
      const parent = this.task(job.task.id)
      if (
        !this.db
          .prepare("SELECT 1 FROM task WHERE id=? AND status='running' AND key=? AND until>?")
          .get(parent.id, job.key, Date.now())
      )
        throw Error('lease lost')
      const files = new Set(parent.files)
      const ids = requests.map((t) => t.id)
      const children = requests.map(({ id, prompt, files: outputs, needs = [] }) => {
        if (
          !Array.isArray(outputs) ||
          !outputs.every((f) => files.delete(f)) ||
          !Array.isArray(needs) ||
          !needs.every((n) => ids.includes(n) || n === parent.id)
        )
          throw Error('invalid transfer')
        return { id, prompt, files: outputs, needs: [...(parent.needs ?? []), ...needs] }
      })
      const rest = { ...parent, files: [...files] }
      // 元の出力を待っていた後続は移転先の完了も待つ。
      const tasks = this.plan.tasks.map((t) =>
        t === parent
          ? rest
          : t.needs?.includes(parent.id)
            ? { ...t, needs: [...t.needs, ...ids] }
            : t,
      )
      const plan = { ...this.plan, tasks: [...tasks, ...children] }
      validate(plan)
      for (const id of ids) this.db.prepare('INSERT INTO task(id) VALUES (?)').run(id)
      this.db.prepare('UPDATE run SET config=?').run(JSON.stringify({ plan, source: this.source }))
      this.event(parent.id, 'split', { ids, remaining: rest.files })
      return { plan, rest }
    })
    this.plan = updated.plan
    job.task = updated.rest
  }
  renew(job: Job) {
    return this.tx(() => {
      const now = Date.now()
      return (
        this.db
          .prepare('UPDATE task SET until=? WHERE id=? AND key=? AND until>?')
          .run(now + this.plan.leaseMs, job.task.id, job.key, now).changes === 1
      )
    })
  }
  finish(job: Job, result: { files: Files; note: string } | { error: string }, usage?: Usage) {
    return this.tx(() => {
      const id = job.task.id
      const row = this.db
        .prepare("SELECT tries FROM task WHERE id=? AND status='running' AND key=? AND until>?")
        .get(id, job.key, Date.now())
      if (!row) throw Error('lease lost')
      const ok = 'files' in result
      if (ok) {
        const paths = this.task(id).files
        if (
          !usage ||
          Object.keys(result.files).length !== paths.length ||
          paths.some((f) => !Object.hasOwn(result.files, f) || typeof result.files[f] !== 'string')
        )
          throw Error('invalid output')
      }
      if (usage) {
        const { input, cached, output } = usage
        if (
          ![input, cached, output, input + output].every(
            (n) => Number.isSafeInteger(n) && n >= 0,
          ) ||
          cached > input
        )
          throw Error('invalid usage')
        this.db.prepare('UPDATE run SET spent=spent+?').run(input + output - this.plan.reserve)
      }
      const status = ok ? 'done' : Number(row.tries) >= this.plan.attempts ? 'failed' : 'pending'
      this.db
        .prepare('UPDATE task SET status=?,key=NULL,until=0,files=?,note=? WHERE id=?')
        .run(status, ok ? JSON.stringify(result.files) : null, ok ? result.note : null, id)
      this.event(id, ok ? 'done' : 'error', {
        key: job.key,
        usage,
        error: ok ? undefined : result.error,
      })
    })
  }
  private task(id: string) {
    const task = this.plan.tasks.find((t) => t.id === id)
    if (!task) throw Error('unknown task: ' + id)
    return task
  }
  private schedule() {
    const tasks = this.states()
    const charged = this.spent(),
      { budget, reserve, concurrency } = this.plan
    const active = tasks.filter((t) => t.status === 'running').length
    const byId = new Map(tasks.map((t) => [t.id, t.status]))
    const task = this.plan.tasks.find(
      (t) => byId.get(t.id) === 'pending' && (t.needs ?? []).every((id) => byId.get(id) === 'done'),
    )
    const base = { tasks, charged, budget, task: undefined }
    if (task && active < concurrency && charged + reserve <= budget)
      return { ...base, state: 'ready', task }
    if (active) return { ...base, state: 'running' }
    if (task) return { ...base, state: 'budget' }
    return { ...base, state: tasks.every((t) => t.status === 'done') ? 'done' : 'blocked' }
  }
  status() {
    return this.tx(() => {
      this.reap(Date.now())
      const { state, charged, budget, tasks } = this.schedule()
      return { state, charged, budget, tasks }
    })
  }
  outputs(): Files {
    const rows = this.db.prepare('SELECT status,files FROM task').all() as {
      status: string
      files: string
    }[]
    if (rows.some((t) => t.status !== 'done')) throw Error('incomplete run')
    return Object.assign(Object.create(null), ...rows.map((t) => JSON.parse(t.files)))
  }
  events() {
    return this.db
      .prepare('SELECT * FROM event ORDER BY seq')
      .all()
      .map((e) => ({
        seq: e.seq,
        at: e.at,
        id: e.id,
        kind: e.kind,
        detail: JSON.parse(String(e.detail)),
      }))
  }
  close() {
    this.db.close()
  }
}
