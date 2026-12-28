import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { resolve } from 'node:path'
import { pathToFileURL } from 'node:url'
if (!process.argv[2]) throw Error('usage: node check.mjs OUTPUT_DIR [...]')
for (const dir of process.argv.slice(2)) {
  try {
    const { createApp } = await import(pathToFileURL(resolve(dir, 'api.mjs')).href)
    const { render } = await import(pathToFileURL(resolve(dir, 'ui.mjs')).href)
    const { createStore } = await import(pathToFileURL(resolve(dir, 'db.mjs')).href)
    const rows = [
      'A&b',
      'a_b',
      'aa',
      'A%b',
      '<p>',
      "' OR 1=1 --",
      'Tea + 豆',
      'x"\'&<>',
      'ab',
      'AB',
      'a+b',
      '🌳',
      'a&b',
    ].map((name, i) => ({ id: 30 - i, name, stock: i % 3 }))
    const escapeHtml = (s) =>
      s
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;')
        .replaceAll('"', '&quot;')
        .replaceAll("'", '&#39;')
    const app = createApp(rows),
      store = createStore(rows)
    let count = 0
    function eq(a, b) {
      assert.deepEqual(a, b)
      count++
    }
    const req = (path, method = 'GET') => app.handle(new Request('http://local' + path, { method }))
    for (const q of [
      '',
      ' ',
      'a',
      ' A ',
      '%',
      '_',
      "'",
      '&',
      'ab',
      '+',
      '豆',
      '🌳',
      'zz',
      '"',
      ' x',
      '1=1',
      ' <p> ',
    ]) {
      const expected = rows
        .filter((x) => x.name.toLowerCase().includes(q.trim().toLowerCase()))
        .sort((a, b) => b.stock - a.stock || a.id - b.id)
      eq(
        store.search(q).map((x) => ({ ...x })),
        expected,
      )
      const r = req('/items?' + new URLSearchParams({ q }))
      eq(r.status, 200)
      eq(await r.json(), { items: expected })
      eq(
        await render(app.handle, q),
        expected.length
          ? '<ul>' +
              expected
                .map(
                  (x) =>
                    '<li data-id="' + x.id + '">' + escapeHtml(x.name) + ' (' + x.stock + ')</li>',
                )
                .join('') +
              '</ul>'
          : '<p>Empty</p>',
      )
    }
    eq((await req('/items').json()).items.length, rows.length)
    for (const [p, m, s] of [
      ['/items?q=&q=', 'GET', 400],
      ['/items?a=1&q=x&q=y', 'GET', 400],
      ['/items/', 'GET', 404],
      ['/items', 'POST', 405],
      ['/items', 'DELETE', 405],
    ]) {
      const r = req(p, m)
      eq(r.status, s)
      eq(await r.json(), { error: s })
    }
    eq(await render(() => new Response('', { status: 503 })), '<p>Error</p>')
    store.close()
    app.close()
    execFileSync(process.execPath, ['--test', 'app.test.mjs'], {
      cwd: dir,
      encoding: 'utf8',
      timeout: 10000,
    })
    process.stdout.write(dir + ' ' + count + ' checks OK\n')
  } catch (e) {
    console.error(dir, e.message.slice(0, 250))
    process.exitCode = 1
  }
}
