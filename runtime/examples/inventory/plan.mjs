import { readFileSync } from 'node:fs'
const dynamic = process.argv.includes('--dynamic')
const shared = dynamic || process.argv.includes('--shared')
const contract = readFileSync(new URL('contract.md', import.meta.url), 'utf8')
const tasks = Object.entries({
  db: 'db.mjs',
  api: 'api.mjs',
  ui: 'ui.mjs',
  qa: 'app.test.mjs',
}).map(([id, file]) => ({
  id,
  files: [file],
  prompt:
    (shared ? '共有資料に contract.md の全文があるので再読不要。' : 'contract.md を読み、') +
    id +
    ' 担当の実装のみ行う。検証は node --check ' +
    file +
    ' のみ。',
}))
process.stdout.write(
  JSON.stringify(
    {
      goal: 'ローカル在庫検索アプリ。ほかの担当とは独立。check.mjs は採点用なので読まない。',
      required: ['contract.md'],
      ...(dynamic ? { files: tasks.flatMap((t) => t.files) } : { tasks }),
      concurrency: 3,
      attempts: 1,
      leaseMs: 30000,
      reserve: 150000,
      budget: 900000,
      knowledge: shared ? contract : undefined,
    },
    null,
    2,
  ) + '\n',
)
