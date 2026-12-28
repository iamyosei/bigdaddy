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
