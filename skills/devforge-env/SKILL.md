---
name: devforge-env
description: Show or switch the active DevForge environment (qa, production, …) stored in .devforge/settings.json, and look up the active environment's database, Azure, per-skill or portal config. Use when the user runs /devforge:devforge-env, asks "which environment am I on", "switch to production", "use qa", "devforge env status", or needs the current environment's settings.
---

# DevForge Environment

Every DevForge skill that queries Azure, a database, logs or a portal uses `active_environment` from `.devforge/settings.json` when the user doesn't name an environment. This skill shows and changes it.

The settings file is the first `.devforge/settings.json` found walking up from the current directory. If there is none, point the user to the `devforge-init` skill.

## Commands

Run the bundled script and relay its output verbatim:

```bash
bash <this-skill-dir>/scripts/env.sh status        # active environment + settings file path
bash <this-skill-dir>/scripts/env.sh use <env>     # switch, e.g. use production
```

- `use` only accepts an environment that is defined somewhere: a key under any `infrastructure.*` block (`database`, `azure`, or a skill block) or under any portal's `environments`. An unknown name changes nothing and the script lists the valid ones.
- Switching to `production` affects every skill that runs without an explicit environment. Say so when the user switches to it.

## Active config lookup

Other skills and the user can read the active environment's settings directly. With `S` set to the settings file path:

```bash
# One skill's block for the active environment (e.g. azure-sql-database)
jq --arg s azure-sql-database '.active_environment as $e | .infrastructure[$s][$e]' "$S"

# Database and Azure subscription for the active environment
jq '.active_environment as $e | {database: .infrastructure.database[$e], azure: .infrastructure.azure[$e]}' "$S"

# Every portal's URL for the active environment
jq '.active_environment as $e | .portals | map_values(.environments[$e])' "$S"
```

Never print `credentials`, passwords, PINs or the Jira `api_token` back to the user.
