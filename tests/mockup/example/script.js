const beans = [
  ['ハウスブレンド', 'House Blend', '中深煎り', 24, '#275c4a'],
  ['エチオピア イルガチェフェ', 'Yirgacheffe', '浅煎り', 3, '#e79061'],
  ['ブラジル セラード', 'Cerrado', '深煎り', 16, '#445d87'],
  ['コロンビア ウィラ', 'Huila', '中煎り', 5, '#c79a39']
]
const search = document.querySelector('input')
const state = document.querySelector('select')
const items = document.querySelector('#items')
const filters = document.querySelectorAll('[data-filter]')
let low = false
function render() {
  const query = search.value.trim().toLowerCase()
  const rows = beans.filter(([name, en, , count]) => (!low || count <= 5) && (name + en).toLowerCase().includes(query))
  const message = {
    loading: '在庫を読み込んでいます…',
    error: '在庫を取得できませんでした',
    empty: '登録された銘柄はありません',
    ready: rows.length ? '' : '条件に合う銘柄はありません'
  }[state.value]
  items.innerHTML = message
    ? `<div class="empty"><p>${message}</p>${state.value==='error'?'<button class="retry">再試行</button>':''}</div>`
    : rows.map(([name, en, roast, count, color]) => `
    <article>
      <svg viewBox="0 0 62 72" aria-hidden="true">
        <ellipse cx="31" cy="67" rx="23" ry="3" fill="#dedfd5"/>
        <path d="M12 4h38l4 61H8Z" fill="${color}"/>
        <path d="M12 9h38M10 60h42" stroke="#000" opacity=".24"/>
        <rect x="16" y="19" width="30" height="32" rx="1" fill="#fff7dd"/>
        <circle cx="31" cy="31" r="7" fill="${color}"/>
        <path d="M25 35l12-8M22 43h18M26 46h10" stroke="#153e33"/>
      </svg>
      <div><h2>${name}</h2><small>${roast} ・ 200g</small></div>
      <div class="stock ${count <= 5 ? 'low' : ''}"><span>${count}</span> 袋</div>
    </article>`).join('')
}
filters.forEach(button => button.onclick = () => {
  low = button.dataset.filter === 'low'
  filters.forEach(b => b.setAttribute('aria-pressed', b === button))
  render()
})
items.onclick = e => {
  if (e.target.matches('.retry')) {
    state.value = 'ready'
    render()
  }
}
search.oninput = state.onchange = render
render()
