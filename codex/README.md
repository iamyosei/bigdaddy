# Single-agent CLI helpers

These scripts work with Node.js 22+ and Git. They run locally and require no additional npm packages. Run from the target checkout after copying the skill as described in the [install guide](../README.md#codex).

## Attach a short specification before the first turn

```sh
scripts="${CODEX_HOME:-$HOME/.codex}/skills/bigdaddy/scripts"
prompt=$(printf '%s\n' 'Implement the parser per spec.md and run the tests.' |
  node "$scripts/context.mjs" spec.md --targets parser.mjs parser.test.mjs) &&
  printf '%s\n' "$prompt" | codex exec -
```

The helper prints a prompt. Only the final pipe sends it to Codex. Choose trusted files you can share with the model. Their working copies, including local edits, must be regular Git-tracked UTF-8 files, up to 16 KiB combined. Use relative paths with ASCII letters, digits, underscores, hyphens and dots. Each component must start with a letter, digit or underscore. Duplicate paths are included once.

Optional `--targets` takes 1–32 paths and appends their existence and the local Node version. It never includes the contents of these paths. Use this in a fresh worktree for known deliverables. Refresh the snapshot after changes. In an existing chat, skip this step if the model has the information already.

## Run independent checks in one tool call

```sh
node "$scripts/checks.mjs" '["node","--test","parser.test.mjs"]' '["node","--check","parser.mjs"]'
```

Each argument is a JSON array of executable and arguments. These commands run with your permissions in the same checkout. Use trusted, independent commands with no shared mutable outputs. Run prerequisites separately. Don't pass watch tasks or commands that require input.

Up to two run at once. Each result line contains the zero-based command index, success flag, exit code and private temporary log path. A failure includes the last 2 KiB of combined output. A failed check makes the overall command fail even when another succeeds. Inspect the log for warnings, skipped tests and test counts before declaring success. Remove private logs after use. Short commands with small outputs may be cheaper to run directly.

Run `sh tests/codex/solo.sh` in the bigdaddy repository for offline tests.

To compare five local test suites with the same commands and checkout, run `node tests/codex/benchmark.mjs` from the bigdaddy repository. It alternates serial and batched execution, three samples each, and prints elapsed milliseconds and stdout bytes. This offline measurement does not call a model or estimate token usage.

## Reuse a stable implementation

Use `scripts/scaffold.mjs` when a project already has trusted templates for the recurring part of a task. Keep one-off application logic and tests with the agent. The generator runs locally, makes no model calls and does not run the generated code.

For example, run this from the bigdaddy checkout with Node 26. It creates two files in a fresh temporary directory.

```sh
root=$PWD
dest=$(mktemp -d)
(
  cd "$dest" &&
  node "$root/codex/bigdaddy/scripts/scaffold.mjs" "$root/tests/codex/fixtures/search/inventory.json"
)
```

The manifest lists output filenames in `files` and substitutions in `values`. Each output takes its source from a sibling file named `<filename>.tpl`. The example uses `{{resource}}`, `{{query}}`, `{{label}}` and `{{rank}}` to implement a SQLite text search and a GET endpoint. To try a second resource, see `node --test tests/codex/scaffold.mjs`.

- Use a private, idle output directory. Only flat filenames are supported. Existing files and links are rejected. On write failure, the tool attempts to remove only files it created during this run.
- Use trusted templates and review the manifest. Values are ASCII identifiers, not arbitrary strings. The tool does no language-specific validation. It cannot detect reserved or colliding field names.
- Before handing off to Codex, tell it which files already exist, their interfaces, and what still needs implementing. Verify the full result, including generated code. Keep the templates only if future reuse justifies maintaining them.
