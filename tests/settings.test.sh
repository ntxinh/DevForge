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

t_use_keeps_file_mode() {
  init_ws
  (umask 077; cp "$F" "$TMP/private.json"); cat "$TMP/private.json" > "$TMP/x"; mv "$TMP/private.json" "$F"
  local before; before="$(stat -c %a "$F")"
  (cd "$WS" && bash "$ENVSH" use production >/dev/null) || return 1
  [[ "$before" == 600 && "$(stat -c %a "$F")" == 600 ]]
}
check use_keeps_file_mode t_use_keeps_file_mode

# ---- resolve_config.sh: settings first ---------------------------------------

# Required fields per skill (besides subscriptionId), from each REQUIRED_FIELDS.
declare -A REQ=(
  [app-insights-kql]="appInsightsName resourceGroup"
  [azure-cache-redis]="resourceGroup cacheName hostName"
  [azure-cosmos-db]="resourceGroup accountName"
  [azure-monitor]="resourceGroup"
  [azure-postgresql]="resourceGroup postgresServerName"
  [azure-signalr]="resourceGroup serviceName"
  [azure-sql-database]="resourceGroup sqlServerName"
  [chrome-devtools-frontend]="resourceGroup frontendAppServiceName backendAppServiceName"
  [log-analytics-workspace]="resourceGroup logAnalyticsWorkspaceName"
  [storage-app-service-logs]="storageAccountName containerName"
)

# jq_set FILE FILTER [jq args...]: edit a JSON file in place.
jq_set() { local f="$1" q="$2"; shift 2; jq --indent 2 "$@" "$q" "$f" > "$f.tmp" && mv "$f.tmp" "$f"; }

# block_json SKILL VALUE: object with every required field of SKILL set to VALUE.
block_json() {
  local f out='{}'
  for f in ${REQ[$1]}; do out="$(jq -c --arg f "$f" --arg v "$2" '.[$f] = $v' <<<"$out")"; done
  printf '%s' "$out"
}

# resolver_ws SKILL: initialized workspace, active env "staging", azure subs
# sub-qa / sub-staging, and SKILL's qa + staging blocks filled with "x".
resolver_ws() {
  init_ws
  RES="$ROOT/skills/$1/scripts/resolve_config.sh"
  jq_set "$F" '.active_environment = "staging"
    | .infrastructure.azure.qa.readonly.subscription_id = "sub-qa"
    | .infrastructure.azure.staging.readonly.subscription_id = "sub-staging"
    | .infrastructure[$s].qa = $b | .infrastructure[$s].staging = $b' \
    --arg s "$1" --argjson b "$(block_json "$1" x)"
}

# run_res DIR ARGS...: run the resolver from DIR; stdout in $OUT, stderr in $ERR.
run_res() {
  local dir="$1"; shift
  OUT="$(cd "$dir" && bash "$RES" "$@" 2>"$TMP/err")"; local rc=$?
  ERR="$(cat "$TMP/err")"
  return $rc
}

t_active_env() {
  resolver_ws "$1"; run_res "$WS" || return 1
  jq -e --arg src "$F" '.env == "staging" and .envFrom == "active_environment"
    and .subscriptionId == "sub-staging" and .source == $src' <<<"$OUT" >/dev/null
}
t_flag_overrides() {
  resolver_ws "$1"; run_res "$WS" --env qa || return 1
  jq -e '.env == "qa" and .envFrom == "flag" and .subscriptionId == "sub-qa"' <<<"$OUT" >/dev/null
}
t_block_overrides_sub() {
  resolver_ws "$1"; jq_set "$F" '.infrastructure[$s].qa.subscriptionId = "own"' --arg s "$1"
  run_res "$WS" --env qa || return 1
  jq -e '.subscriptionId == "own"' <<<"$OUT" >/dev/null
}
t_child_dir() {
  resolver_ws "$1"; mkdir -p "$WS/child"; run_res "$WS/child" || return 1
  jq -e '.env == "staging" and .subscriptionId == "sub-staging"' <<<"$OUT" >/dev/null
}
t_fallback_legacy() {
  resolver_ws "$1"; jq_set "$F" 'del(.infrastructure[$s])' --arg s "$1"
  local first="${REQ[$1]%% *}"
  mkdir -p "$HOME/.claude"
  jq -n --argjson b "$(block_json "$1" legacy)" '{staging: ($b + {subscriptionId: "sub-legacy"})}' > "$HOME/.claude/$1.json"
  run_res "$WS" || return 1
  jq -e --arg f "$first" '.[$f] == "legacy" and .env == "staging" and .envFrom == "active_environment"
    and (.source | test("\\.claude/"))' <<<"$OUT" >/dev/null && [[ "$ERR" == *WARN* ]]
}
t_legacy_flag_reports_env() {
  new_ws; RES="$ROOT/skills/$1/scripts/resolve_config.sh"
  mkdir -p "$HOME/.claude"
  jq -n --argjson b "$(block_json "$1" legacy)" '{production: ($b + {subscriptionId: "s"})}' > "$HOME/.claude/$1.json"
  run_res "$WS" --env production || return 1
  jq -e '.env == "production" and .envFrom == "flag" and (.source | test("\\.claude/"))' <<<"$OUT" >/dev/null
}
t_untouched_template() {
  init_ws; RES="$ROOT/skills/$1/scripts/resolve_config.sh"
  ! run_res "$WS"
}
t_password_rejected() {
  resolver_ws "$1"; jq_set "$F" '.infrastructure[$s].staging.password = "p"' --arg s "$1"
  ! run_res "$WS"
}
t_invalid_json() {
  resolver_ws "$1"; echo '{' > "$F"
  mkdir -p "$HOME/.claude"
  jq -n --argjson b "$(block_json "$1" legacy)" '{qa: ($b + {subscriptionId: "s"})}' > "$HOME/.claude/$1.json"
  ! run_res "$WS" --env qa && [[ "$ERR" == *"not valid JSON"* ]]
}
t_no_settings_no_env() {
  new_ws; RES="$ROOT/skills/$1/scripts/resolve_config.sh"
  ! run_res "$WS"
}

for s in "${!REQ[@]}"; do
  for t in active_env flag_overrides block_overrides_sub child_dir fallback_legacy \
           untouched_template password_rejected invalid_json no_settings_no_env legacy_flag_reports_env; do
    check "$s: $t" "t_$t" "$s"
  done
done

t_redis_port_default() {
  resolver_ws azure-cache-redis; run_res "$WS" || return 1
  jq -e '.port == 6380' <<<"$OUT" >/dev/null
}
check "azure-cache-redis: port_default" t_redis_port_default

t_storage_secret_rejected() {
  local k
  for k in sasToken connectionString accountKey; do
    resolver_ws storage-app-service-logs
    jq_set "$F" '.infrastructure["storage-app-service-logs"].staging[$k] = "secret"' --arg k "$k"
    run_res "$WS" && return 1
  done
  return 0
}
check "storage-app-service-logs: secret_rejected" t_storage_secret_rejected

# ---- azure-sql-database: database block + contexts ----------------------------

# sql_ws: initialized workspace, active env qa with azure sub "sub-qa", no skill block.
sql_ws() {
  init_ws
  RES="$ROOT/skills/azure-sql-database/scripts/resolve_config.sh"
  jq_set "$F" '.infrastructure.azure.qa.readonly.subscription_id = "sub-qa"'
}

t_sql_database_block_only() {
  sql_ws
  jq_set "$F" '.infrastructure.database.qa.database_name = "db" | .infrastructure.database.qa.sqlcmd.readonly_context = "ro"'
  run_res "$WS" || return 1
  jq -e '.sqlcmdContext == "ro" and .sqlDatabaseName == "db" and .subscriptionId == "sub-qa"
         and (has("resourceGroup") | not)' <<<"$OUT" >/dev/null
}
check "azure-sql-database: database_block_only" t_sql_database_block_only

t_sql_usql_only() {
  sql_ws
  jq_set "$F" '.infrastructure.database.qa.usql.readonly_connection = "u"'
  run_res "$WS" || return 1
  jq -e '.usqlConnection == "u" and (has("sqlcmdContext") | not)' <<<"$OUT" >/dev/null
}
check "azure-sql-database: usql_only" t_sql_usql_only

t_sql_control_plane_only() {
  sql_ws
  jq_set "$F" '.infrastructure["azure-sql-database"].qa.resourceGroup = "rg" | .infrastructure["azure-sql-database"].qa.sqlServerName = "srv"'
  run_res "$WS" || return 1
  jq -e '.resourceGroup == "rg" and .sqlServerName == "srv"' <<<"$OUT" >/dev/null
}
check "azure-sql-database: control_plane_only" t_sql_control_plane_only

t_sql_skill_db_name_wins() {
  sql_ws
  jq_set "$F" '.infrastructure.database.qa.database_name = "db" | .infrastructure.database.qa.sqlcmd.readonly_context = "ro"
               | .infrastructure["azure-sql-database"].qa.sqlDatabaseName = "own-db"'
  run_res "$WS" || return 1
  jq -e '.sqlDatabaseName == "own-db"' <<<"$OUT" >/dev/null
}
check "azure-sql-database: skill_db_name_wins" t_sql_skill_db_name_wins

t_sql_nothing_usable() {
  sql_ws
  jq_set "$F" '.infrastructure.database.qa.database_name = "db"'
  ! run_res "$WS"
}
check "azure-sql-database: nothing_usable" t_sql_nothing_usable

t_sql_writable_ignored() {
  sql_ws
  jq_set "$F" '.infrastructure.database.qa.sqlcmd = {readonly_context: "ro", writable_context: "rw"}
               | .infrastructure.database.qa.usql = {readonly_connection: "u", writable_connection: "rw"}
               | .infrastructure.azure.qa.writable.subscription_id = "rw"'
  run_res "$WS" || return 1
  [[ "$OUT" != *rw* ]]
}
check "azure-sql-database: writable_ignored" t_sql_writable_ignored

exit "$FAILED"
