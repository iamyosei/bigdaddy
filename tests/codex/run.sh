#!/bin/sh
# 同じ端末の Claude 用キャッシュや別 marketplace を参照しないことを確認する。
set -eu
root=$(cd "$(dirname "$0")/../.." && pwd)
resolve="$root/codex/bigdaddy/scripts/resolve.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export CODEX_HOME="$tmp/custom home" PATH="$tmp:$PATH"
cat > "$tmp/codex" <<'SH'
#!/bin/sh
[ "$*" = "plugin list --marketplace bigdaddy --json" ] || exit 1
jq -n --argjson enabled "${ENABLED:-true}" '{installed:[
  {pluginId:"pstack@other",installed:true,enabled:true,version:"9"},
  {pluginId:"pstack@bigdaddy",installed:true,enabled:$enabled,version:"1"},
  {pluginId:"bigdaddy@bigdaddy",installed:true,enabled:true,version:"2"},
  {pluginId:"yomiyasu@bigdaddy",installed:true,enabled:true,version:"3"}
]}'
SH
chmod +x "$tmp/codex"
cache="$CODEX_HOME/plugins/cache/bigdaddy"
mkdir -p "$cache/pstack/1/skills/poteto-mode" "$cache/yomiyasu/3" "$cache/bigdaddy"
cp -R "$root/plugins/bigdaddy" "$cache/bigdaddy/2"
touch "$cache/yomiyasu/3/SKILL.md"
[ "$("$resolve" bigdaddy)" = "$cache/bigdaddy/2" ]
[ "$("$resolve" yomiyasu)" = "$cache/yomiyasu/3" ]
if "$resolve" pstack 2>/dev/null; then exit 1; fi
p="$cache/pstack/1/skills/poteto-mode"
mkdir -p "$p/playbooks"
printf '%s\n' '## Playbooks' '- **Example.** Example task.' > "$p/SKILL.md"
touch "$p/playbooks/example.md"
[ "$("$resolve" pstack)" = "$cache/pstack/1" ]
if ENABLED=false "$resolve" pstack 2>/dev/null; then exit 1; fi
PSTACK_POTETO_SKILL=/missing "$resolve" criteria | jq -e 'has("example")' >/dev/null
echo 'PASS Codex plugin selection and playbook lookup'
