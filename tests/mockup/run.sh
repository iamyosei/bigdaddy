#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
tool=plugins/bigdaddy/skills/briefing/scripts/mockup.mjs
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
out="$tmp/設計 1.html"
node "$tool" tests/mockup/example "$out" '茶 & </title>' > "$tmp/info"
node --input-type=module - "$tmp/info" <<'JS'
import {readFileSync} from 'node:fs'
import {createHash} from 'node:crypto'
import assert from 'node:assert/strict'
const info=JSON.parse(readFileSync(process.argv[2]))
const html=readFileSync(new URL(info.url),'utf8')
assert.equal(createHash('sha256').update(html).digest('hex'), info.sha256)
assert.ok(html.includes('<title>茶 &amp; &lt;/title&gt;</title>'))
assert.ok(html.includes("default-src 'none'"))
for(const file of ['body.html','style.css','script.js']) {
  assert.ok(html.includes(readFileSync('tests/mockup/example/'+file,'utf8')))
}
JS
cp "$out" "$tmp/original"
if node "$tool" tests/mockup/example "$out" 2>/dev/null; then exit 1; fi
cmp "$tmp/original" "$out"
printf '<p>試作</p>' > "$tmp/body.html"
node "$tool" "$tmp" "$tmp/plain.html" >/dev/null
printf '</script>' > "$tmp/script.js"
if node "$tool" "$tmp" "$tmp/bad.html" 2>/dev/null; then exit 1; fi
test ! -e "$tmp/bad.html"
echo 'PASS portable mockup, version preservation and validation'
