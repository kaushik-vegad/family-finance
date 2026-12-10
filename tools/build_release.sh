#!/usr/bin/env bash
# Builds a release of Family Finance.
#
#   bash tools/build_release.sh web        -> frontend/app/build/web
#   bash tools/build_release.sh apk        -> one APK that works on any phone
#   bash tools/build_release.sh apk-split  -> smaller APKs, one per CPU type
#
# The Supabase address and PUBLISHABLE key are put into the build with
# --dart-define. Give them as environment variables, or put them in a file
# outside the repo (default ~/.ff_env, or the file named in FF_ENV_FILE):
#
#   SUPABASE_URL=https://xxxx.supabase.co
#   SUPABASE_PUBLISHABLE_KEY=sb_publishable_...
#
# Never use the service-role / secret key here: it would end up inside the app.
set -euo pipefail

TARGET="${1:-}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="$ROOT/frontend/app"
ENV_FILE="${FF_ENV_FILE:-$HOME/.ff_env}"

if [ -z "$TARGET" ]; then
  echo "Usage: bash tools/build_release.sh web|apk|apk-split" >&2
  exit 1
fi

if [ -z "${SUPABASE_URL:-}" ] || [ -z "${SUPABASE_PUBLISHABLE_KEY:-}" ]; then
  if [ -f "$ENV_FILE" ]; then
    # Read only the two names we need, so nothing else in the file is run.
    SUPABASE_URL="${SUPABASE_URL:-$(grep -E '^SUPABASE_URL=' "$ENV_FILE" | head -1 | cut -d= -f2-)}"
    SUPABASE_PUBLISHABLE_KEY="${SUPABASE_PUBLISHABLE_KEY:-$(grep -E '^SUPABASE_PUBLISHABLE_KEY=' "$ENV_FILE" | head -1 | cut -d= -f2-)}"
  fi
fi

if [ -z "${SUPABASE_URL:-}" ] || [ -z "${SUPABASE_PUBLISHABLE_KEY:-}" ]; then
  echo "Missing SUPABASE_URL or SUPABASE_PUBLISHABLE_KEY (see the top of this script)." >&2
  exit 1
fi

case "$SUPABASE_PUBLISHABLE_KEY" in
  *service_role*|sb_secret_*)
    echo "That looks like a secret/service-role key. Use the PUBLISHABLE key only." >&2
    exit 1
    ;;
esac

cd "$APP"
flutter pub get

DEFINES=(
  "--dart-define=SUPABASE_URL=$SUPABASE_URL"
  "--dart-define=SUPABASE_PUBLISHABLE_KEY=$SUPABASE_PUBLISHABLE_KEY"
)

case "$TARGET" in
  web)
    flutter build web --release "${DEFINES[@]}"
    echo
    echo "Done: $APP/build/web"
    ;;
  apk)
    if [ ! -f android/app/build.gradle.kts ] && [ ! -f android/app/build.gradle ]; then
      echo "No Android project yet. Run the one-time setup in docs/RELEASE.md first." >&2
      exit 1
    fi
    flutter build apk --release "${DEFINES[@]}"
    echo
    echo "Done: $APP/build/app/outputs/flutter-apk/app-release.apk"
    ;;
  apk-split)
    if [ ! -f android/app/build.gradle.kts ] && [ ! -f android/app/build.gradle ]; then
      echo "No Android project yet. Run the one-time setup in docs/RELEASE.md first." >&2
      exit 1
    fi
    flutter build apk --release --split-per-abi "${DEFINES[@]}"
    echo
    echo "Done: $APP/build/app/outputs/flutter-apk/ (use app-arm64-v8a-release.apk for most phones)"
    ;;
  *)
    echo "Unknown target: $TARGET" >&2
    exit 1
    ;;
esac
