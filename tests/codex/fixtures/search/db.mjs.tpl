import { DatabaseSync } from 'node:sqlite'

export function createStore(rows) {
  const db = new DatabaseSync(':memory:')
  db.exec('CREATE TABLE records (id INTEGER PRIMARY KEY, "{{label}}" TEXT, "{{rank}}" INTEGER)')
  const insert = db.prepare('INSERT INTO records VALUES (?, ?, ?)')
  for (const row of rows) insert.run(row.id, row.{{label}}, row.{{rank}})
  const find = db.prepare('SELECT * FROM records WHERE instr(lower("{{label}}"), lower(?)) > 0 ORDER BY "{{rank}}" DESC, id ASC')
  return {
    search: (term = '') => find.all(term.trim()).map(row => ({ ...row })),
    close: () => db.close(),
  }
}
