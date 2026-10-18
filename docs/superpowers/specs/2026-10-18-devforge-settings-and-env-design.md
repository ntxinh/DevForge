# DevForge — Workspace Settings, `devforge-init` and `devforge-env`

**Date:** 2026-10-18
**Status:** Draft, awaiting approval

## Why

DevForge now carries ten investigation skills (Azure, SQL, logs, Chrome DevTools) plus
`jira-issue-to-markdown`. Each one keeps its own config today: `<repo>/.claude/<skill>.json`,
then `~/.claude/<skill>.json`, each with `qa`/`production` blocks, and each one asks the user
which environment to hit on every run. Jira credentials live in a third place,
`~/.agents/jira-credentials.json`.

The goal is one per-workspace file, `.devforge/settings.json`, that holds the active
environment and every skill's resource details, plus two skills to create it and to switch
environments. After `/devforge:devforge-init` and one edit of that file, every skill knows which
environment to use and where its resources are, without asking.

## Goals

- `devforge-init` skill: bootstraps `.devforge/settings.json` and `.gitignore`.
- `devforge-env` skill: `status` and `use <env>`, plus the documented "active config" lookup.
- All ten config-reading skills resolve from `.devforge/settings.json` first, using
  `active_environment` when the user doesn't name one.
- `jira-issue-to-markdown` reads Jira credentials from the settings file first.
- `chrome-devtools-frontend` uses the `portals` block to open the right portal URL and log in.

## Non-goals

- No Node.js runtime code. DevForge is a markdown skill pack that runs on eight CLIs, most of
  which cannot run plugin JavaScript. Everything is SKILL.md instructions plus bash + `jq`.
  The prompt's `getActiveConfig()` becomes a documented `jq` lookup (see `devforge-env`).
- No reader for the `writable` Azure subscription or the `writable` sqlcmd/usql entries. They
  go in the template; every current skill is read-only.
- No automatic migration of existing `.claude/<skill>.json` files into the settings file.
- No secret encryption. The file is gitignored; that is the protection.

## Anti-goals (would be a failure even if it works)

- A skill silently querying production because `active_environment` was left on it. Every
  skill must say which environment it resolved and where from before running anything.
- Breaking a repo that never ran `/devforge:devforge-init`. The legacy `.claude/<skill>.json` path must
  keep working exactly as today.
- Settings (which hold portal passwords and a Jira token) getting committed.

## Constraints

- Must work on all eight hosts. `tests/skills.test.sh` bans host-specific tool names; new and
  edited skills must pass it.
- `jq` is already required by every resolver; no new dependencies.
- Each skill directory stays self-contained (scripts are invoked as `scripts/…` relative to the
  skill), so shared logic is duplicated per resolver rather than imported across skills.

## The settings file

### Location and discovery

`.devforge/settings.json` in the workspace root. Readers find it by walking up from the
current directory to `/`; the first one found wins. This covers polyrepo workspaces, where
the user runs a skill inside a child repo and the file sits in the parent folder.

### Schema

Top-level shape (from the user's spec; the sample at the repo root's untracked
`.devforge/settings.json` is the reference):

```jsonc
{
  "version": "1.0.0",
  "workspace_type": "monorepo" | "polyrepo",
  "active_environment": "qa",
  "features": { "chrome_devtools_mcp": true },
  "integrations": {
    "jira": { "enabled": false, "base_url": "", "email": "", "api_token": "" }
  },
  "infrastructure": {
    "database": {
      "<env>": {
        "database_name": "",
        "sqlcmd": { "readonly_context": "", "writable_context": "" },
        "usql":   { "readonly_connection": "", "writable_connection": "" }
      }
    },
    "azure": {
      "<env>": {
        "readonly": { "subscription_name": "", "subscription_id": "" },
        "writable": { "subscription_name": "", "subscription_id": "" }
      }
    },
    "<skill-name>": { "<env>": { /* that skill's existing config fields */ } }
  },
  "portals": {
    "<backend|cobra|field|admin>": {
      "repo": "", "local_url": "", "command_run": "", "login_path": "",
      "environments": { "<env>": "<url>" },
      "credentials": [ { "tenant": "", "email": "", "password": "" } ]
    }
  }
}
```

**Per-skill blocks (decided in conversation):** `infrastructure.<skill-name>.<env>` uses the
exact field names each skill's `assets/config.example.json` uses today (`resourceGroup`,
`cacheName`, `appInsightsName`, …). One block per skill:
`app-insights-kql`, `azure-cache-redis`, `azure-cosmos-db`, `azure-monitor`, `azure-postgresql`,
`azure-signalr`, `azure-sql-database`, `chrome-devtools-frontend`, `log-analytics-workspace`,
`storage-app-service-logs`.

**Subscription inheritance (Claude's call):** a skill block may omit `subscriptionId`; the
resolver fills it from `infrastructure.azure.<env>.readonly.subscription_id`. A block that sets
`subscriptionId` overrides it. Readonly, because every skill is read-only.

**Credentials shape:** each portal's `credentials` is an array; entries carry `tenant`
(optional) plus either `email`/`password` or `username`/`pin`, as in the sample.

**Environment names:** any key the user defines is valid, not just `qa`/`production`.

### Template

`skills/devforge-init/assets/settings.template.json`: the sample file, plus one placeholder block per
skill under `infrastructure` for `qa` and `production` (fields from each skill's
`config.example.json`, minus `subscriptionId`). Pretty-printed, 2-space indent. **Per-skill placeholder values are empty
strings (Claude's call)** so an untouched block fails validation and falls through to the
legacy file (see resolver step 3) instead of pointing a skill at made-up resources. Top-level
sample values (portal URLs, etc.) may stay as obvious `example.com` placeholders.

## `devforge-init`

Skill directory `skills/devforge-init/` (decided by the user: the `devforge-` prefix avoids clashing with the
built-in `/init` on Codex, OpenCode and others; Claude Code shows it as `/devforge:devforge-init`). Steps the agent follows:

1. If `.devforge/settings.json` exists in the current directory, print exactly
   `Workspace already initialized. Run /devforge:devforge-env to check status or edit .devforge/settings.json directly.`
   and stop.
2. Workspace type (decided by the user): `monorepo` if the current directory contains a `.git`
   directory, `polyrepo` if it doesn't. No prompt.
3. Create `.devforge/`, copy the template to `.devforge/settings.json`, set `workspace_type`
   with `jq` (2-space output). `active_environment` stays `"qa"`.
4. `.gitignore` in the current directory: create it if absent. If neither `.devforge` nor
   `.devforge/` is already a line in it, append:
   ```
   # devforge plugin config
   .devforge
   .devforge/
   ```
   (Both lines as the spec asks. If only one is present, append the missing one.)
5. Print `✅ devforge workspace initialized successfully! You can now configure your environments, database, Azure, and portals in .devforge/settings.json`.

## `devforge-env`

Skill directory `skills/devforge-env/` (Claude Code: `/devforge:devforge-env`).

- **`status`**: print `active_environment` from the discovered settings file and the file's path.
  No file: say so and point to `/devforge:devforge-init`.
- **`use <name>`**: valid when `<name>` is a key under any `infrastructure.*` block or any
  `portals.*.environments` (Claude's call: "any", not "all", so a half-configured environment
  can still be selected). Invalid: list the valid names, change nothing. Valid: rewrite
  `active_environment` with `jq` to a temp file and move it over, keeping 2-space indent.
- **Active config lookup** (replaces `getActiveConfig()`): documented `jq` snippets other skills
  and users copy, e.g.
  ```bash
  jq --arg s azure-sql-database '.active_environment as $e | .infrastructure[$s][$e]' .devforge/settings.json
  jq '.active_environment as $e | .portals | map_values(.environments[$e])' .devforge/settings.json
  ```

## Resolver changes (all ten `scripts/resolve_config.sh`)

Each resolver gains the same block, duplicated:

1. Find `.devforge/settings.json` (walk up to `/`).
2. **Environment:** `--env` if given (now optional). Otherwise `active_environment` from the
   settings file. Neither: exit 1 with "ask the user which environment" (today's behaviour).
   Drop the hard `qa|production` check.
3. **Settings first:** if the settings file has `infrastructure.<skill>.<env>`, build the block as
   `{subscriptionId: azure[env].readonly.subscription_id} + infrastructure[skill][env]`, run the
   skill's existing required-field and password checks on it, print it with
   `env` and `source` (`.devforge/settings.json` path, and whether env came from `--env` or
   `active_environment`), exit 0. **If the block is missing, or fails the required-field or
   password check (e.g. untouched empty placeholders), print a one-line warning to stderr naming
   the missing fields and continue to step 4 (Claude's call)**, so `/devforge:devforge-init` never hides a
   working legacy config.
4. **Otherwise** fall through to the existing `.claude/<skill>.json` → `~/.claude/<skill>.json`
   logic unchanged, using the environment from step 2.

**`azure-sql-database` extra:** also merge from `infrastructure.database.<env>`:
`sqlDatabaseName` ← `database_name` (unless the skill block sets it), `sqlcmdContext` ←
`sqlcmd.readonly_context`, `usqlConnection` ← `usql.readonly_connection`.
**The `database` block alone is enough to resolve (Claude's call):** the resolver builds the
block from `database` + `azure` even when `infrastructure.azure-sql-database.<env>` is absent.
Required fields for this skill become: `subscriptionId`, plus either `sqlcmdContext` /
`usqlConnection` (data plane) or `resourceGroup` + `sqlServerName` (control plane). The SKILL.md
says control-plane `az sql` steps need `resourceGroup` + `sqlServerName` and, when they're
missing, use the discovery flow for just those two.

## SKILL.md changes

**The ten config-reading skills.** Replace "determine the environment / ask if unspecified" with:
pass `--env` only when the user named one; otherwise run the resolver without it. Before any
query, tell the user the resolved environment and its source (e.g. "Using **production** from
`.devforge/settings.json` active_environment"). Discovery-flow "offer to save" targets
`.devforge/settings.json` → `infrastructure.<skill>.<env>` when that file exists, otherwise the
old location.

**`azure-sql-database` connection (from the user's spec):** data-plane queries use the
`sqlcmdContext` (readonly) when `sqlcmd` is installed and the context is set; fall back to
`usql <usqlConnection>` when sqlcmd is missing or no context is configured; fall back to today's
`sqlServerName` + `sqlUsername` + `SQLCMDPASSWORD` flow when neither is configured. Read-only
rules unchanged. The builder must check the exact go-sqlcmd way to run a query against a named
context and must leave the user's current sqlcmd context as it found it.

**`chrome-devtools-frontend` (decided by the user):**
- If `features.chrome_devtools_mcp` is `false`, don't use the browser; ask the user to paste
  console/network output.
- **The portal flow does not depend on the resolver (Claude's call).** The skill takes the
  environment from the user or, failing that, `active_environment` read directly with `jq`,
  and announces it. The resolver (and its `infrastructure.chrome-devtools-frontend` block) is
  only needed for the App Service hostname / CORS checks; a missing block doesn't block
  opening or logging into a portal.
- Pick the portal the user names (`backend`, `cobra`, `field`, `admin`); ask if unclear.
- URL: `portals.<p>.environments[<env>]`; if the user says "local", `local_url`.
- If the page needs login and the portal has `login_path` + `credentials`: go to
  `<url><login_path>`, fill the credentials, submit. Pick the entry whose `tenant` the user named;
  one entry → use it; several and none named → ask. **Logging in is the one form submit this
  skill may make without asking**; update its "never submit forms" rule to say so. Never print
  the password or PIN in output.

**`jira-issue-to-markdown`:** in step 1 rung 3 and the step 3 attachment download, read
credentials from the discovered settings file's `integrations.jira` when `enabled` is `true` and
`base_url` is set; otherwise `~/.agents/jira-credentials.json` as today.

## Tests

- `tests/skills.test.sh` already checks frontmatter and that referenced `assets/`/`references/`
  paths exist; the two new skills must pass it.
- Add: template is valid JSON (`jq empty`).
- Add `tests/resolve-config.test.sh` (wired into CI): for each resolver, in a temp dir with a
  fixture `.devforge/settings.json`, check (a) no `--env` → uses `active_environment`,
  (b) `--env` overrides it, (c) `subscriptionId` inherited from `azure.<env>.readonly`,
  (d) no skill block → falls back to a fixture `.claude/<skill>.json`, (e) nothing found → exit 1,
  (f) found from a child directory (polyrepo walk-up). Set `HOME` to the temp dir so real
  user config never leaks in.

## Left to the builder

- Exact wording in SKILL.md files beyond the strings quoted above.
- Placeholder values in the template.
- README: add a short "Workspace settings" section. The README has uncommitted edits by the
  user; build on them, don't overwrite.
- Whether to bump the plugin version (`scripts/bump-version.sh`).
- Do not commit the repo's own `.devforge/` sample.
