# DevForge

Skills for coding-agent CLIs. Install once per CLI; the skills work the same on each.

## Skills

| Skill | What it does |
|---|---|
| `jira-issue-to-markdown` | Turns a Jira issue (Bug, Story, Task, Spike, Epic) into a developer-ready markdown spec, filling in acceptance criteria, edge cases, security and performance flags, dependencies, and definition of done — and marking clearly what it inferred. |
| `devforge-init` | Creates `.devforge/settings.json` for the workspace (active environment, Jira, database, Azure, per-skill resources, portals) and gitignores it. |
| `devforge-env` | Shows or switches the active environment (`status`, `use <env>`) and documents `jq` lookups for the active environment's config. |
| `app-insights-kql` | Read-only Application Insights KQL queries for exceptions, failed requests, slow dependencies and traces. |
| `azure-monitor` | Read-only activity log, platform metrics, alerts, diagnostic settings and resource health. |
| `log-analytics-workspace` | Read-only KQL queries against a Log Analytics workspace. |
| `storage-app-service-logs` | Read-only access to App Service log files in blob storage. |
| `azure-sql-database` | Read-only Azure SQL investigation: `az sql` plus SELECT-only T-SQL over sqlcmd contexts, usql, or a direct login. |
| `azure-postgresql` | Read-only Azure Database for PostgreSQL investigation. |
| `azure-cosmos-db` | Read-only Cosmos DB investigation: RU throttling, hot partitions, slow queries. |
| `azure-cache-redis` | Read-only Azure Cache for Redis investigation. |
| `azure-signalr` | Read-only Azure SignalR Service investigation. |
| `chrome-devtools-frontend` | Live browser-side debugging through Chrome DevTools; opens and logs into portals from the workspace settings. |

## Install

### Claude Code

```text
/plugin marketplace add ntxinh/DevForge
/plugin install devforge@devforge-marketplace
```

To enable automatic updates, run `/plugin`, open the **Marketplaces** tab, select `devforge-marketplace`, and toggle **Auto-update** on.

### Antigravity

```bash
agy plugin install https://github.com/ntxinh/DevForge
```

Reinstall with the same command to update.

### Codex

Clone the repository, then add it as a local marketplace and install:

```bash
codex plugin marketplace add /path/to/DevForge
codex plugin add devforge@devforge-marketplace
```

DevForge is not listed in the Codex plugin marketplace.

### Devin CLI

```bash
devin plugins install ntxinh/DevForge
devin plugins update devforge
```

### OpenCode

OpenCode V2 (2.0.4 or later), in your config:

```json
{
  "plugins": ["devforge@git+https://github.com/ntxinh/DevForge.git"]
}
```

V1 uses the `"plugin"` key instead. Details: [.opencode/INSTALL.md](.opencode/INSTALL.md).

### Pi

```bash
pi install git:github.com/ntxinh/DevForge
```

**Untested.** Pi support is the declarative `pi.skills` entry in
`package.json`; nobody has run it yet. Reports welcome.

### Oh My Pi

```bash
omp plugin marketplace add ntxinh/DevForge
omp plugin install devforge@devforge-marketplace
```

To enable automatic updates on startup:

```bash
omp config set marketplace.autoUpdate auto
```

omp reads `.claude-plugin/marketplace.json` as its catalog and discovers
`skills/` by convention. For a local checkout: `omp plugin link <path>`.

### Cursor

Clone the repository and add it as a local plugin; `.cursor-plugin/plugin.json`
points Cursor at `./skills/`. DevForge is not listed in the Cursor plugin
marketplace.

**Untested.** No `cursor` binary on the development machine; reports welcome.

## Workspace settings

Skills that query Azure, a database, logs, a portal or Jira read one file per
workspace: `.devforge/settings.json`.

1. Run the `devforge-init` skill in the workspace root (`/devforge:devforge-init`
   on Claude Code). It writes the file from a template, sets `workspace_type`
   (`monorepo` when the folder has a `.git` directory, `polyrepo` otherwise) and
   adds `.devforge` to `.gitignore`: the file holds credentials.
2. Fill in `infrastructure.azure.<env>.readonly` (subscription), each skill's
   `infrastructure.<skill>.<env>` block, and `database`, `integrations.jira` and
   `portals` as needed. Any environment name works.
3. Switch environments with `devforge-env use <env>`; `devforge-env status` shows
   the current one.

Skills use `active_environment` unless you name an environment, and always say
which one they picked. The file is found by walking up from the current
directory, so in a polyrepo the file in the parent folder covers every repo.
An empty or missing skill block falls back to the older
`.claude/<skill>.json` / `~/.claude/<skill>.json` config.

## Using the Jira skill

Ask your agent to convert a ticket:

> Turn ABC-123 into a markdown spec.

The skill fetches the issue by whatever means your CLI has — an Atlassian MCP
server, the `acli` CLI, the Jira REST API with stored credentials, or by asking
you to paste it. For the REST path it uses `integrations.jira` in
`.devforge/settings.json` when `enabled` is `true`; otherwise create
`~/.agents/jira-credentials.json`:

```json
{
  "email": "you@example.com",
  "api_token": "…",
  "base_url": "https://your-site.atlassian.net"
}
```

Generate the API token at <https://id.atlassian.com/manage-profile/security/api-tokens>.

Output lands in `docs/jira/` in the current project by default.

## Development

```bash
tests/manifests.test.sh      # manifests parse, required fields, version parity
tests/skills.test.sh         # skill frontmatter, no host-specific tools, links resolve
tests/settings.test.sh       # devforge-init, devforge-env, resolvers read settings first
tests/bump-version.test.sh   # version script moves every mapped field
node tests/opencode.test.mjs # OpenCode plugin registers skills on V1 and V2
```

`jq` is required for the shell tests. Release with:

```bash
scripts/bump-version.sh patch
```

which rewrites every version field listed in `.version-bump.json`.

## License

MIT © ntxinh
