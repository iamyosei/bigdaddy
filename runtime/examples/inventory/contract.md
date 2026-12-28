# 商品在庫の検索アプリ。仕様と受入例は全員合意済み
Node 26 組み込み機能のみ、ESM。全ファイルは最終的に同じ階層に配置する。
- db 担当は db.mjs。node:sqlite の DatabaseSync(':memory:') を使う。export function createStore(rows) は {search(q),close()} を返す。各行は {id:整数の一意な正数,name:文字列,stock:非負整数}。search は同期、既定は空文字。前後の空白を除いた検索語が name に含まれる商品（ASCII大小無視）を返す。% _ ' は通常文字。空なら全件。stock 降順、同数は id 昇順。列は入力と同じ3つ。パラメータをバインドする。close はDBを閉じる。
- api 担当は api.mjs。export function createApp(rows) で ./db.mjs の createStore を呼び、同期関数 handle(request) をプロパティに持つ {handle,close} を返す。Web標準 Request → Response。GET /items?q=文字列 は {items:検索結果} の JSON。q 省略可。q が複数なら400、他パス404、/items の GET 以外405、失敗時は {error:ステータス番号} のJSON。close でstoreを閉じる。ポートは開かない。
- ui 担当は ui.mjs。export async function render(handle,q='') で handle に http://local/items への GET Request を渡し、q を一つ渡す。200時は配列順に空白・改行なしの <ul><li data-id="1">Tea &amp; Milk (3)</li></ul> 形式。name は & < > " ' を順に &amp; &lt; &gt; &quot; &#39; にエスケープ。0件なら <p>Empty</p>。非200なら <p>Error</p>。
- qa 担当は app.test.mjs。node:test と node:assert/strict を使い ./api.mjs の createApp と ./ui.mjs の render で統合を検証。正常系、ソート、特殊文字検索とHTMLエスケープ、空、エラー400/404/405、表示エラーをカバー。テスト後にcloseする。
例：[{id:2,name:"Tea & Milk",stock:3},{id:1,name:"TEA",stock:3}] を q=" tea " で検索すると id 順に 1,2。q="&" なら2だけ。
