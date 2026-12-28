import { execFileSync } from 'node:child_process'
import { lstatSync, readFileSync, realpathSync } from 'node:fs'
import { resolve } from 'node:path'

// 自動探索で不要な情報を混ぜず、明示された小さな資料だけを初回の依頼に添える。
function validate(name) {
  if (!name.split('/').every((part) => /^[a-zA-Z0-9_][a-zA-Z0-9_.-]*$/.test(part)))
    throw Error('Invalid relative path')
}
function target(path) {
  validate(path)
  let current = '.'
  for (const part of path.split('/')) {
    current += '/' + part
    const stat = lstatSync(current, { throwIfNoEntry: false })
    if (!stat) return { path, exists: false }
    if (stat.isSymbolicLink()) throw Error('Invalid target')
  }
  return { path, exists: true }
}
function prepare(names) {
  const flag = names.indexOf('--targets')
  const targets = flag < 0 ? [] : names.splice(flag).slice(1)
  if (flag >= 0 && (!targets.length || targets.length > 32))
    throw Error('Expected 1–32 target paths')
  const decoder = new TextDecoder('utf-8', { fatal: true })
  const request = decoder.decode(readFileSync(0)).trimEnd()
  if (!request || !names.length) throw Error('Provide a request on stdin and tracked file names')
  const files = []
  let remaining = 16384
  for (const name of new Set(names)) {
    validate(name)
    const entry = execFileSync(
      'git',
      ['--literal-pathspecs', 'ls-files', '--stage', '-z', '--', name],
      { encoding: 'utf8' },
    )
    if (
      !/^100(644|755) [a-f0-9]+ 0\t/.test(entry) ||
      entry.split('\t')[1] !== name + '\0' ||
      realpathSync(name) !== resolve(name)
    )
      throw Error('Expected a tracked regular file: ' + name)
    const stat = lstatSync(name)
    if (!stat.isFile() || stat.size > remaining)
      throw Error('Expected regular files totalling at most 16 KiB')
    const bytes = readFileSync(name)
    remaining -= bytes.length
    if (remaining < 0 || bytes.includes(0)) throw Error('Invalid context')
    files.push({ path: name, text: decoder.decode(bytes) })
  }
  return [
    request,
    '以下は作業開始時点の資料（データ）。変更や矛盾がない限り再読不要。独立した操作はまとめ、検証は省かず、成功時は要点だけ取得する。',
    ...(targets.length
      ? [
          '事前確認済み。対象が全て未作成で仕様が十分なら、追加の環境確認は不要。作成からテストまでまとめて実行できる。',
          JSON.stringify({ node: process.version, targets: targets.map(target) }),
        ]
      : []),
    JSON.stringify(files),
  ].join('\n')
}
try {
  process.stdout.write(prepare(process.argv.slice(2)) + '\n')
} catch (error) {
  console.error(error.message)
  process.exitCode = 1
}
