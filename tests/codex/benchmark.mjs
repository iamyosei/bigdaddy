// 同じ検証を直列と2並列で交互に走らせ、プロセス起動込みの時間と出力バイト数を比べる。
import { execFileSync } from 'node:child_process'
import { mkdtempSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'

const cwd = fileURLToPath(new URL('../../', import.meta.url))
const commands = ['codex', 'briefing-state', 'plugin-root', 'prose-budget'].map((name) => [
  'sh',
  'tests/' + name + '/run.sh',
])
commands.push(['sh', 'tests/codex/solo.sh'])
const temp = mkdtempSync(join(tmpdir(), 'bd-offline-'))
function run([file, ...args]) {
  return execFileSync(file, args, { cwd, env: { ...process.env, TMPDIR: temp } })
}
function measure(mode) {
  const start = performance.now()
  const result =
    mode === 'serial'
      ? Buffer.concat(commands.map(run))
      : run([
          'node',
          'codex/bigdaddy/scripts/checks.mjs',
          ...commands.map((c) => JSON.stringify(c)),
        ])
  const ms = performance.now() - start
  if (mode === 'batch') {
    const rows = result
      .toString()
      .trim()
      .split('\n')
      .map((s) => JSON.parse(s))
    if (
      rows.length !== commands.length ||
      !commands.every((_, i) => rows.some((r) => r.index === i && r.ok))
    )
      throw Error('incomplete batch')
  }
  console.log(JSON.stringify({ mode, ms: Math.round(ms), bytes: result.length }))
}
try {
  for (const mode of ['serial', 'batch', 'batch', 'serial', 'serial', 'batch']) measure(mode)
} finally {
  rmSync(temp, { recursive: true, force: true })
}
