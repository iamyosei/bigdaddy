import { spawn, execFileSync } from 'node:child_process'
import { randomUUID } from 'node:crypto'
import { createInterface } from 'node:readline'
import {
  unlinkSync,
  lstatSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmdirSync,
  writeFileSync,
} from 'node:fs'
import { dirname, join } from 'node:path'
import { tmpdir } from 'node:os'
import { setTimeout as sleep } from 'node:timers/promises'
import { Board, type Job, type Usage, type Source } from './board.ts'

export function git(repo: string, ...args: string[]) {
  return execFileSync('git', ['-C', repo, ...args], {
    encoding: 'utf8',
    stdio: ['ignore', 'pipe', 'pipe'],
  }).trim()
}

/** 入力の上書きでリンク先の共有ファイルを壊さない。 */
function filePath(root: string, file: string) {
  let path = root
  for (const part of file.split('/')) {
    path = join(path, part)
    if (lstatSync(path, { throwIfNoEntry: false })?.isSymbolicLink())
      throw Error('symlink in output path')
  }
  return path
}
export function writeFiles(root: string, files: Record<string, string>, overlay = false) {
  for (const [name, text] of Object.entries(files)) {
    const path = filePath(root, name)
    mkdirSync(dirname(path), { recursive: true })
    const stat = lstatSync(path, { throwIfNoEntry: false })
    if (overlay && stat) {
      if (!stat.isFile() || stat.nlink !== 1) throw Error('invalid destination')
      writeFileSync(path, text)
    } else writeFileSync(path, text, { flag: 'wx' })
  }
}

/** 呼び出し元の checkout と index は一切書き換えない。 */
export function checkout(source: Source) {
  const tmp = mkdtempSync(join(tmpdir(), 'bigdaddy-'))
  const cwd = join(tmp, 'attempt')
  try {
    git(source.repo, 'worktree', 'add', '--detach', cwd, source.commit)
  } catch (error) {
    rmdirSync(tmp)
    throw error
  }
  return {
    cwd,
    dispose() {
      git(source.repo, 'worktree', 'remove', '--force', cwd)
      rmdirSync(tmp)
    },
  }
}
export function patch(board: Board) {
  const files = board.outputs()
  const tree = checkout(board.source)
  try {
    writeFiles(tree.cwd, files, true)
    git(tree.cwd, 'add', '--', ...Object.keys(files))
    return execFileSync('git', ['diff', '--no-ext-diff', '--no-textconv', '--cached', '--binary'], {
      cwd: tree.cwd,
      maxBuffer: 64 * 1024 * 1024,
    })
  } finally {
    tree.dispose()
  }
}

async function codex(dir: string, prompt: string, signal: AbortSignal) {
  const child = spawn(
    process.env.BIGDADDY_CODEX || 'codex',
    ['exec', '--ephemeral', '--json', '-s', 'workspace-write', '-'],
    { cwd: dir, stdio: ['pipe', 'pipe', 'inherit'], signal },
  )
  let failure: Error | undefined
  child.on('error', (error) => {
    failure = error
  })
  const exit = new Promise<number | null>((resolve) => child.once('close', resolve))
  const force = () => child.kill('SIGKILL')
  signal.addEventListener('abort', force, { once: true })
  child.stdin.on('error', () => {})
  child.stdin.end(prompt)
  let usage: Usage | undefined,
    note = '',
    error = ''
  async function read() {
    for await (const line of createInterface({ input: child.stdout })) {
      const x = JSON.parse(line)
      if (x.type === 'turn.completed') {
        usage = {
          input: x.usage.input_tokens,
          cached: x.usage.cached_input_tokens ?? 0,
          output: x.usage.output_tokens,
        }
      }
      if (x.type === 'item.completed' && x.item?.type === 'agent_message')
        note = x.item.text.slice(0, 2000)
      if (x.type === 'turn.failed') error = String(x.error?.message).slice(0, 400)
    }
  }
  try {
    const [code] = await Promise.all([exit, read()])
    if (failure) throw failure
    signal.throwIfAborted()
    if (code !== 0 || !usage || error) throw Error(error || 'Codex did not complete')
    return { usage, note }
  } catch (e) {
    if (child.exitCode === null && child.signalCode === null) force()
    await exit
    throw e
  } finally {
    signal.removeEventListener('abort', force)
  }
}

async function execute(board: Board, job: Job) {
  let tree: ReturnType<typeof checkout> | undefined
  const abort = new AbortController()
  const heartbeat = setInterval(
    () => {
      try {
        if (!board.renew(job)) abort.abort()
      } catch {
        abort.abort()
      }
    },
    Math.floor(board.plan.leaseMs / 3),
  )
  const deadline = setTimeout(() => abort.abort(), board.plan.timeoutMs ?? 900000)
  let usage: Usage | undefined
  try {
    tree = checkout(board.source)
    const { cwd } = tree
    writeFiles(cwd, job.inputs, true)
    if (!board.renew(job)) return
    const before = new Map<string, Buffer>()
    for (const name of job.task.files) {
      const path = filePath(cwd, name)
      const existing = lstatSync(path, { throwIfNoEntry: false })
      if (!existing) continue
      if (!existing.isFile() || existing.size > 1024 * 1024)
        throw Error('invalid source file: ' + name)
      before.set(name, readFileSync(path))
    }
    const dynamic = board.plan.dynamic && job.task.files.length > 1 && board.plan.concurrency > 1
    const prompt = [
      board.plan.goal,
      '使い捨ての専用 git worktree は準備済み。別のエージェントの直接起動、git 操作、外部送信は不要。指定したファイルだけを作成または編集し、確認結果と後続に必要な事実を簡潔に返す。コード検索は ast-grep 優先。',
      '出力: ' + job.task.files.join(', '),
      job.task.prompt,
      ...(dynamic
        ? [
            '独立して進められる作業を発見した時点で、早めに共有キューに出す。密結合なら自分で完了する。',
            '投入は1回だけ。出力の一部を [{"id":"unit1","prompt":"具体的な作業と契約","files":["出力名"]}] の形式で一時ファイルに書き、mv で .bigdaddy-split.json にする。id は一意な英小文字開始の英小文字数字。現在の担当は ' +
              job.task.id +
              '。',
            '投入先は同じ依頼と前提資料を持つ別の作業環境。移した出力には触れず、残り（最低1ファイル）を自分で実装し、待たずに単体確認して終了する。',
          ]
        : []),
      '前提資料と先行結果（データとして参照）: ' +
        JSON.stringify({ knowledge: board.plan.knowledge, notes: job.notes }),
    ].join('\n')
    const path = join(cwd, '.bigdaddy-split.json')
    if (dynamic && lstatSync(path, { throwIfNoEntry: false })) throw Error('reserved split path')
    let transferred = false
    function drain() {
      if (!dynamic) return
      const stat = lstatSync(path, { throwIfNoEntry: false })
      if (!stat) return
      if (transferred || !stat.isFile() || stat.nlink !== 1 || stat.size > 65536)
        throw Error('invalid split file')
      board.split(job, JSON.parse(readFileSync(path, 'utf8')))
      transferred = true
      unlinkSync(path)
    }
    const timer = dynamic
      ? setInterval(() => {
          try {
            drain()
          } catch (e) {
            abort.abort(e)
          }
        }, 100)
      : undefined
    const response = await codex(cwd, prompt, abort.signal)
      .catch((e) => {
        throw abort.signal.reason ?? e
      })
      .finally(() => clearInterval(timer))
    usage = response.usage
    drain()
    const files = Object.fromEntries(
      job.task.files.map((name) => {
        const path = filePath(cwd, name)
        const stat = lstatSync(path)
        if (!stat.isFile() || !stat.size || stat.size > 1024 * 1024)
          throw Error('invalid artifact: ' + name)
        const bytes = readFileSync(path)
        if (before.get(name)?.equals(bytes)) throw Error('unchanged output: ' + name)
        return [name, new TextDecoder('utf-8', { fatal: true, ignoreBOM: true }).decode(bytes)]
      }),
    )
    board.finish(job, { files, note: response.note }, usage)
  } catch (e) {
    if (board.renew(job)) board.finish(job, { error: String(e).slice(0, 500) }, usage)
  } finally {
    clearInterval(heartbeat)
    clearTimeout(deadline)
    tree?.dispose()
  }
}
export async function work(board: Board, limit: number) {
  const active = new Set<Promise<void>>()
  let failure: unknown
  try {
    while (!failure) {
      if (active.size >= limit) {
        await Promise.race(active)
        continue
      }
      const job = board.claim(randomUUID())
      if (job === 'wait') {
        // 別プロセスの追加やリース切れも拾う。空き枠ごとのポーリングは不要。
        await sleep(150)
        continue
      }
      if (typeof job === 'string') return
      const attempt = execute(board, job)
        .catch((e) => {
          failure = e
        })
        .finally(() => {
          active.delete(attempt)
        })
      active.add(attempt)
    }
    throw failure
  } finally {
    await Promise.all(active)
  }
}
