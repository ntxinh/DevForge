#!/usr/bin/env bash
# resolve_config.sh — resolve chrome-devtools-frontend config for a given environment.
#
# Usage:
#   resolve_config.sh [--env <name>]
#
# Resolution order (after .devforge/settings.json, see the settings block below):
#   1. Project override: walk up from $PWD to the nearest git root, then
#      <git-root>/.claude/chrome-devtools-frontend.json
#   2. Personal/global default: ~/.claude/chrome-devtools-frontend.json
#   3. If neither file defines the requested environment, fail (exit 1).
#      Caller (Claude) should fall through to the discovery flow described
#      in SKILL.md — never guess or fabricate values.
#
# On success: prints the resolved JSON object for that environment to stdout, exit 0.
# On failure: prints a human-readable error to stderr, exit non-zero.
#
# Exit codes:
#   0  resolved successfully
#   1  no config found for the requested environment (-> discovery flow)
#   2  usage error (missing/invalid --env, missing jq, etc.)

set -euo pipefail

SKILL_NAME="chrome-devtools-frontend"
# subscriptionId is included (even though the original setup never called
# `az account set`) so origin lookups always target the right subscription
# instead of whatever the CLI happened to have active — see SKILL.md notes.
REQUIRED_FIELDS=(subscriptionId resourceGroup frontendAppServiceName backendAppServiceName)
OPTIONAL_DEFAULTS='{}'

usage() {
  echo "Usage: $0 [--env <name>]" >&2
}

if ! command -v jq >/dev/null 2>&1; then
  echo "ERROR: jq is required but not found on PATH." >&2
  exit 2
fi

ENV=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --env)
      ENV="${2:-}"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "ERROR: Unknown argument '$1'." >&2
      usage
      exit 2
      ;;
  esac
done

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
if [[ -z "$ENV" && -n "$DEVFORGE_SETTINGS" ]]; then
  ENV="$(jq -r '.active_environment // empty' "$DEVFORGE_SETTINGS")"
  ENV_FROM="active_environment"
fi
if [[ -z "$ENV" ]]; then
  echo "ERROR: no --env given and no active_environment in .devforge/settings.json. Ask the user which environment to use before proceeding." >&2
  exit 2
fi
if [[ -n "$DEVFORGE_SETTINGS" ]]; then
  DF_BLOCK="$(jq -c --arg s "$SKILL_NAME" --arg e "$ENV" '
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
    jq -c --argjson d "${OPTIONAL_DEFAULTS:-"{}"}" --arg env "$ENV" --arg from "$ENV_FROM" --arg src "$DEVFORGE_SETTINGS" \
      '$d + . + {env: $env, envFrom: $from, source: $src}' <<<"$DF_BLOCK"
    exit 0
  fi
  echo "WARN: $DEVFORGE_SETTINGS has no usable infrastructure.$SKILL_NAME.$ENV (missing: ${DF_MISSING[*]}); falling back to .claude/$SKILL_NAME.json" >&2
fi

# Whatever the legacy path below prints also says which environment it is and
# where it came from, so the agent can always announce it (and never hit
# production unannounced). The EXIT trap waits for jq so output is complete
# when this script returns.
exec > >(jq -c --arg env "$ENV" --arg from "$ENV_FROM" --arg s "$SKILL_NAME" \
  '{source: ("legacy .claude/" + $s + ".json")} + . + {env: $env, envFrom: $from}')
DF_JQ_PID=$!
trap 'exec >&-; wait "$DF_JQ_PID"' EXIT

# --- locate config files ---------------------------------------------------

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
  candidate="$GIT_ROOT/.claude/${SKILL_NAME}.json"
  [[ -f "$candidate" ]] && PROJECT_CONFIG="$candidate"
fi

GLOBAL_CONFIG="$HOME/.claude/${SKILL_NAME}.json"
[[ -f "$GLOBAL_CONFIG" ]] || GLOBAL_CONFIG=""

# --- try to resolve the requested env from a given file ---------------------

resolve_from() {
  local file="$1"
  [[ -n "$file" && -f "$file" ]] || return 1
  jq -e --arg env "$ENV" 'has($env)' "$file" >/dev/null 2>&1 || return 1
  jq -c --arg env "$ENV" '.[$env]' "$file"
}

RESOLVED=""
SOURCE=""

if RESOLVED="$(resolve_from "$PROJECT_CONFIG")" && [[ -n "$RESOLVED" && "$RESOLVED" != "null" ]]; then
  SOURCE="$PROJECT_CONFIG"
elif RESOLVED="$(resolve_from "$GLOBAL_CONFIG")" && [[ -n "$RESOLVED" && "$RESOLVED" != "null" ]]; then
  SOURCE="$GLOBAL_CONFIG"
else
  echo "ERROR: No config found for environment '$ENV'." >&2
  echo "  Project config checked: ${PROJECT_CONFIG:-<none found>}" >&2
  echo "  Global config checked:  ${GLOBAL_CONFIG:-<none found>}" >&2
  echo "Fall through to the discovery flow in SKILL.md (do not guess values)." >&2
  exit 1
fi

# --- validate required fields ------------------------------------------------

MISSING=()
for field in "${REQUIRED_FIELDS[@]}"; do
  val="$(jq -r --arg f "$field" '.[$f] // empty' <<<"$RESOLVED")"
  [[ -z "$val" ]] && MISSING+=("$field")
done

if [[ ${#MISSING[@]} -gt 0 ]]; then
  echo "ERROR: Config for '$ENV' in $SOURCE is missing required field(s): ${MISSING[*]}" >&2
  echo "Required fields: ${REQUIRED_FIELDS[*]}" >&2
  exit 1
fi

# --- apply defaults for optional fields, then emit ---------------------------

RESOLVED="$(jq -c --argjson defaults "$OPTIONAL_DEFAULTS" '$defaults + .' <<<"$RESOLVED")"

echo "$RESOLVED"
exit 0
