#!/usr/bin/env bash
# resolve_config.sh
#
# Resolves App Insights config for the given environment.
#
# Resolution order (after .devforge/settings.json, see the settings block below):
#   1. <repo-root>/.claude/app-insights-kql.json  (project-specific override)
#   2. ~/.claude/app-insights-kql.json             (personal/global default)
#
# Usage:
#   bash scripts/resolve_config.sh [--env <name>]
#
# Output: resolved config as JSON on stdout (exit 0) on success.
#         Error message on stderr and exit 1 if nothing usable was found.

set -euo pipefail

ENV_NAME=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --env)
      ENV_NAME="$2"
      shift 2
      ;;
    *)
      echo "Unknown argument: $1" >&2
      exit 2
      ;;
  esac
done

# Normalize to lowercase to match JSON keys (qa / production)
ENV_NAME="$(echo "$ENV_NAME" | tr '[:upper:]' '[:lower:]')"

find_project_config() {
  local dir
  dir="$(pwd)"
  while [[ "$dir" != "/" ]]; do
    if [[ -f "$dir/.claude/app-insights-kql.json" ]]; then
      echo "$dir/.claude/app-insights-kql.json"
      return 0
    fi
    if [[ -d "$dir/.git" ]]; then
      break
    fi
    dir="$(dirname "$dir")"
  done
  return 1
}

SKILL_NAME="app-insights-kql"
REQUIRED_FIELDS=(appInsightsName resourceGroup)

# --- .devforge/settings.json (checked before the .claude/ files) -------------
# Resolution order: .devforge/settings.json (first one walking up from $PWD)
# → <git-root>/.claude/<skill>.json → ~/.claude/<skill>.json.
# Without --env, the environment is active_environment from the settings file.
# A block there may omit subscriptionId; it is inherited from
# infrastructure.azure.<env>.readonly.subscription_id.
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
    | if ($b | type) != "object" then empty else
        ({subscriptionId: .infrastructure.azure[$e].readonly.subscription_id}
          | with_entries(select(.value != null and .value != "")))
        + ($b | with_entries(select(.value != "")))
      end' "$DEVFORGE_SETTINGS")"
  DF_MISSING=()
  if [[ -z "$DF_BLOCK" ]]; then
    DF_MISSING=("the whole block")
  else
    for field in "${REQUIRED_FIELDS[@]}"; do
      [[ -n "$(jq -r --arg f "$field" '.[$f] // empty' <<<"$DF_BLOCK")" ]] || DF_MISSING+=("$field")
    done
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


try_resolve_from() {
  local file="$1"
  [[ -f "$file" ]] || return 1
  jq empty "$file" >/dev/null 2>&1 || { echo "File $file is not valid JSON." >&2; return 1; }

  local block
  block=$(jq --arg env "$ENV_NAME" '.[$env] // empty' "$file")
  [[ -z "$block" || "$block" == "null" ]] && return 1

  local missing=""
  for f in "${REQUIRED_FIELDS[@]}"; do
    val=$(echo "$block" | jq -r --arg f "$f" '.[$f] // ""')
    [[ -z "$val" ]] && missing="$missing $f"
  done
  if [[ -n "$missing" ]]; then
    echo "Env '$ENV_NAME' in $file is missing required field(s):$missing" >&2
    return 1
  fi

  echo "$block" | jq --arg source "$file" --arg env "$ENV_NAME" '. + {source: $source, env: $env}'
  return 0
}

PROJECT_CONFIG="$(find_project_config || true)"

if [[ -n "$PROJECT_CONFIG" ]] && try_resolve_from "$PROJECT_CONFIG"; then
  exit 0
fi

GLOBAL_CONFIG="$HOME/.claude/app-insights-kql.json"
if try_resolve_from "$GLOBAL_CONFIG"; then
  exit 0
fi

echo "Could not resolve config for env '$ENV_NAME' from project (.claude/app-insights-kql.json) or ~/.claude/app-insights-kql.json. Run the discovery flow (SKILL.md section 0.1)." >&2
exit 1
