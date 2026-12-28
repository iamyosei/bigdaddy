import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import {
  copyFileSync,
  existsSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  symlinkSync,
  writeFileSync,
} from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test from 'node:test'
import { fileURLToPath, pathToFileURL } from 'node:url'

const script = fileURLToPath(new URL('../../codex/bigdaddy/scripts/scaffold.mjs', import.meta.url))
const fixture = new URL('fixtures/search/', import.meta.url)

function setup(t) {
  const cwd = mkdtempSync(join(tmpdir(), 'bd scaffold '))
  t.after(() => rmSync(cwd, { recursive: true, force: true }))
  const path = (name) => join(cwd, name)
  const run = (manifest) => {
    writeFileSync(path('plan.json'), JSON.stringify(manifest))
    return JSON.parse(
      execFileSync(process.execPath, [script, 'plan.json'], {
        cwd,
        encoding: 'utf8',
        stdio: 'pipe',
      }),
    )
  }
  return { run, path }
}
test('conflicting or linked output preserves existing content and rolls back new files', (t) => {
  const { run, path } = setup(t)
  writeFileSync(path('a.tpl'), '{{word}}')
  writeFileSync(path('b.tpl'), 'bar')
  writeFileSync(path('existing'), 'old')
  symlinkSync('existing', path('b'))
  const plan = { values: { word: 'foo' }, files: ['a', 'b'] }
  assert.throws(() => run(plan), /EEXIST/)
  assert.equal(readFileSync(path('existing'), 'utf8'), 'old')
  assert.ok(!existsSync(path('a')))
  assert.throws(() => run({ ...plan, files: ['a', 'a'] }), /EEXIST/)
  assert.ok(!existsSync(path('a')))
  assert.deepEqual(run({ ...plan, files: ['a'] }), ['a'])
  assert.throws(() => run({ values: { word: 'changed' }, files: ['a'] }), /EEXIST/)
  assert.equal(readFileSync(path('a'), 'utf8'), 'foo')
})
test('unknown keys, invalid substitutions and directory traversal fail before output', (t) => {
  const { run, path } = setup(t)
  writeFileSync(path('a.tpl'), 'ok')
  writeFileSync(path('b.tpl'), '{{missing}}')
  for (const bad of [
    { values: {}, files: ['a', 'b'] },
    { values: { missing: "a'bad" }, files: ['a', 'b'] },
    { values: {}, files: ['a', '../other'] },
  ]) {
    assert.throws(() => run(bad), /Unknown key|Expected identifier|Invalid file name/)
    assert.ok(!existsSync(path('a')))
  }
})
test('the same templates support a second resource without editing generated code', async (t) => {
  const { run, path } = setup(t)
  const input = JSON.parse(readFileSync(new URL('inventory.json', fixture)))
  for (const file of input.files) copyFileSync(new URL(file + '.tpl', fixture), path(file + '.tpl'))
  run({ ...input, values: { resource: 'books', label: 'title', rank: 'pages', query: 'term' } })
  const { createApp } = await import(pathToFileURL(path('api.mjs')))
  const books = [
    { id: 1, title: 'Tea%', pages: 10 },
    { id: 2, title: 'Tea', pages: 20 },
  ]
  const app = createApp(books)
  t.after(() => app.close())
  const get = (route, method = 'GET') => app.handle(new Request('http://local' + route, { method }))
  assert.deepEqual(await get('/books?term=TEA').json(), { books: [books[1], books[0]] })
  assert.deepEqual(await get('/books?term=%25').json(), { books: [books[0]] })
  assert.equal(get('/books?term=a&term=b').status, 400)
  assert.equal(get('/items').status, 404)
  assert.equal(get('/books', 'POST').status, 405)
})
