# Workflow

See the [README](../README.md) for setup.

## Overall flow

```mermaid
flowchart TD
    U["Your request"] --> W{"Explicit brief or handoff?"}
    W -->|no| X["Same agent agrees on requirements and implements"]
    X -.-> H["Optional lightweight read-only checks"]
    H -.-> V["Verify evidence and changes"]
    X --> V
    V -->|review required| R1
    V -->|review exempt| P1
    W -->|yes| B["Prepare brief"]
    B -->|brief only| E["Return brief"]
    B -->|"a screen changes"| D["Make a screen design, you agree"]
    D --> N
    B -->|"state transitions change"| S["Make a state design, you agree"]
    S --> N
    B -->|handoff| N{"Number of briefs"}
    N -->|"1"| I1["A separate session implements with poteto-mode"]
    I1 --> R1["Isolated review"]
    R1 --> P1["PR to the default branch"]
    P1 --> M["You merge"]
    N -->|"2 or more"| T["Parent cuts topic/slug<br/>and opens a draft PR"]
    T --> I2["Child sessions implement, starting with briefs<br/>whose dependencies are merged into the topic"]
    I2 --> R2["Isolated review"]
    R2 --> C["Child merges its PR into the topic"]
    C -->|"briefs remain"| I2
    C -->|"all merged"| Q["Parent runs QA<br/>opus medium subagent"]
    Q --> RD["Write results and the decision record<br/>to the draft PR, mark it ready"]
    RD --> M
    I2 -.->|"design choice outside the brief"| PA["Parent decides"]
    PA -.-> I2
```

## Rules

- One agent owns implementation. Only clear, reversible, local and directly verifiable low-risk edits can skip plugin review. Follow repository requirements.
- Almost every pstack skill (all but `setup-pstack`) is `disable-model-invocation: true`, so the model cannot start it with the Skill tool. It reads `SKILL.md` with the Read tool and follows it. You type `/pstack:<name>`. bigdaddy skills and yomiyasu use the Skill tool.
- For explicit handoffs with multiple briefs, the parent cuts `topic/<slug>` from the default branch (for example main), and the child sessions merge their isolated-review-passed PRs into the topic themselves. When the parent cuts the topic, it opens a draft PR from the topic to the default branch. The dependencies of each brief (including briefs that touch the same file) go in the draft PR, and only briefs whose dependencies are all merged into the topic start. When all children are merged, the parent runs QA with an opus medium subagent. The parent writes the result and the children's "判断の記録" (decision records) into the draft PR and marks it ready. You check only that PR and merge it. With one brief, there is one PR to the default branch, and you merge it.
- The items an implementation session asks you about are in one place, the "本人に必ず返すもの" section of `briefing` (merging to the default branch, writing to production data, external sends and feature flags the brief does not name, a change of direction). External sends and feature flags are decided when the brief is written.
- For a request that changes a screen, you agree on a screen design before the brief is handed off. A tool named in the working repository comes first, otherwise Claude Design. The implementer treats the screen design as the source of truth for look and operation, and QA checks the screen design against the implemented screens. Changes that only swap values such as wording or color are excluded.
- For a request that changes states or transitions (flows, retries, concurrency, lifecycles), you agree on a state design before hand-off. The parent draws the chart with pstack's `statechart` (Chart to spec) and checks its rules with `from-chart`. The agreed rules become invariants of the brief, and after implementation the implementer checks the code against the chart with `from-spec --against`.
- The first isolated review uses pstack's `blast-radius`. A brief asks for `tdd` when a bug fix has a cheap local test, and for `create-verification-skill` when nothing scripted checks UI, CLI or service behavior.
- The parent (briefing) finishes design and overall-direction decisions, and the check against the goal, before it hands off to a child. The "設計" section of the brief puts the implementer in a state where it can proceed without making design choices. A design choice outside the brief (a change of means, an effect on other briefs, a difference from the screen or state design) is sent by the child to the parent's id with `SendMessage`, and the parent decides.
- The scope of each isolated-review round is in the "回ごとの範囲" section of `references/isolated-review.md` in `review-triage-loop`. How a blocking finding from the second round on is sent to the parent and sorted is in the "2 回目以降の blocking" section of `review-triage-loop`.
- briefing uses proxy answers to reduce questions.
- pstack and yomiyasu (Japanese prose editing) are installed together as dependencies. Both are pinned by sha in `marketplace.json`.

## Main model of the implementation session

The active model stays in charge. Optional parallel help uses up to two Haiku agents or Codex `gpt-6-luna` agents with low effort. Give each a narrow question and verify the evidence. Keep work local when context transfer outweighs the gain or the model is unavailable. Required reviews remain independent.

For explicit Claude handoffs, `route-model.sh --session <playbook>` recommends the implementation model. Feature and Refactoring use `sonnet high`. Bug fix and Perf issue use `opus medium`.

## Skill roles

| skill | role |
|---|---|
| `briefing` | Checks scope. For a brief, observes first, applies matching [proxy answers](../plugins/bigdaddy/skills/briefing/references/proxy-answers.md), then asks about remaining gaps |
| `jev-gates` | Procedure for deciding branches, narrowing, and completion with Jev, and `scripts/jev.sh` |
| `review-triage-loop` | Sorts external review findings with Jev and fixes them by raising them to design. Also sets the number and scope of isolated review rounds |
| `agent-reasoning-playbook` | Checklist for reasoning, verification, decomposition, and metacognition |
| `logic-audit` | Checks claims and inferences with formal logic and builds arguments as strong as their evidence. In decision mode, audits a decision made during work with a four-item record and one Jev request |
| `usage-report` | Counts uses of skills, playbooks, principles, Jev, and subagents from conversation logs, and tokens by model, by main or subagent, and by agent type. Use it when looking for improvements |
