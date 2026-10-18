#!/usr/bin/env bash
# Validates the .devforge/settings.json tooling:
#  - the devforge-init template and init.sh
#  - devforge-env's env.sh
#  - every skill's resolve_config.sh reading the settings file first
# Every case runs in a fresh temp workspace whose path contains a space, with
# HOME pointed at a temp dir so real user config never leaks in.
set -uo pipefail

cd "$(dirname "$0")/.."
ROOT="$PWD"
TEMPLATE="$ROOT/skills/devforge-init/assets/settings.template.json"
INIT="$ROOT/skills/devforge-init/scripts/init.sh"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

FAILED=0
fail() { echo "FAIL: $*" >&2; FAILED=1; }
pass() { echo "ok: $*"; }
check() { local name="$1"; shift; if "$@"; then pass "$name"; else fail "$name"; fi; }

N=0
# new_ws: fresh workspace in $WS (cwd is NOT changed) and a fresh $HOME.
new_ws() {
  N=$((N + 1))
  WS="$TMP/ws $N"
  export HOME="$TMP/home $N"
  mkdir -p "$WS" "$HOME"
}

SKILLS=(app-insights-kql azure-cache-redis azure-cosmos-db azure-monitor azure-postgresql
        azure-signalr azure-sql-database chrome-devtools-frontend log-analytics-workspace
        storage-app-service-logs)

# ---- template ----------------------------------------------------------------

t_template_valid() {
  jq empty "$TEMPLATE" 2>/dev/null || return 1
  local s
  for s in "${SKILLS[@]}" database azure; do
    jq -e --arg s "$s" '.infrastructure[$s] | has("qa") and has("production")' "$TEMPLATE" >/dev/null || return 1
  done
  jq -e '[.infrastructure | .. | strings] | all(. == "")' "$TEMPLATE" >/dev/null || return 1
  jq -e '.version == "1.0.0" and .active_environment == "qa"
         and .features.chrome_devtools_mcp == true and .integrations.jira.enabled == false
         and (.portals | keys == ["admin","backend","cobra","field"])' "$TEMPLATE" >/dev/null
}
check template_valid t_template_valid

# ---- init.sh -----------------------------------------------------------------

SUCCESS_MSG='✅ devforge workspace initialized successfully! You can now configure your environments, database, Azure, and portals in .devforge/settings.json'
ALREADY_MSG='Workspace already initialized. Run /devforge:devforge-env to check status or edit .devforge/settings.json directly.'

t_init_monorepo() {
  new_ws; mkdir "$WS/.git"
  local out; out="$(cd "$WS" && bash "$INIT")" || return 1
  [[ "$out" == "$SUCCESS_MSG" ]] || return 1
  local f="$WS/.devforge/settings.json"
  jq -e '.workspace_type == "monorepo" and .active_environment == "qa"' "$f" >/dev/null || return 1
  cmp -s "$f" <(jq --indent 2 . "$f")
}
check init_monorepo t_init_monorepo

t_init_polyrepo() {
  new_ws
  (cd "$WS" && bash "$INIT" >/dev/null) || return 1
  jq -e '.workspace_type == "polyrepo"' "$WS/.devforge/settings.json" >/dev/null
}
check init_polyrepo t_init_polyrepo

t_init_already() {
  new_ws
  (cd "$WS" && bash "$INIT" >/dev/null) || return 1
  cp "$WS/.devforge/settings.json" "$TMP/before.json"
  local out; out="$(cd "$WS" && bash "$INIT")" || return 1
  [[ "$out" == "$ALREADY_MSG" ]] && cmp -s "$WS/.devforge/settings.json" "$TMP/before.json"
}
check init_already t_init_already

t_gitignore_created() {
  new_ws
  (cd "$WS" && bash "$INIT" >/dev/null) || return 1
  [[ "$(tail -3 "$WS/.gitignore")" == $'# devforge plugin config\n.devforge\n.devforge/' ]]
}
check gitignore_created t_gitignore_created

t_gitignore_idempotent() {
  new_ws
  (cd "$WS" && bash "$INIT" >/dev/null) || return 1
  rm -rf "$WS/.devforge"
  (cd "$WS" && bash "$INIT" >/dev/null) || return 1
  [[ "$(grep -cxF '# devforge plugin config' "$WS/.gitignore")" == 1 ]] &&
  [[ "$(grep -cxF '.devforge' "$WS/.gitignore")" == 1 ]] &&
  [[ "$(grep -cxF '.devforge/' "$WS/.gitignore")" == 1 ]]
}
check gitignore_idempotent t_gitignore_idempotent

t_gitignore_partial() {
  new_ws
  printf 'node_modules/\n.devforge/\n' > "$WS/.gitignore"
  (cd "$WS" && bash "$INIT" >/dev/null) || return 1
  [[ "$(grep -cxF '.devforge' "$WS/.gitignore")" == 1 ]] &&
  [[ "$(grep -cxF '.devforge/' "$WS/.gitignore")" == 1 ]]
}
check gitignore_partial t_gitignore_partial

t_gitignore_no_trailing_newline() {
  new_ws
  printf 'node_modules/' > "$WS/.gitignore"
  (cd "$WS" && bash "$INIT" >/dev/null) || return 1
  [[ "$(head -1 "$WS/.gitignore")" == "node_modules/" ]] && grep -qxF '.devforge' "$WS/.gitignore"
}
check gitignore_no_trailing_newline t_gitignore_no_trailing_newline

# ---- env.sh ------------------------------------------------------------------

ENVSH="$ROOT/skills/devforge-env/scripts/env.sh"

# init_ws: new workspace with a freshly initialized settings file in $F.
init_ws() { new_ws; (cd "$WS" && bash "$INIT" >/dev/null); F="$WS/.devforge/settings.json"; }

t_status_reports() {
  init_ws
  local out; out="$(cd "$WS" && bash "$ENVSH" status)" || return 1
  [[ "$out" == "Active environment: qa"$'\n'"Settings: $F" ]]
}
check status_reports t_status_reports

t_status_from_child() {
  init_ws; mkdir -p "$WS/child"
  local out; out="$(cd "$WS/child" && bash "$ENVSH" status)" || return 1
  [[ "$out" == "Active environment: qa"$'\n'"Settings: $F" ]]
}
check status_from_child t_status_from_child

t_status_no_settings() {
  new_ws
  local err; err="$(cd "$WS" && bash "$ENVSH" status 2>&1 >/dev/null)" && return 1
  [[ "$err" == *devforge-init* ]]
}
check status_no_settings t_status_no_settings

t_status_invalid_json() {
  new_ws; mkdir -p "$WS/.devforge"; echo '{' > "$WS/.devforge/settings.json"
  local err; err="$(cd "$WS" && bash "$ENVSH" status 2>&1 >/dev/null)" && return 1
  [[ "$err" == *"not valid JSON"* ]]
}
check status_invalid_json t_status_invalid_json

t_use_valid() {
  init_ws
  local out; out="$(cd "$WS" && bash "$ENVSH" use production)" || return 1
  [[ "$out" == "Active environment: production" ]] &&
  jq -e '.active_environment == "production"' "$F" >/dev/null
}
check use_valid t_use_valid

t_use_portal_only_env() {
  init_ws
  jq '.portals.cobra.environments.staging = "https://cobra-staging.example.com"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
  (cd "$WS" && bash "$ENVSH" use staging >/dev/null) || return 1
  jq -e '.active_environment == "staging"' "$F" >/dev/null
}
check use_portal_only_env t_use_portal_only_env

t_use_invalid() {
  init_ws; cp "$F" "$TMP/before.json"
  local err; err="$(cd "$WS" && bash "$ENVSH" use nope 2>&1 >/dev/null)" && return 1
  [[ "$err" == "Unknown environment 'nope'. Available: production, qa" ]] && cmp -s "$F" "$TMP/before.json"
}
check use_invalid t_use_invalid

t_use_preserves_rest() {
  init_ws; cp "$F" "$TMP/before.json"
  (cd "$WS" && bash "$ENVSH" use production >/dev/null) || return 1
  cmp -s <(jq 'del(.active_environment)' "$TMP/before.json") <(jq 'del(.active_environment)' "$F") &&
  cmp -s "$F" <(jq --indent 2 . "$F")
}
check use_preserves_rest t_use_preserves_rest

exit "$FAILED"
