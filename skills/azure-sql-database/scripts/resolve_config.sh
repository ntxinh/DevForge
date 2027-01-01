#!/usr/bin/env bash
#
# resolve_config.sh — resolve Azure SQL Database config for the
# azure-sql-database skill.
#
# Usage:
#   resolve_config.sh [--env <name>]
#
# Resolution order (after .devforge/settings.json, see the settings block below):
#   1. <git-root>/.claude/azure-sql-database.json   (project-specific override)
#   2. ~/.claude/azure-sql-database.json            (personal/global default)
#
# NOTE: this file never contains the SQL login password. It resolves
# non-secret identifiers only (subscription, resource group, server,
# database, username). The password must come from the SQLCMDPASSWORD
# environment variable, which sqlcmd reads natively — never persisted
# to disk (see SKILL.md).
#
# On success: prints the resolved JSON object for the requested environment
# to stdout and exits 0.
#
# On failure (no --env given, invalid env name, or the env isn't defined in
# either file): prints a clear error to stderr and exits 1. The calling
# skill should treat exit 1 as "fall through to the discovery flow", not
# as a reason to guess or invent values.

set -euo pipefail

SKILL_NAME="azure-sql-database"
REQUIRED_FIELDS=("subscriptionId" "resourceGroup" "sqlServerName")

err() { printf 'ERROR: %s\n' "$1" >&2; }

# ---- parse args -------------------------------------------------------
ENV_NAME=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --env)
      ENV_NAME="${2:-}"
      shift 2
      ;;
    --env=*)
      ENV_NAME="${1#--env=}"
      shift
      ;;
    *)
      err "Unknown argument: $1"
      echo "Usage: resolve_config.sh [--env <name>]" >&2
      exit 1
      ;;
  esac
done

if ! command -v jq >/dev/null 2>&1; then
  err "jq is required but was not found on PATH."
  exit 1
fi

# --- .devforge/settings.json (checked before the .claude/ files) -------------
# Resolution order: .devforge/settings.json (first one walking up from $PWD)
# → <git-root>/.claude/<skill>.json → ~/.claude/<skill>.json.
# Without --env, the environment is active_environment from the settings file.
# A block there may omit subscriptionId; it is inherited from
# infrastructure.azure.<env>.readonly.subscription_id. infrastructure.database.<env>
# supplies sqlDatabaseName and the readonly sqlcmd context / usql connection.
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
  echo "ERROR: not valid JSON: $DEVFORGE_SETTINGS" >&2
  exit 1
fi
ENV_FROM="flag"
if [[ -z "$ENV_NAME" && -n "$DEVFORGE_SETTINGS" ]]; then
  ENV_NAME="$(jq -r '.active_environment // empty' "$DEVFORGE_SETTINGS")"
  ENV_FROM="active_environment"
fi
if [[ -z "$ENV_NAME" ]]; then
  echo "ERROR: no --env given and no active_environment in .devforge/settings.json. Ask the user which environment to use before proceeding." >&2
  exit 2
fi
if [[ -n "$DEVFORGE_SETTINGS" ]]; then
  DF_BLOCK="$(jq -c --arg s "$SKILL_NAME" --arg e "$ENV_NAME" '
    (.infrastructure[$s][$e] // null) as $b
    | (.infrastructure.database[$e] // null) as $db
    | if ($b | type) != "object" and ($db | type) != "object" then empty else
        ({subscriptionId: .infrastructure.azure[$e].readonly.subscription_id,
          sqlDatabaseName: $db.database_name,
          sqlcmdContext: $db.sqlcmd.readonly_context,
          usqlConnection: $db.usql.readonly_connection}
          | with_entries(select(.value != null and .value != "")))
        + (($b // {}) | with_entries(select(.value != "")))
      end' "$DEVFORGE_SETTINGS")"
  DF_MISSING=()
  if [[ -z "$DF_BLOCK" ]]; then
    DF_MISSING=("the whole block")
  else
    # Usable with a data-plane connection (sqlcmd context or usql connection)
    # or with the control-plane pair (resourceGroup + sqlServerName).
    jq -e '(.subscriptionId // "") != ""' <<<"$DF_BLOCK" >/dev/null || DF_MISSING+=("subscriptionId")
    jq -e '.sqlcmdContext or .usqlConnection or (.resourceGroup and .sqlServerName)' <<<"$DF_BLOCK" >/dev/null ||
      DF_MISSING+=("sqlcmd.readonly_context, usql.readonly_connection, or resourceGroup + sqlServerName")
    if jq -e 'keys | any(test("password|sastoken|connectionstring|accountkey"; "i"))' <<<"$DF_BLOCK" >/dev/null; then
      DF_MISSING+=("no secret field (password, sasToken, connectionString, accountKey) allowed")
    fi
  fi
  if [[ ${#DF_MISSING[@]} -eq 0 ]]; then
    jq -c --argjson d "${OPTIONAL_DEFAULTS:-"{}"}" --arg env "$ENV_NAME" --arg from "$ENV_FROM" --arg src "$DEVFORGE_SETTINGS" \
      '$d + . + {env: $env, envFrom: $from, source: $src}' <<<"$DF_BLOCK"
    exit 0
  fi
  echo "WARN: $DEVFORGE_SETTINGS has no usable infrastructure.$SKILL_NAME.$ENV_NAME (missing: ${DF_MISSING[*]}); falling back to .claude/$SKILL_NAME.json" >&2
fi

# Whatever the legacy path below prints also says which environment it is and
# where it came from, so the agent can always announce it (and never hit
# production unannounced). The EXIT trap waits for jq so output is complete
# when this script returns.
exec > >(jq -c --arg env "$ENV_NAME" --arg from "$ENV_FROM" --arg s "$SKILL_NAME" \
  '{source: ("legacy .claude/" + $s + ".json")} + . + {env: $env, envFrom: $from}')
DF_JQ_PID=$!
trap 'exec >&-; wait "$DF_JQ_PID"' EXIT

# ---- locate git root from cwd, if any ---------------------------------
find_git_root() {
  local dir="$PWD"
  while [[ "$dir" != "/" ]]; do
    if [[ -d "$dir/.git" ]]; then
      printf '%s' "$dir"
      return 0
    fi
    dir="$(dirname "$dir")"
  done
  return 1
}

PROJECT_CONFIG=""
if GIT_ROOT="$(find_git_root)"; then
  CANDIDATE="$GIT_ROOT/.claude/${SKILL_NAME}.json"
  [[ -f "$CANDIDATE" ]] && PROJECT_CONFIG="$CANDIDATE"
fi

GLOBAL_CONFIG="$HOME/.claude/${SKILL_NAME}.json"
[[ -f "$GLOBAL_CONFIG" ]] || GLOBAL_CONFIG=""

# ---- try a config file for the requested env --------------------------
try_resolve() {
  local file="$1"
  [[ -n "$file" ]] || return 1
  [[ -f "$file" ]] || return 1

  if ! jq -e . "$file" >/dev/null 2>&1; then
    err "Config file is not valid JSON: $file"
    return 1
  fi

  local block
  block="$(jq -c --arg env "$ENV_NAME" 'if has($env) then .[$env] else empty end' "$file" 2>/dev/null || true)"
  [[ -n "$block" && "$block" != "null" ]] || return 1

  # Defense in depth: refuse a config that somehow contains a password
  # field, even though we never write one. Config files can be committed
  # to a repo and a plaintext password has no business being in there.
  if jq -e 'has("password") or has("sqlPassword")' <<<"$block" >/dev/null 2>&1; then
    err "Config for env '$ENV_NAME' in $file contains a password field. Remove it — the password must come from the SQLCMDPASSWORD environment variable, never from this file."
    return 1
  fi

  # Validate required fields are present and non-empty.
  local missing=()
  for field in "${REQUIRED_FIELDS[@]}"; do
    local val
    val="$(jq -r --arg f "$field" '.[$f] // empty' <<<"$block")"
    [[ -n "$val" ]] || missing+=("$field")
  done

  if [[ ${#missing[@]} -gt 0 ]]; then
    err "Config for env '$ENV_NAME' in $file is missing required field(s): ${missing[*]}"
    return 1
  fi

  printf '%s' "$block"
  echo "USED_FILE:$file" >&2
  return 0
}

RESOLVED=""
if RESOLVED="$(try_resolve "$PROJECT_CONFIG")"; then
  echo "$RESOLVED"
  exit 0
fi

if RESOLVED="$(try_resolve "$GLOBAL_CONFIG")"; then
  echo "$RESOLVED"
  exit 0
fi

err "No config found for env '$ENV_NAME'."
[[ -n "$PROJECT_CONFIG" ]] && err "Checked project config: $PROJECT_CONFIG (env not present or invalid)"
[[ -z "$PROJECT_CONFIG" ]] && err "No project config found (no .claude/${SKILL_NAME}.json from cwd up to git root)."
[[ -n "$GLOBAL_CONFIG" ]] && err "Checked global config: $GLOBAL_CONFIG (env not present or invalid)" || err "No global config found at ~/.claude/${SKILL_NAME}.json."
err "Fall through to the discovery flow: use read-only 'az ... list' commands to find candidate resources, confirm with the user, and optionally offer to save to the project config."
exit 1
