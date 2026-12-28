import { closeSync, openSync, readFileSync, unlinkSync, writeFileSync } from 'node:fs'
import { resolve, dirname } from 'node:path'

// 既存ファイルやリンク先は変更しない。出力は現在のディレクトリ直下のみ。
function render(manifest) {
  const { values, files } = JSON.parse(readFileSync(manifest, 'utf8'))
  if (
    !values ||
    typeof values !== 'object' ||
    Array.isArray(values) ||
    !Array.isArray(files) ||
    !files.length
  )
    throw Error('Invalid manifest')
  for (const value of Object.values(values)) {
    if (typeof value !== 'string' || !/^[a-zA-Z_][a-zA-Z_0-9]*$/.test(value))
      throw Error('Expected identifier')
  }
  return files.map((name) => {
    if (typeof name !== 'string' || !/^[a-zA-Z0-9_][a-zA-Z0-9._-]*$/.test(name))
      throw Error('Invalid file name')
    const template = readFileSync(resolve(dirname(manifest), name + '.tpl'), 'utf8')
    const body = template.replace(/\{\{([^{}]*)\}\}/g, (_, key) => {
      if (!Object.hasOwn(values, key)) throw Error('Unknown key: ' + key)
      return values[key]
    })
    if (!body.trim() || body.includes('{{')) throw Error('Invalid template')
    return { name, body }
  })
}

function create(outputs) {
  const created = []
  try {
    for (const { name, body } of outputs) {
      const fd = openSync(name, 'wx')
      created.push(name)
      try {
        writeFileSync(fd, body)
      } finally {
        closeSync(fd)
      }
    }
  } catch (error) {
    for (const name of created) unlinkSync(name)
    throw error
  }
  console.log(JSON.stringify(created))
}
try {
  create(render(process.argv[2]))
} catch (error) {
  console.error(error.message)
  process.exitCode = 1
}
