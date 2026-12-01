#!/usr/bin/env bash
#
# Launches the app with the secrets from the local `.env` file injected as
# compile-time `--dart-define` values.
#
#   ./tool/run.sh                 # debug run on the connected device
#   ./tool/run.sh --release       # release run
#   ./tool/run.sh build apk       # build a release APK
#
# `.env` is git-ignored and never committed. Use `.env.example` as a template.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

ENV_FILE=".env"
if [[ ! -f "$ENV_FILE" ]]; then
  echo "⚠️  $ENV_FILE not found — continuing without it."
  echo "   Copy .env.example to .env and add your Supabase URL and public key."
  echo "   Account access requires Supabase configuration."
  echo
  if [[ $# -eq 0 || "$1" == --* ]]; then set -- run "$@"; fi
  exec flutter "$@"
fi

# Parse KEY=VALUE pairs (ignores comments, blank lines and export prefixes).
DEFINES=()
while IFS='=' read -r key value || [[ -n "${key// /}" ]]; do
  key="${key#"${key%%[![:space:]]*}"}"   # trim leading whitespace
  key="${key#export }"
  value="${value%"${value##*[![:space:]]}"}" # trim trailing whitespace
  key="${key%"${key##*[![:space:]]}"}"

  [[ -z "$key" || "$key" == \#* ]] && continue
  # Strip surrounding single/double quotes.
  value="${value%\"}"; value="${value#\"}"
  value="${value%\'}"; value="${value#\'}"

  case "$key" in
    GROQ_API_KEY|GROQ_MODEL|GROQ_BASE_URL|SUPABASE_URL|SUPABASE_ANON_KEY|SUPABASE_PHONE_VERIFICATION_ENABLED)
      DEFINES+=("--dart-define=$key=$value")
      ;;
  esac
done < "$ENV_FILE"

if [[ ${#DEFINES[@]} -eq 0 ]]; then
  echo "⚠️  No supported entries found in $ENV_FILE — continuing without them."
  if [[ $# -eq 0 || "$1" == --* ]]; then set -- run "$@"; fi
  exec flutter "$@"
fi

echo "🔑 Loaded ${#DEFINES[@]} dart-define(s) from $ENV_FILE"
if [[ $# -eq 0 || "$1" == --* ]]; then set -- run "$@"; fi
# Build defines belong after the build subcommand, not before `flutter` commands.
exec flutter "$@" "${DEFINES[@]}"
