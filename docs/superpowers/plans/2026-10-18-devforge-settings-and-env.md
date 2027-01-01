# DevForge Workspace Settings Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** One per-workspace `.devforge/settings.json`, created by a `devforge-init` skill and switched by a `devforge-env` skill, that every config-reading DevForge skill resolves from first.

**Architecture:** Markdown skills plus small bash + `jq` scripts, no Node. `devforge-init` and `devforge-env` each ship one script the agent runs (deterministic and testable, instead of prose steps). Each of the ten existing `resolve_config.sh` scripts gets the same settings lookup pasted in ahead of its legacy `.claude/<skill>.json` logic.

**Tech Stack:** bash, jq, markdown SKILL.md files; tests are bash scripts like the existing `tests/*.test.sh`.

**Spec:** `docs/superpowers/specs/2026-10-18-devforge-settings-and-env-design.md`

## Global Constraints

- No Node.js runtime code; bash + `jq` only. `jq` is the only dependency.
- Skill names are `devforge-init` and `devforge-env` (dirs `skills/devforge-init/`, `skills/devforge-env/`); frontmatter `name` must equal the dir name.
- No host-specific tool names in any SKILL.md (`tests/skills.test.sh` enforces).
- Settings discovery: walk up from `$PWD` to `/`; first `.devforge/settings.json` wins (except `devforge-init`, which checks the current directory only).
- JSON written to disk is 2-space pretty-printed (`jq --indent 2`, which is jq's default).
- Exact strings:
  - `Workspace already initialized. Run /devforge:devforge-env to check status or edit .devforge/settings.json directly.`
  - `✅ devforge workspace initialized successfully! You can now configure your environments, database, Azure, and portals in .devforge/settings.json`
  - `.gitignore` lines: `# devforge plugin config`, `.devforge`, `.devforge/`
- Every test sets `HOME` to a temp dir and works in a temp dir whose path contains a space.
- Do not commit the repo's own `.devforge/`, `agents/`, `skills/cherry-pick-pr/`, `skills/open-pr/`, `docs/prompts/`, or the user's uncommitted `README.md` edits unless a task says so.

## Review Focus

1. **`settings.json` is not valid JSON** (hand-edit typo): resolvers and `env.sh` exit non-zero naming the file; they never silently fall back to legacy config. Tests: Task 3 `invalid_json`, Task 2 `status_invalid_json`.
2. **`.gitignore` without a trailing newline**: appended lines must start on their own line. Test: Task 1 `gitignore_no_trailing_newline`.
3. **`env.sh use` must touch only `active_environment`**: every other key and value (including portal passwords) is preserved byte-for-byte apart from that one value. Test: Task 2 `use_preserves_rest`.
4. **Active environment has no block for this skill** (e.g. `staging` only in portals): resolver warns, falls back to legacy; with no legacy, exits non-zero. Tests: Task 3 `fallback_legacy`, `untouched_template`.
5. **Paths with spaces** (workspace in `~/My Work/`): all scripts quote paths. Covered by the global "path contains a space" rule in every test.

---

### Task 0: Branch and baseline

**Files:** none created.

- [ ] **Step 1:** `git switch -c feat/workspace-settings`
- [ ] **Step 2:** Commit the ten moved-in skills unchanged so later diffs are reviewable:

```bash
git add skills/{app-insights-kql,azure-cache-redis,azure-cosmos-db,azure-monitor,azure-postgresql,azure-signalr,azure-sql-database,chrome-devtools-frontend,log-analytics-workspace,storage-app-service-logs}
git commit -m "feat: move Azure, SQL, logs and Chrome DevTools skills into DevForge"
```

- [ ] **Step 3:** `tests/skills.test.sh` → all `ok`.

---

### Task 1: Settings template and `devforge-init`

**Files:**
- Create: `skills/devforge-init/SKILL.md`
- Create: `skills/devforge-init/assets/settings.template.json`
- Create: `skills/devforge-init/scripts/init.sh` (executable)
- Create: `tests/settings.test.sh` (executable)
- Modify: `.github/workflows/ci.yml` (add step `Validate workspace settings` → `run: tests/settings.test.sh`)

**Interfaces:**
- Produces: `init.sh` — no args; operates on `$PWD`; locates template at `"$(dirname "$0")/../assets/settings.template.json"`; exit 0 on both "created" and "already initialized"; exit 1 if `jq` missing.
- Produces: template shape (spec §Schema). Envs `qa` and `production` in `infrastructure.database`, `infrastructure.azure`, every skill block, and every portal's `environments`. Skill blocks for the ten skills listed in the spec, fields = that skill's `assets/config.example.json` fields minus `subscriptionId`, every value `""` (redis `port` may be `6380`). `infrastructure.database` and `infrastructure.azure` string values are also `""`, so an untouched template never resolves for any skill, `azure-sql-database` included. Top-level `version` `"1.0.0"`, `workspace_type` `""`, `active_environment` `"qa"`, `features.chrome_devtools_mcp` `true`, `integrations.jira.enabled` `false`. Portals `backend`, `cobra`, `field`, `admin` copied from the sample at repo-root `.devforge/settings.json` (backend has no `credentials`/`login_path`).
- Produces: `tests/settings.test.sh` harness — functions `fail`, `pass`, `new_ws` (makes `"$TMP/ws <n>"`, exports `HOME="$TMP/home"`), same style as `tests/skills.test.sh`. Later tasks append cases.

- [ ] **Step 1: Write failing tests** in `tests/settings.test.sh`:
  - `template_valid`: `jq empty` passes; `.infrastructure | keys` contains all ten skill names plus `database`, `azure`; every skill block has `qa` and `production`; `[.infrastructure | .. | strings] | all(. == "")` is `true`.
  - `init_monorepo`: in a ws with `.git/` dir, run `init.sh` → stdout is the success string; `.workspace_type == "monorepo"`; `.active_environment == "qa"`; file is byte-identical to `jq --indent 2 . file`.
  - `init_polyrepo`: no `.git` → `.workspace_type == "polyrepo"`.
  - `init_already`: second run prints the already-initialized string, file unchanged (`cmp` with a copy).
  - `gitignore_created`: no `.gitignore` → afterwards it ends with the three lines in order.
  - `gitignore_idempotent`: run init, delete `.devforge/`, run again → each of the three lines appears exactly once.
  - `gitignore_partial`: `.gitignore` already has `.devforge/` only → afterwards `.devforge` present once, `.devforge/` present once.
  - `gitignore_no_trailing_newline`: `.gitignore` is `printf 'node_modules/'` → afterwards line 1 is exactly `node_modules/`.
- [ ] **Step 2:** `tests/settings.test.sh` → FAIL (files missing).
- [ ] **Step 3:** Create the template and `init.sh`. Write `workspace_type` with `jq --arg t "$type" '.workspace_type = $t'`. Before appending to `.gitignore`, add a newline if the file is non-empty and doesn't end in one; append the comment line only when at least one of the two entries is missing.
- [ ] **Step 4:** Write `skills/devforge-init/SKILL.md`: frontmatter `name: devforge-init`, a description that triggers on "init devforge", "set up devforge settings" (not on generic "initialize the project"). Body: run `scripts/init.sh` from the workspace root, relay its output verbatim, then point the user at `.devforge/settings.json` and `devforge-env`. Mention that `assets/settings.template.json` is the source.
- [ ] **Step 5:** `tests/settings.test.sh` and `tests/skills.test.sh` → PASS.
- [ ] **Step 6: Commit** `feat: add devforge-init skill and settings template`.

---

### Task 2: `devforge-env`

**Files:**
- Create: `skills/devforge-env/SKILL.md`
- Create: `skills/devforge-env/scripts/env.sh` (executable)
- Modify: `tests/settings.test.sh`

**Interfaces:**
- Consumes: template from Task 1 (for fixtures, via `init.sh`).
- Produces: `env.sh status` → stdout `Active environment: <env>` then `Settings: <abs path>`; exit 0. `env.sh use <name>` → on success stdout `Active environment: <name>`; exit 0. Invalid name → stderr `Unknown environment '<name>'. Available: <comma-separated sorted list>`, exit 1, file unchanged. No settings file found → stderr names `devforge-init`, exit 1. Invalid JSON → stderr `not valid JSON: <path>`, exit 1.
- Valid environment names = `[ (.infrastructure // {} | .[] | objects | keys[]), (.portals // {} | .[] | (.environments // {}) | keys[]) ] | unique`.

- [ ] **Step 1: Write failing tests:**
  - `status_reports`: after `init.sh`, `env.sh status` prints `Active environment: qa` and the settings path.
  - `status_from_child`: run `status` from `ws/child/` → same output (walk-up).
  - `status_no_settings`: exit 1, stderr contains `devforge-init`.
  - `status_invalid_json`: settings file `{` → exit 1, stderr contains `not valid JSON`.
  - `use_valid`: `use production` → exit 0; `.active_environment == "production"`.
  - `use_portal_only_env`: add `.portals.cobra.environments.staging` to the fixture → `use staging` succeeds.
  - `use_invalid`: `use nope` → exit 1, stderr lists `production, qa`, file unchanged (`cmp`).
  - `use_preserves_rest`: `jq 'del(.active_environment)'` of the file before and after `use production` are equal, and the file is still `jq --indent 2` formatted.
- [ ] **Step 2:** Run → FAIL.
- [ ] **Step 3:** Implement `env.sh`. Write via `jq ... > "$file.tmp" && mv "$file.tmp" "$file"`.
- [ ] **Step 4:** Write `skills/devforge-env/SKILL.md`: `name: devforge-env`; usage `status` / `use <env>` by running `scripts/env.sh`; relay output. Include an "Active config lookup" section (the spec's `getActiveConfig` replacement) with the two `jq` snippets from the spec, using the discovered settings path.
- [ ] **Step 5:** Tests → PASS.
- [ ] **Step 6: Commit** `feat: add devforge-env skill`.

---

### Task 3: Settings lookup in nine resolvers

All `skills/<s>/scripts/resolve_config.sh` except `azure-sql-database` (Task 4).

**Files:**
- Modify: `skills/{app-insights-kql,azure-cache-redis,azure-cosmos-db,azure-monitor,azure-postgresql,azure-signalr,chrome-devtools-frontend,log-analytics-workspace,storage-app-service-logs}/scripts/resolve_config.sh`
- Modify: `tests/settings.test.sh`

**Interfaces:**
- Produces (all ten resolvers, Task 4 included): `--env` optional. Settings path success output = the block the legacy path would emit for the same fields (including the script's defaults, e.g. redis `port: 6380`) plus `env`, `envFrom` (`"flag"` | `"active_environment"`), `source` (abs settings path). Legacy path output unchanged. The `qa|production` restriction is removed in all paths.

Shared block, pasted after argument parsing, replacing the "env required" and "qa|production" checks. `$ENV` stands for whatever the script calls it (`ENV` or `ENV_NAME`); `REQUIRED_FIELDS` and `SKILL_NAME` must be defined above it (add `SKILL_NAME` to `app-insights-kql`):

```bash
# --- .devforge/settings.json (checked before the .claude/ files) ------------
find_devforge_settings() {
  local dir="$PWD"
  while :; do
    [[ -f "$dir/.devforge/settings.json" ]] && { printf '%s' "$dir/.devforge/settings.json"; return 0; }
    [[ "$dir" == "/" ]] && return 1
    dir="$(dirname "$dir")"
  done
}
DEVFORGE_SETTINGS="$(find_devforge_settings || true)"
if [[ -n "$DEVFORGE_SETTINGS" ]] && ! jq empty "$DEVFORGE_SETTINGS" 2>/dev/null; then
  echo "ERROR: not valid JSON: $DEVFORGE_SETTINGS" >&2; exit 1
fi
ENV_FROM="flag"
if [[ -z "$ENV" && -n "$DEVFORGE_SETTINGS" ]]; then
  ENV="$(jq -r '.active_environment // empty' "$DEVFORGE_SETTINGS")"; ENV_FROM="active_environment"
fi
[[ -n "$ENV" ]] || { echo "ERROR: no environment given and no active_environment in .devforge/settings.json. Ask the user which environment to use." >&2; exit 2; }
```

Then, when `$DEVFORGE_SETTINGS` is set: build the block with
`(.infrastructure[$s][$e] // null) as $b | if $b == null then empty else ({subscriptionId: .infrastructure.azure[$e].readonly.subscription_id} | with_entries(select(.value != null and .value != ""))) + ($b | with_entries(select(.value != ""))) end`,
check `REQUIRED_FIELDS` are non-empty and that no key matches `password` (case-insensitive). Pass → emit and `exit 0`. Fail or absent → one stderr line `WARN: .devforge/settings.json has no usable infrastructure.<skill>.<env> (missing: <fields>); falling back to .claude/<skill>.json` and continue to the legacy logic with the same `$ENV`.

- [ ] **Step 1: Write failing tests** — a loop over the nine skills with a table of each one's required fields (from its `REQUIRED_FIELDS`). Fixture: `init.sh`, then `jq` sets `active_environment: "staging"`, `infrastructure.azure.{qa,staging}.readonly.subscription_id` to `"sub-qa"`/`"sub-staging"`, and the skill's `qa` and `staging` blocks with every required field `"x"`. Cases per skill:
  - `active_env`: no `--env` → exit 0; `.env == "staging"`, `.envFrom == "active_environment"`, `.subscriptionId == "sub-staging"`, `.source` ends with `.devforge/settings.json`.
  - `flag_overrides`: `--env qa` → `.env == "qa"`, `.envFrom == "flag"`, `.subscriptionId == "sub-qa"`.
  - `block_overrides_sub`: skill `qa` block sets `subscriptionId: "own"` → `.subscriptionId == "own"`.
  - `child_dir`: run from `ws/child/` → same as `active_env`.
  - `fallback_legacy`: delete the skill block; write `$HOME/.claude/<skill>.json` with a valid `staging` block whose `resourceGroup` (or first required field) is `"legacy"` → exit 0, that field is `"legacy"`, stderr contains `WARN`.
  - `untouched_template`: fresh `init.sh`, no legacy file → exit non-zero.
  - `password_rejected`: skill block has `"password": "p"`, no legacy → exit non-zero.
  - `invalid_json`: settings file `{` plus a valid legacy file → exit non-zero, stderr `not valid JSON`.
  - `no_settings_no_env`: no settings, no `--env` → exit non-zero.
  - Redis only: `.port == 6380` via settings.
- [ ] **Step 2:** Run → FAIL.
- [ ] **Step 3:** Paste the shared block into each of the nine resolvers; update each header comment's resolution order to list `.devforge/settings.json` first.
- [ ] **Step 4:** Run → PASS.
- [ ] **Step 5:** In each of those nine SKILL.md files (chrome's env step only; its portal changes are Task 5), replace the "determine the environment / ask if unspecified" step with: pass `--env` only when the user named one; otherwise run without it. Before any query, tell the user `Using <env> (<envFrom>, from <source>)`. Discovery-flow "offer to save" targets `.devforge/settings.json` → `infrastructure.<skill>.<env>` when that file exists, else the old path. Remove "exactly two environments" wording.
- [ ] **Step 6:** `tests/skills.test.sh` → PASS.
- [ ] **Step 7: Commit** `feat: resolve skill config from .devforge/settings.json first`.

---

### Task 4: `azure-sql-database` resolver and connection order

**Files:**
- Modify: `skills/azure-sql-database/scripts/resolve_config.sh`
- Modify: `skills/azure-sql-database/SKILL.md`, `skills/azure-sql-database/references/*.md` where they describe connecting
- Modify: `tests/settings.test.sh`

**Interfaces:**
- Consumes: Task 3's shared block and output contract.
- Produces: settings-path output adds `sqlDatabaseName` (from `infrastructure.database.<env>.database_name` unless the skill block sets it), `sqlcmdContext` (`sqlcmd.readonly_context`), `usqlConnection` (`usql.readonly_connection`); empty values dropped. Block is built when either `infrastructure.azure-sql-database.<env>` or `infrastructure.database.<env>` exists. Valid when `subscriptionId` is non-empty and (`sqlcmdContext` or `usqlConnection` or (`resourceGroup` and `sqlServerName`)). The legacy path keeps `REQUIRED_FIELDS` as today.

- [ ] **Step 1: Write failing tests:**
  - `sql_database_block_only`: no skill block; `database.qa = {database_name:"db", sqlcmd:{readonly_context:"ro"}}`, azure qa sub set → exit 0, `.sqlcmdContext == "ro"`, `.sqlDatabaseName == "db"`, no `resourceGroup` key.
  - `sql_usql_only`: only `usql.readonly_connection: "u"` → `.usqlConnection == "u"`.
  - `sql_control_plane_only`: skill block `{resourceGroup, sqlServerName}`, no database block → exit 0.
  - `sql_nothing_usable`: database block with all `""` and no legacy → exit non-zero.
  - `sql_writable_ignored`: `writable_context: "rw"` set → output has no `"rw"` anywhere.
  - Plus Task 3's `active_env`, `flag_overrides`, `password_rejected` cases for this skill.
- [ ] **Step 2:** Run → FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run → PASS.
- [ ] **Step 5:** SKILL.md: same env-step change as Task 3 Step 5. Connection order for data-plane queries: `sqlcmdContext` with `sqlcmd` → else `usql "$usqlConnection"` → else today's `sqlServerName` + `sqlUsername` + `SQLCMDPASSWORD` flow. Look up (with `sqlcmd --help` / go-sqlcmd docs) how to run one query against a named context; if the only way is `sqlcmd config use-context`, record the current context (`sqlcmd config current-context`) first and restore it after. Control-plane `az sql` steps need `resourceGroup` + `sqlServerName`; when missing, run discovery for just those two. Read-only rules unchanged.
- [ ] **Step 6: Commit** `feat: azure-sql-database reads database contexts from settings`.

---

### Task 5: `chrome-devtools-frontend` portals and feature flag

**Files:**
- Modify: `skills/chrome-devtools-frontend/SKILL.md`
- Modify: `skills/chrome-devtools-frontend/references/investigation-playbook.md` (only if it restates the never-submit rule)

**Interfaces:**
- Consumes: settings discovery (same walk-up). Do not call `../devforge-env/scripts/env.sh`; skills stay self-contained, so read the discovered file with a `jq` one-liner.

No script changes, so no new tests; `tests/skills.test.sh` must still pass.

- [ ] **Step 1:** Add a "Workspace settings" section before Setup:
  - If `features.chrome_devtools_mcp` is `false`, skip the browser and ask the user to paste console/network output.
  - Environment: user-named, else `active_environment`; announce it. Does not need the resolver.
  - Portal: the one the user names (`backend`, `cobra`, `field`, `admin`), else ask. URL = `portals.<p>.environments[<env>]`; "local" → `local_url`.
  - Login: when needed and `login_path` + `credentials` exist, open `<url><login_path>`, fill, submit. Credential choice: user-named `tenant` → that entry; one entry → it; else ask. Never echo password or PIN.
- [ ] **Step 2:** Edit the hard rule and the frontmatter `description` "NEVER submits forms" to except portal login with stored credentials.
- [ ] **Step 3:** State that the resolver / `infrastructure.chrome-devtools-frontend` block is needed only for App Service hostname and CORS checks; a missing block does not block the portal flow.
- [ ] **Step 4:** `tests/skills.test.sh` → PASS.
- [ ] **Step 5: Commit** `feat: chrome-devtools-frontend opens and logs into portals from settings`.

---

### Task 6: Jira credentials from settings

**Files:**
- Modify: `skills/jira-issue-to-markdown/SKILL.md` (step 1 rung 3, step 3 item 2)

- [ ] **Step 1:** Rung 3 becomes: find `.devforge/settings.json` (walk up); if `.integrations.jira.enabled == true` and `base_url` non-empty, read `email`, `api_token`, `base_url` from there; else `~/.agents/jira-credentials.json` as today. Show both as a single bash snippet that sets `JIRA_EMAIL`/`JIRA_TOKEN`/`JIRA_BASE`, and have step 3's download reuse those variables instead of re-reading the file.
- [ ] **Step 2:** `tests/skills.test.sh` → PASS.
- [ ] **Step 3: Commit** `feat: jira-issue-to-markdown reads credentials from devforge settings`.

---

### Task 7: README

**Files:**
- Modify: `README.md` — build on the user's uncommitted edits; commit them together only after showing the user the diff.

- [ ] **Step 1:** Add a "Workspace settings" section: run `devforge-init` (`/devforge:devforge-init` on Claude Code), edit `.devforge/settings.json`, switch with `devforge-env use <env>`; skills fall back to `.claude/<skill>.json`; the file is gitignored because it holds credentials. List the new skills where the README lists skills.
- [ ] **Step 2:** All tests: `tests/manifests.test.sh && tests/skills.test.sh && tests/settings.test.sh && tests/bump-version.test.sh && node tests/opencode.test.mjs` → PASS.
- [ ] **Step 3: Commit** `docs: document workspace settings`.
