import { test } from 'node:test'
import assert from 'node:assert/strict'
import { mkdtempSync, rmSync, writeFileSync, readFileSync, chmodSync, existsSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { execFile, execFileSync } from 'node:child_process'
import { promisify } from 'node:util'
import { Board, validate, type Plan, type Job } from '../../runtime/board.ts'

const usage = { input: 15, cached: 8, output: 5 }
const task = (id: string, ...needs: string[]) => ({ id, prompt: id, files: [id + '.txt'], needs })
const plan: Plan = {
  goal: 'example',
  concurrency: 2,
  attempts: 2,
  leaseMs: 5000,
  budget: 500,
  reserve: 100,
  tasks: [task('a'), task('b'), task('c', 'a')],
}
function memory(change: Partial<Plan> = {}) {
  return new Board(':memory:', {
    plan: { ...plan, ...change },
    source: { repo: 'fake', commit: 'fake' },
  })
}
function take(board: Board) {
  const job = board.claim('test')
  assert.notEqual(typeof job, 'string')
  return job as Job
}
function done(board: Board, job: Job) {
  board.finish(job, { files: { [job.task.files[0]]: job.task.id }, note: job.task.id }, usage)
}
test('cycles, conflicting outputs and traversal fail before execution', () => {
  for (const tasks of [
    [task('a', 'b'), task('b', 'a')],
    [task('a', 'missing')],
    [task('a'), task('a')],
    [task('a'), { ...task('b'), files: ['a.txt'] }],
    [{ ...task('a'), files: ['../a'] }],
  ]) {
    assert.throws(() => validate({ ...plan, tasks }))
  }
})
test('a spare worker can immediately take the next ready task', () => {
  const b = memory(),
    a = take(b),
    other = take(b)
  assert.equal(b.claim('extra'), 'wait')
  done(b, a)
  const c = take(b)
  assert.equal(c.task.id, 'c')
  assert.equal(c.inputs['a.txt'], 'a')
  assert.equal(c.notes.a, 'a')
  assert.throws(() => b.outputs())
  done(b, c)
  done(b, other)
  assert.equal(b.claim('next'), 'done')
  assert.equal(b.status().charged, 60)
  assert.equal(Object.keys(b.outputs()).length, 3)
  b.close()
})
test('expired attempts are fenced even if the same worker returns', () => {
  const b = memory({ tasks: [task('a')] })
  const old = take(b)
  assert.ok(b.renew(old))
  b.db.exec('UPDATE task SET until=0')
  assert.equal(b.renew(old), false)
  const retry = take(b)
  assert.throws(() => done(b, old), /lease lost/)
  done(b, retry)
  assert.equal(b.status().charged, 120)
  assert.deepEqual(
    b.events().map((e) => e.kind),
    ['init', 'claim', 'expired', 'claim', 'done'],
  )
  b.close()
})
test('budget reservations limit admission and account for overshoot', () => {
  const b = memory({ budget: 110 }),
    a = take(b)
  assert.equal(b.claim('extra'), 'wait')
  b.finish(a, { files: { 'a.txt': 'x' }, note: '' }, { input: 120, cached: 30, output: 2 })
  assert.equal(b.claim('extra'), 'blocked')
  assert.equal(b.status().charged, 122)
  b.close()
})
test('invalid output rolls back and exhausted retries block descendants', () => {
  const b = memory({ tasks: [task('a'), task('b', 'a')] }),
    a = take(b)
  assert.throws(() => b.finish(a, { files: { wrong: 'x' }, note: '' }, usage))
  b.finish(a, { error: 'aborted' })
  b.finish(take(b), { error: 'failed' }, usage)
  assert.equal(b.claim('more'), 'blocked')
  assert.deepEqual(
    b.status().tasks.map((t) => t.status),
    ['failed', 'pending'],
  )
  b.close()
})
test('CLI processes share a queue, hand off artifacts and leave the source intact', async (t) => {
  const cwd = mkdtempSync(join(tmpdir(), 'bd test '))
  t.after(() => rmSync(cwd, { recursive: true, force: true }))
  const cli = resolve('runtime/cli.ts')
  const git = (...args: string[]) => execFileSync('git', args, { cwd, encoding: 'utf8' })
  git('init', '-q')
  writeFileSync(join(cwd, 'spec'), 'pinned')
  writeFileSync(join(cwd, 'a.txt'), 'old')
  git('add', 'spec', 'a.txt')
  git('-c', 'user.name=Test', '-c', 'user.email=test@example.invalid', 'commit', '-qm', 'seed')
  const bin = join(cwd, 'fake')
  writeFileSync(
    bin,
    `#!/bin/sh
set -eu
read -r goal
read -r policy
read -r label out
test "$(cat spec)" = pinned
if [ "$out" = "a.txt, b.txt" ]; then
  echo '[{"id":"b","prompt":"write b","files":["b.txt"]}]' > tmp
  mv tmp .bigdaddy-split.json
  out=a.txt
  sleep 0.8
fi
if [ "$out" = c.txt ]; then test "$(cat a.txt)" = a.txt; fi
if [ "$out" = d.txt ]; then test "$(cat a.txt)" = a.txt; test "$(cat c.txt)" = c.txt; fi
sleep 0.1
echo "$out" > "$out"
echo '{"type":"turn.completed","usage":{"input_tokens":12,"cached_input_tokens":4,"output_tokens":5}}'
`,
  )
  chmodSync(bin, 0o755)
  const cmd = (...args: string[]) =>
    promisify(execFile)(process.execPath, [cli, ...args], {
      cwd,
      env: { ...process.env, BIGDADDY_CODEX: bin },
    })
  writeFileSync(join(cwd, 'auto'), JSON.stringify({ goal: 'example', files: ['a.txt', 'b.txt'] }))
  await cmd('init', 'elastic', 'auto')
  await cmd('run', 'elastic')
  const log = JSON.parse((await cmd('events', 'elastic')).stdout)
  assert.deepEqual(
    log.slice(0, 4).map((e: { kind: string }) => e.kind),
    ['init', 'claim', 'split', 'claim'],
  )
  assert.equal(log[3].id, 'b')
  await cmd('export', 'elastic', 'auto-out')
  assert.equal(readFileSync(join(cwd, 'auto-out', 'b.txt'), 'utf8'), 'b.txt\n')
  const configure = (required: string[]) =>
    writeFileSync(
      join(cwd, 'plan'),
      JSON.stringify({ ...plan, required, tasks: [...plan.tasks, task('d', 'c')] }),
    )
  configure(['absent'])
  await assert.rejects(cmd('init', 'board', 'plan'))
  assert.equal(existsSync(join(cwd, 'board')), false)
  configure(['spec'])
  await cmd('init', 'board', 'plan')
  await assert.rejects(cmd('init', 'board', 'plan'))
  writeFileSync(join(cwd, 'spec'), 'dirty')
  await Promise.all([1, 2, 3, 4].map(() => cmd('worker', 'board')))
  const events = JSON.parse((await cmd('events', 'board')).stdout)
  let peak = 0,
    count = 0
  for (const e of events) {
    count += e.kind === 'claim' ? 1 : e.kind === 'done' ? -1 : 0
    peak = Math.max(peak, count)
  }
  assert.equal(peak, 2)
  assert.equal(events.length, 9)
  assert.equal(JSON.parse((await cmd('status', 'board')).stdout).charged, 68)
  await cmd('export', 'board', 'out')
  await assert.rejects(cmd('export', 'board', 'out'))
  assert.equal(readFileSync(join(cwd, 'out', 'd.txt'), 'utf8'), 'd.txt\n')
  assert.equal(readFileSync(join(cwd, 'spec'), 'utf8'), 'dirty')
  const patch = (await cmd('patch', 'board')).stdout
  assert.match(patch, /-old/)
  assert.match(patch, /\+a\.txt/)
  execFileSync('git', ['apply', '--check', '-'], { cwd, input: patch })
  assert.equal(readFileSync(join(cwd, 'a.txt'), 'utf8'), 'old')
  writeFileSync(
    join(cwd, 'timeout-plan'),
    JSON.stringify({ ...plan, attempts: 1, timeoutMs: 30, tasks: [task('slow')] }),
  )
  await cmd('init', 'timeout', 'timeout-plan')
  await assert.rejects(cmd('run', 'timeout'))
  assert.equal(JSON.parse((await cmd('status', 'timeout')).stdout).tasks[0].status, 'failed')
  await assert.rejects(cmd('export', 'timeout', 'failed-output'))
  assert.equal(existsSync(join(cwd, 'failed-output')), false)
  assert.equal(git('worktree', 'list').trim().split('\n').length, 1)
})

test('a new process can resume a database after a claimant exits without a result', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'swarm-lease-'))
  t.after(() => rmSync(dir, { recursive: true, force: true }))
  const path = join(dir, 'run.db')
  const b = new Board(path, {
    plan: { ...plan, leaseMs: 1000, tasks: [task('only')] },
    source: { repo: 'unused', commit: 'unused' },
  })
  b.close()
  const output = execFileSync(
    process.execPath,
    [
      '--input-type=module',
      '-e',
      `
   import {Board} from './runtime/board.ts'
   const board=new Board(process.argv[1])
   process.stdout.write(JSON.stringify(board.claim('departed')))
 `,
      path,
    ],
    { encoding: 'utf8' },
  )
  const lost = JSON.parse(output)
  const resumed = new Board(path)
  const expires = resumed.status().tasks[0].until
  await new Promise((resolve) => setTimeout(resolve, Math.max(0, expires - Date.now() + 30)))
  const replacement = take(resumed)
  assert.notEqual(replacement.key, lost.key)
  assert.throws(() => done(resumed, lost), /lease lost/)
  done(resumed, replacement)
  assert.equal(resumed.status().state, 'done')
  assert.equal(resumed.status().tasks[0].tries, 2)
  resumed.close()
})

test('failure in one branch lets an independent branch finish', () => {
  const b = memory({ attempts: 1 })
  b.finish(take(b), { error: 'failed' }, usage)
  done(b, take(b))
  assert.equal(b.status().state, 'blocked')
  assert.deepEqual(
    b.status().tasks.map((t) => t.status),
    ['failed', 'done', 'pending'],
  )
  b.close()
})

test('nested transfers preserve inputs, downstream joins and exclusive ownership', () => {
  const b = memory({
    dynamic: true,
    tasks: [
      task('seed'),
      { ...task('a', 'seed'), files: ['a.txt', 'b.txt', 'c.txt'] },
      task('end', 'a'),
    ],
  })
  done(b, take(b))
  const a = take(b)
  b.split(a, [{ ...task('b'), files: ['b.txt', 'c.txt'] }])
  const child = take(b)
  assert.equal(child.inputs['seed.txt'], 'seed')
  b.split(child, [task('c')])
  assert.equal(b.claim('busy'), 'wait')
  done(b, a)
  const c = take(b)
  assert.equal(c.inputs['seed.txt'], 'seed')
  done(b, child)
  assert.equal(b.claim('join'), 'wait')
  done(b, c)
  const end = take(b)
  assert.deepEqual(Object.keys(end.inputs).sort(), ['a.txt', 'b.txt', 'c.txt', 'seed.txt'])
  done(b, end)
  assert.equal(b.status().state, 'done')
  b.close()
})
test('invalid splits roll back and retry can only resume retained files', () => {
  const b = memory({ dynamic: true, tasks: [{ ...task('a'), files: ['a.txt', 'b.txt', 'c.txt'] }] })
  const a = take(b)
  for (const batch of [
    [task('outside')],
    [task('b'), task('b')],
    [task('b', 'c'), task('c', 'b')],
    [task('b'), task('c'), { ...task('other'), files: ['a.txt'] }],
    [{ ...task('a'), files: ['b.txt'] }],
  ]) {
    assert.throws(() => b.split(a, batch))
    assert.equal(b.status().tasks.length, 1)
  }
  b.split(a, [task('b')])
  b.finish(a, { error: 'retry' }, usage)
  const retry = take(b)
  assert.deepEqual(retry.task.files, ['a.txt', 'c.txt'])
  assert.throws(() => b.split(a, [task('c')]), /lease lost/)
  assert.throws(() => b.split(retry, [task('b')]))
  b.close()
})
test('a transfer cannot bypass budget admission', () => {
  const b = memory({
    dynamic: true,
    budget: 100,
    tasks: [{ ...task('a'), files: ['a.txt', 'b.txt'] }],
  })
  const a = take(b)
  b.split(a, [task('b')])
  assert.equal(b.claim('extra'), 'wait')
  done(b, a)
  assert.equal(b.status().state, 'budget')
  b.close()
})

test('independent connections see live splits without replacing other branches', (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'bd-split-'))
  const path = join(dir, 'run.db')
  const first = new Board(path, {
    plan: {
      ...plan,
      dynamic: true,
      tasks: [
        { ...task('a'), files: ['a.txt', 'c.txt'] },
        { ...task('b'), files: ['b.txt', 'd.txt'] },
      ],
    },
    source: { repo: 'unused', commit: 'unused' },
  })
  const second = new Board(path)
  t.after(() => {
    first.close()
    second.close()
    rmSync(dir, { recursive: true, force: true })
  })
  const a = take(first),
    b = take(second)
  first.split(a, [task('c')])
  second.split(b, [task('d')])
  done(first, a)
  done(second, b)
  const c = take(second),
    d = take(first)
  assert.equal(c.task.id, 'c')
  assert.equal(d.task.id, 'd')
  done(second, c)
  done(first, d)
  assert.deepEqual(Object.keys(first.outputs()).sort(), ['a.txt', 'b.txt', 'c.txt', 'd.txt'])
})
