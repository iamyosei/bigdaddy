import { createStore } from './db.mjs'

const fail = status => Response.json({ error: status }, { status })

export function createApp(rows) {
  const store = createStore(rows)
  return {
    handle(request) {
      const url = new URL(request.url)
      if (url.pathname !== '/{{resource}}') return fail(404)
      if (request.method !== 'GET') return fail(405)
      const terms = url.searchParams.getAll('{{query}}')
      if (terms.length > 1) return fail(400)
      return Response.json({ ['{{resource}}']: store.search(terms[0]) })
    },
    close: store.close,
  }
}
