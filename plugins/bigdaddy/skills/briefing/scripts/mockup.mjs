import { createHash } from 'node:crypto'
import { lstatSync, readFileSync, writeFileSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { pathToFileURL } from 'node:url'

function build(source, output, title = '画面設計') {
  if (!source || !output || !/\.html$/i.test(output))
    throw Error('node mockup.mjs SOURCE_DIR NEW.html [TITLE]')
  function read(name, optional = false) {
    const file = join(source, name)
    const stat = lstatSync(file, { throwIfNoEntry: false })
    if (optional && !stat) return ''
    if (!stat?.isFile()) throw Error('Expected regular file: ' + name)
    return new TextDecoder('utf-8', { fatal: true }).decode(readFileSync(file))
  }
  const body = read('body.html')
  const css = read('style.css', true)
  const js = read('script.js', true)
  if (!body.trim() || /<\/?(?:html|head|body|base|script|style|link|meta)\b/i.test(body))
    throw Error('Use an HTML body fragment, with styles and scripts in separate files')
  if (/<\/style/i.test(css) || /<\/script/i.test(js))
    throw Error('Escape embedded closing tags before packing')
  const escaped = title.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;')
  // 共有先でも外部の API や素材に依存せず、file: から開けるようにする。
  const html = `<!doctype html>
<html lang="ja">
<head>
<meta charset="utf-8">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; img-src data:; font-src data:; base-uri 'none'; form-action 'none'">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>${escaped}</title>
<style>
${css}
</style>
</head>
<body>
${body}
<script>
${js}
</script>
</body>
</html>
`
  writeFileSync(output, html, { flag: 'wx', mode: 0o600 })
  console.log(
    JSON.stringify({
      path: resolve(output),
      url: pathToFileURL(output).href,
      sha256: createHash('sha256').update(html).digest('hex'),
    }),
  )
}

try {
  build(...process.argv.slice(2))
} catch (error) {
  console.error(error.message)
  process.exitCode = 1
}
