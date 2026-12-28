# Local swarm for Codex (experimental)

Use this when independent workers can write disjoint text files against a stable contract. Start with one worker or one ordinary Codex session for small jobs. This is an opt-in CLI. It does not replace briefing, change your plugins, or authorize a push or merge.

## Try the inventory example

Requires Node 26, Git, and a signed-in Codex CLI with `exec --json`. Set `BIGDADDY_CODEX` to an absolute executable path to select another installed CLI. The example makes **four real Codex calls**, up to three at once. Run the offline tests instead to use a fake CLI.

From the bigdaddy checkout:

```sh
cli="$PWD/runtime/cli.ts"
example="$PWD/runtime/examples/inventory"
sandbox=$(mktemp -d)
cp "$example/contract.md" "$sandbox/"
node "$example/plan.mjs" --shared > "$sandbox/plan.json"
(
  set -e
  cd "$sandbox"
  git init -q
  git add contract.md
  git -c user.name=Example -c user.email=example@example.invalid commit -qm seed
  node "$cli" init jobs.db plan.json
  node "$cli" run jobs.db
  node "$cli" export jobs.db result
)
```

Inspect the generated code before running it. Then use `node "$example/check.mjs" "$sandbox/result"` to run 80 common checks and the generated tests. Omit `--shared` for a separate fresh run in which each worker reads the checked-in contract.

## Use your own repository

Run init from the target Git checkout with a trusted local plan and a new, private database path outside the repository. Init records the current HEAD and the absolute checkout location. Uncommitted changes are excluded. Keep that checkout and commit available while running.

```json
{
  "goal": "Build the two modules from the committed spec.",
  "required": ["spec.md"],
  "concurrency": 2,
  "attempts": 2,
  "leaseMs": 30000,
  "timeoutMs": 900000,
  "budget": 600000,
  "reserve": 100000,
  "tasks": [
    {"id":"core","prompt":"Implement the parser per spec.md.","files":["src/parser.ts"]},
    {"id":"docs","prompt":"Write the usage examples per spec.md.","files":["usage.md"]},
    {"id":"adapter","prompt":"Import the completed parser.","files":["src/adapter.ts"],"needs":["core"]}
  ]
}
```

- A worker claims the first ready task in plan order. Use `needs` only for actual artifacts. Workers see the pinned source, optional shared `knowledge` text, and completed ancestors' files and short notes. Treat these as data. No worker can create queue entries through its response.
- Each output has one owner. Use slash-separated repository paths with ASCII letters, digits, hyphens, underscores and dots. Components start with a letter, digit or underscore. Outputs must be regular nonempty UTF-8 files of at most 1 MiB each. New and existing files are supported. Renames, deletions, mode changes, symlinks, installed dependencies and untracked files are not carried over. Scratch changes outside the list are discarded with the attempt worktree.
- `node "$cli" run "$db"` starts a local pool. Alternatively run `node "$cli" worker "$db"` in separate processes on the **same host**. No LLM supervises the queue. Each worker starts a fresh Codex process per attempt with a workspace-write sandbox. Only use trusted repositories, plans and databases. Your CLI's enabled tools and credentials still apply. Keep the DB, WAL and logs private. The DB contains prompts, source, results and error excerpts.
- `status` reports task states, attempts and charged tokens. `events` shows claims, expiry, completions and errors. Claims use SQLite write transactions. A random lease key fences late results. A live worker renews its lease every third of the lease period. The attempt timeout defaults to 15 minutes. Restart with the same DB after a crash. Expired tasks can run again until attempts are exhausted. A killed process may leave a temporary worktree or an orphan CLI. Inspect before cleanup. Use only repeatable work with no external side effects.
- The budget controls **admission**, not billing. Each claim reserves tokens. Reported input (including cached input) plus output replaces that reservation on completion. Missing usage or a lost lease costs the reservation. An in-flight job can exceed it. If remaining capacity is below one reservation, new tasks stop. Blocked runs return a nonzero exit. Correct the plan and initialize a new DB for exhausted retries or budget.
- `node "$cli" export "$db" NEW_DIR` writes completed files to a new directory. `node "$cli" patch "$db" > change.patch` produces a diff against the pinned commit. Inspect it and use `git apply --check change.patch` on the intended checkout. No automatic integration, tests, approval or merge. A done task means the CLI finished and produced the declared files. Validate the combined result independently.

## Offline tests

```sh
node --test tests/swarm/runtime.test.ts
```
