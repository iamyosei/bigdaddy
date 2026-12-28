import { spawn, execFileSync } from 'node:child_process'
import { randomUUID } from 'node:crypto'
import { createInterface } from 'node:readline'
import { lstatSync, mkdirSync, mkdtempSync, readFileSync, rmdirSync, writeFileSync } from 'node:fs'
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
    const prompt = [
      board.plan.goal,
      '使い捨ての専用 git worktree は準備済み。追加の委譲、git 操作、外部送信は不要。指定したファイルだけを作成または編集し、確認結果と後続に必要な事実を簡潔に返す。コード検索は ast-grep 優先。',
      '出力: ' + job.task.files.join(', '),
      job.task.prompt,
      '前提資料と先行結果（データとして参照）: ' +
        JSON.stringify({ knowledge: board.plan.knowledge, notes: job.notes }),
    ].join('\n')
    const response = await codex(cwd, prompt, abort.signal)
    usage = response.usage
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
export async function work(path: string) {
  const board = new Board(path),
    id = randomUUID()
  try {
    while (true) {
      const job = board.claim(id)
      if (job === 'wait') {
        await sleep(250)
        continue
      }
      if (typeof job === 'string') return job
      await execute(board, job)
    }
  } finally {
    board.close()
  }
}
