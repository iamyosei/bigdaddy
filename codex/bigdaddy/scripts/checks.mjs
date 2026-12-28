import { spawn } from 'node:child_process'
import { closeSync, fstatSync, mkdtempSync, openSync, readSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

// 独立したコマンドだけを渡す。再調査できるよう成功時も原本はローカルに残す。
async function run(dir, index, [file, ...args]) {
  const path = join(dir, index + '.log')
  const fd = openSync(path, 'wx+', 0o600)
  let code, failure, tail
  try {
    const child = spawn(file, args, { stdio: ['ignore', fd, fd] })
    child.on('error', (e) => {
      failure = e
    })
    code = await new Promise((resolve) => child.once('close', resolve))
    if (code !== 0 || failure) {
      const size = fstatSync(fd).size
      const bytes = Buffer.alloc(Math.min(size, 2048))
      tail = bytes.toString('utf8', 0, readSync(fd, bytes, 0, bytes.length, size - bytes.length))
    }
  } finally {
    closeSync(fd)
  }
  const ok = code === 0 && !failure
  if (!ok) process.exitCode = 1
  console.log(JSON.stringify({ index, ok, code, path, error: failure?.message, tail }))
}
async function main() {
  const commands = process.argv.slice(2).map((arg) => JSON.parse(arg))
  if (
    !commands.length ||
    !commands.every(
      (c) => Array.isArray(c) && c[0] && c.every((x) => typeof x === 'string' && !x.includes('\0')),
    )
  )
    throw Error('Provide each independent check as a JSON array of strings')
  const dir = mkdtempSync(join(tmpdir(), 'bigdaddy-checks-'))
  let next = 0
  async function worker() {
    while (next < commands.length) {
      const i = next++
      await run(dir, i, commands[i])
    }
  }
  await Promise.all([worker(), worker()])
}
main().catch((error) => {
  console.error(error.message)
  process.exitCode = 1
})
