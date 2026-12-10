#!/usr/bin/env bash
# Installs the Android SDK command-line tools so this machine can build an APK.
#
#   bash tools/install_android_sdk.sh
#
# This is what Android Studio installs under the hood. The IDE itself needs a
# desktop; a Codespace has none, so we install only the build tools.
#
# Afterwards, open a new terminal (or `source ~/.bashrc`) and run:
#   flutter doctor
#   bash tools/build_release.sh apk
set -euo pipefail

ARCH="$(uname -m)"
if [ "$ARCH" != "x86_64" ]; then
  echo "This machine is $ARCH." >&2
  echo "Google ships the Android build tools (aapt2 and friends) for x86_64" >&2
  echo "Linux only, so an APK cannot be built here. Use a Codespace, an" >&2
  echo "x86_64 machine, or the Build Android workflow on GitHub instead." >&2
  echo "Set FORCE_ARCH=1 to try anyway." >&2
  [ "${FORCE_ARCH:-0}" = "1" ] || exit 1
fi

SDK_ROOT="${ANDROID_SDK_ROOT:-$HOME/android-sdk}"
# From the "Command line tools only" table on developer.android.com/studio.
CMDLINE_BUILD="${CMDLINE_BUILD:-14742923}"
ZIP_URL="https://dl.google.com/android/repository/commandlinetools-linux-${CMDLINE_BUILD}_latest.zip"

echo "==> Java and unzip"
if ! command -v java >/dev/null || ! command -v unzip >/dev/null; then
  sudo apt-get update -qq
  sudo apt-get install -y -qq openjdk-17-jdk-headless unzip
fi
java -version 2>&1 | head -1

if [ ! -x "$SDK_ROOT/cmdline-tools/latest/bin/sdkmanager" ]; then
  echo "==> Downloading the command-line tools"
  tmp="$(mktemp -d)"
  if ! curl -fsSL "$ZIP_URL" -o "$tmp/cmdline-tools.zip"; then
    echo >&2
    echo "Could not download $ZIP_URL" >&2
    echo "Open https://developer.android.com/studio#command-line-tools-only," >&2
    echo "copy the Linux file name (commandlinetools-linux-NUMBER_latest.zip)" >&2
    echo "and run: CMDLINE_BUILD=NUMBER bash tools/install_android_sdk.sh" >&2
    exit 1
  fi
  mkdir -p "$SDK_ROOT/cmdline-tools"
  unzip -q "$tmp/cmdline-tools.zip" -d "$tmp"
  rm -rf "$SDK_ROOT/cmdline-tools/latest"
  mv "$tmp/cmdline-tools" "$SDK_ROOT/cmdline-tools/latest"
  rm -rf "$tmp"
fi

export ANDROID_HOME="$SDK_ROOT"
export ANDROID_SDK_ROOT="$SDK_ROOT"
export PATH="$SDK_ROOT/cmdline-tools/latest/bin:$SDK_ROOT/platform-tools:$PATH"

echo "==> Accepting the SDK licences"
yes | sdkmanager --licenses >/dev/null || true

echo "==> Installing the build pieces (a few hundred MB)"
sdkmanager --install "platform-tools" >/dev/null
# Gradle picks whichever of these it needs; a version that no longer exists is
# skipped rather than stopping the install.
for pkg in "platforms;android-36" "build-tools;36.0.0" \
           "platforms;android-35" "build-tools;35.0.0"; do
  if sdkmanager --install "$pkg" >/dev/null 2>&1; then
    echo "    $pkg"
  else
    echo "    $pkg (not available, skipped)"
  fi
done

echo "==> Telling Flutter where it is"
flutter config --android-sdk "$SDK_ROOT" >/dev/null

# Keep it for the next terminal, without repeating the lines.
if ! grep -q 'ANDROID_SDK_ROOT' "$HOME/.bashrc" 2>/dev/null; then
  {
    echo ''
    echo '# Android SDK (added by tools/install_android_sdk.sh)'
    echo "export ANDROID_HOME=\"$SDK_ROOT\""
    echo "export ANDROID_SDK_ROOT=\"$SDK_ROOT\""
    echo "export PATH=\"\$ANDROID_HOME/cmdline-tools/latest/bin:\$ANDROID_HOME/platform-tools:\$PATH\""
  } >> "$HOME/.bashrc"
  echo "    added to ~/.bashrc"
fi

echo
echo "Done. Checking:"
flutter doctor
