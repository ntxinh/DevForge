#!/usr/bin/env bash
#
# init.sh — bootstrap .devforge/settings.json in the current directory.
#
# Usage: init.sh   (run from the workspace root; no arguments)
#
# - Already initialized: prints a notice and exits 0 without touching anything.
# - workspace_type: "monorepo" if the current directory has a .git directory,
#   otherwise "polyrepo".
# - Ensures .gitignore ignores .devforge (creating .gitignore if needed).

set -euo pipefail

SETTINGS=".devforge/settings.json"
TEMPLATE="$(cd "$(dirname "$0")/.." && pwd)/assets/settings.template.json"

if [[ -f "$SETTINGS" ]]; then
  echo "Workspace already initialized. Run /devforge:devforge-env to check status or edit .devforge/settings.json directly."
  exit 0
fi

if ! command -v jq >/dev/null 2>&1; then
  echo "ERROR: jq is required but was not found on PATH." >&2
  exit 1
fi

if [[ -d .git ]]; then type="monorepo"; else type="polyrepo"; fi

mkdir -p .devforge
jq --indent 2 --arg t "$type" '.workspace_type = $t' "$TEMPLATE" > "$SETTINGS"

# --- .gitignore --------------------------------------------------------------
touch .gitignore
missing=()
for entry in .devforge .devforge/; do
  grep -qxF -- "$entry" .gitignore || missing+=("$entry")
done
if [[ ${#missing[@]} -gt 0 ]]; then
  # Don't glue the first new line onto a last line that lacks its newline.
  [[ -s .gitignore && "$(tail -c1 .gitignore)" != "" ]] && echo >> .gitignore
  grep -qxF '# devforge plugin config' .gitignore || echo '# devforge plugin config' >> .gitignore
  printf '%s\n' "${missing[@]}" >> .gitignore
fi

echo "✅ devforge workspace initialized successfully! You can now configure your environments, database, Azure, and portals in .devforge/settings.json"
