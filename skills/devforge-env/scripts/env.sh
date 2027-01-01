#!/usr/bin/env bash
#
# env.sh — show or switch the active DevForge environment.
#
# Usage:
#   env.sh status        print active_environment and the settings file path
#   env.sh use <name>    set active_environment to <name>
#
# The settings file is the first .devforge/settings.json found walking up
# from the current directory. <name> must be an environment key under some
# infrastructure.* block or some portals.*.environments.

set -euo pipefail

err() { printf '%s\n' "$1" >&2; }

find_devforge_settings() {
  local dir="$PWD"
  while :; do
    [[ -f "$dir/.devforge/settings.json" ]] && { printf '%s' "$dir/.devforge/settings.json"; return 0; }
    [[ "$dir" == "/" ]] && return 1
    dir="$(dirname "$dir")"
  done
}

command -v jq >/dev/null 2>&1 || { err "ERROR: jq is required but was not found on PATH."; exit 1; }

SETTINGS="$(find_devforge_settings)" || {
  err "No .devforge/settings.json found from $PWD upwards. Run the devforge-init skill first."
  exit 1
}
jq empty "$SETTINGS" 2>/dev/null || { err "ERROR: not valid JSON: $SETTINGS"; exit 1; }

case "${1:-}" in
  status)
    echo "Active environment: $(jq -r '.active_environment // "(not set)"' "$SETTINGS")"
    echo "Settings: $SETTINGS"
    ;;
  use)
    name="${2:-}"
    [[ -n "$name" ]] || { err "Usage: env.sh use <environment>"; exit 1; }
    envs='[ (.infrastructure // {} | .[] | objects | keys[]), (.portals // {} | .[] | (.environments // {}) | keys[]) ] | unique'
    if ! jq -e --arg n "$name" "$envs | index(\$n) != null" "$SETTINGS" >/dev/null; then
      err "Unknown environment '$name'. Available: $(jq -r "$envs | join(\", \")" "$SETTINGS")"
      exit 1
    fi
    jq --indent 2 --arg n "$name" '.active_environment = $n' "$SETTINGS" > "$SETTINGS.tmp"
    # Copy back over the original (not mv) so its permissions and any symlink survive.
    cat "$SETTINGS.tmp" > "$SETTINGS"
    rm -f "$SETTINGS.tmp"
    echo "Active environment: $name"
    ;;
  *)
    err "Usage: env.sh status | env.sh use <environment>"
    exit 1
    ;;
esac
