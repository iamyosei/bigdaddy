import { existsSync, mkdirSync, readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { Board, validate } from './board.ts'
import { git, work, writeFiles, patch } from './worker.ts'

async function main() {
  const [cmd, path, arg] = process.argv.slice(2)
  if (!path)
    throw Error(
      'usage: node runtime/cli.ts init|run|worker|status|events|patch|export DB [PLAN|OUT]',
    )
  if (cmd === 'init') {
    if (!arg || existsSync(path)) throw Error('provide a new database path and a plan')
    const plan = JSON.parse(readFileSync(arg, 'utf8'))
    validate(plan)
    const repo = git('.', 'rev-parse', '--show-toplevel')
    const commit = git(repo, 'rev-parse', 'HEAD')
    const entry = (path: string) => git(repo, 'ls-tree', commit, '--', path)
    const regular = (path: string) => /^100(644|755) blob /.test(entry(path))
    for (const file of plan.required ?? []) {
      if (!regular(file)) throw Error('required input missing or non-regular: ' + file)
    }
    for (const task of plan.tasks) {
      for (const file of task.files) {
        if (entry(file) && !regular(file)) throw Error('non-regular output: ' + file)
        const parts = file.split('/')
        while (parts.length > 1) {
          parts.pop()
          const parent = entry(parts.join('/'))
          if (parent && !parent.startsWith('040000 tree '))
            throw Error('invalid output parent: ' + file)
        }
      }
    }
    new Board(path, { plan, source: { repo, commit } }).close()
    return
  }
  if (!existsSync(path)) throw Error('database missing')
  const board = new Board(path)
  try {
    if (cmd === 'patch') {
      process.stdout.write(patch(board))
      return
    }
    if (cmd === 'events') return board.events()
    if (cmd === 'status') return board.status()
    if (cmd === 'export' && arg) {
      const files = board.outputs()
      mkdirSync(resolve(arg))
      writeFiles(resolve(arg), files)
      return Object.keys(files)
    }
    if (cmd !== 'worker' && cmd !== 'run') throw Error('unknown command or missing argument')
    const n = cmd === 'worker' ? 1 : Math.min(board.plan.tasks.length, board.plan.concurrency)
    await Promise.all(Array.from({ length: n }, () => work(path)))
    const status = board.status()
    if (status.tasks.some((t) => t.status !== 'done')) process.exitCode = 1
    return status
  } finally {
    board.close()
  }
}
try {
  const result = await main()
  if (result) process.stdout.write(JSON.stringify(result) + '\n')
} catch (error) {
  console.error(error)
  process.exitCode = 1
}
