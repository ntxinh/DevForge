---
name: devforge-init
description: Bootstrap DevForge workspace settings — creates .devforge/settings.json (active environment, Jira, database, Azure, per-skill resources, portals) and gitignores it. Use when the user asks to "init devforge", "set up devforge", "create devforge settings", or runs /devforge:devforge-init. Not for initializing a project, repo, or CLAUDE.md/AGENTS.md in general.
---

# DevForge Workspace Init

Creates `.devforge/settings.json` in the current directory: the one file every DevForge skill reads for the active environment, Jira credentials, database and Azure details, per-skill resource names, and portal URLs/logins.

## Steps

1. Make sure you are in the workspace root (the folder the user wants the settings to live in). In a polyrepo, that's the parent folder holding the repos.
2. Run the bundled script from there:

   ```bash
   bash <this-skill-dir>/scripts/init.sh
   ```

   It does everything and is safe to re-run:
   - If `.devforge/settings.json` already exists, it says so and changes nothing.
   - Otherwise it sets `workspace_type` to `monorepo` when the current directory has a `.git` directory and `polyrepo` when it doesn't, copies `assets/settings.template.json` to `.devforge/settings.json` (2-space JSON, `active_environment` = `qa`), and adds `.devforge` / `.devforge/` to `.gitignore` under `# devforge plugin config`, creating `.gitignore` if needed.
3. Relay the script's output to the user verbatim.
4. On a fresh init, tell the user what to fill in next:
   - `infrastructure.azure.<env>.readonly` — subscription name and ID (every skill inherits this `subscriptionId` unless its own block sets one).
   - `infrastructure.<skill-name>.<env>` — that skill's resource names. Blocks left empty are skipped, and the skill falls back to its old `.claude/<skill-name>.json` config.
   - `infrastructure.database.<env>`, `integrations.jira`, and `portals` as needed.
   - Switch environments with the `devforge-env` skill (`use <env>`).

The file holds credentials (portal logins, Jira token). It is gitignored for that reason; never commit it or print its secrets.
