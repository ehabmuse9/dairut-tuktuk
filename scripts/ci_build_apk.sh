#!/usr/bin/env bash
#
# Builds the Android debug APK for this Godot 4.8 project.
#
# Used by .github/workflows/android.yml on a GitHub-hosted ubuntu runner, and
# runnable by hand on any Linux machine that has curl, unzip, java/keytool and
# write access to $HOME. Nothing here needs root, a paid service or a secret:
# the engine, the export templates, the JDK and the Android SDK are all public
# downloads, and the APK is signed with a throwaway debug keystore.
#
# Usage:  bash scripts/ci_build_apk.sh
#         APK_PATH=build/other.apk bash scripts/ci_build_apk.sh
#
set -euo pipefail

GODOT_VERSION_TAG="${GODOT_VERSION_TAG:-4.8-stable}"
GODOT_TEMPLATE_DIR="${GODOT_TEMPLATE_DIR:-4.8.stable}"
GODOT_MAJOR_MINOR="${GODOT_TEMPLATE_DIR%.*}"   # 4.8, used for editor_settings-4.8.tres
BUILD_TOOLS_VERSION="${BUILD_TOOLS_VERSION:-36.1.0}"
ANDROID_PLATFORM="${ANDROID_PLATFORM:-android-36}"
CMDLINE_TOOLS_ZIP="${CMDLINE_TOOLS_ZIP:-commandlinetools-linux-17093898_latest.zip}"
EXPORT_PRESET="${EXPORT_PRESET:-Android}"
APK_PATH="${APK_PATH:-build/t01-debug.apk}"
PROJECT_DIR="${PROJECT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
WORK="${WORK_DIR:-${TMPDIR:-/tmp}/godot-apk-build}"
SDK_ROOT="${ANDROID_SDK_ROOT:-$WORK/android-sdk}"
KEYSTORE="${HOME}/.android/debug.keystore"
KEYSTORE_ALIAS="androiddebugkey"
KEYSTORE_PASS="android"

GODOT_EDITOR_URL="https://github.com/godotengine/godot/releases/download/${GODOT_VERSION_TAG}/Godot_v${GODOT_VERSION_TAG}_linux.x86_64.zip"
GODOT_TEMPLATES_URL="https://github.com/godotengine/godot/releases/download/${GODOT_VERSION_TAG}/Godot_v${GODOT_VERSION_TAG}_export_templates.tpz"

log() { printf '\n===== %s =====\n' "$*"; }
die() { printf '\nERROR: %s\n' "$*" >&2; exit 1; }

for c in curl unzip java keytool python3; do
  command -v "$c" >/dev/null 2>&1 || die "required command not found: $c"
done

mkdir -p "$WORK" "$PROJECT_DIR/$(dirname "$APK_PATH")"
cd "$PROJECT_DIR"

# ---------------------------------------------------------------- JDK 17 ----
log "Java toolchain"
JAVA_MAJOR="$(java -version 2>&1 | sed -n 's/.*version "\([0-9]*\).*/\1/p' | head -n1)"
if [ -z "$JAVA_MAJOR" ] || [ "$JAVA_MAJOR" -lt 17 ]; then
  log "Downloading Temurin JDK 17 (found Java ${JAVA_MAJOR:-none})"
  curl -fSL --retry 3 --retry-delay 5 -o "$WORK/jdk17.tar.gz" \
    "https://api.adoptium.net/v3/binary/latest/17/ga/linux/x64/jdk/hotspot/normal/eclipse"
  rm -rf "$WORK/jdk"
  mkdir -p "$WORK/jdk"
  tar -xzf "$WORK/jdk17.tar.gz" -C "$WORK/jdk" --strip-components=1
  export JAVA_HOME="$WORK/jdk"
  export PATH="$JAVA_HOME/bin:$PATH"
fi
java -version
keytool -help >/dev/null 2>&1 || die "keytool is not usable"

# ------------------------------------------------------------ Godot editor --
log "Godot ${GODOT_VERSION_TAG} editor"
GODOT_BIN="$WORK/godot/godot"
if [ ! -x "$GODOT_BIN" ]; then
  curl -fSL --retry 3 --retry-delay 5 -o "$WORK/godot.zip" "$GODOT_EDITOR_URL"
  rm -rf "$WORK/godot" "$WORK/godot-extract"
  mkdir -p "$WORK/godot-extract"
  unzip -q -o "$WORK/godot.zip" -d "$WORK/godot-extract"
  found="$(find "$WORK/godot-extract" -maxdepth 2 -type f -name 'Godot_v*_linux.x86_64' | head -n1)"
  [ -n "$found" ] || die "Godot binary not found inside $GODOT_EDITOR_URL"
  mkdir -p "$WORK/godot"
  cp "$found" "$GODOT_BIN"
  chmod +x "$GODOT_BIN"
fi
"$GODOT_BIN" --version

# -------------------------------------------------------- Export templates --
log "Godot export templates (${GODOT_TEMPLATE_DIR})"
TEMPLATES_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/godot/export_templates/${GODOT_TEMPLATE_DIR}"
if [ ! -f "$TEMPLATES_DIR/android_debug.apk" ]; then
  curl -fSL --retry 3 --retry-delay 5 -o "$WORK/templates.tpz" "$GODOT_TEMPLATES_URL"
  rm -rf "$WORK/templates-extract" "$TEMPLATES_DIR"
  mkdir -p "$WORK/templates-extract" "$TEMPLATES_DIR"
  unzip -q -o "$WORK/templates.tpz" -d "$WORK/templates-extract"
  [ -d "$WORK/templates-extract/templates" ] || die "expected a top-level 'templates' directory in the .tpz"
  cp -a "$WORK/templates-extract/templates/." "$TEMPLATES_DIR/"
fi
[ -f "$TEMPLATES_DIR/android_debug.apk" ] || die "android_debug.apk missing from export templates"
echo "templates: $TEMPLATES_DIR"
cat "$TEMPLATES_DIR/version.txt" 2>/dev/null || true
ls -lh "$TEMPLATES_DIR/android_debug.apk"

# ------------------------------------------------------------- Android SDK --
log "Android SDK (build-tools ${BUILD_TOOLS_VERSION}, ${ANDROID_PLATFORM})"
SDKMANAGER="$SDK_ROOT/cmdline-tools/latest/bin/sdkmanager"
if [ ! -x "$SDKMANAGER" ]; then
  curl -fSL --retry 3 --retry-delay 5 -o "$WORK/cmdline-tools.zip" \
    "https://dl.google.com/android/repository/${CMDLINE_TOOLS_ZIP}"
  rm -rf "$WORK/cmdline-tools" "$SDK_ROOT/cmdline-tools/latest"
  mkdir -p "$WORK/cmdline-tools" "$SDK_ROOT/cmdline-tools"
  unzip -q -o "$WORK/cmdline-tools.zip" -d "$WORK/cmdline-tools"
  mv "$WORK/cmdline-tools/cmdline-tools" "$SDK_ROOT/cmdline-tools/latest"
fi
{ yes || true; } | "$SDKMANAGER" --sdk_root="$SDK_ROOT" --licenses >/dev/null 2>&1 || true
"$SDKMANAGER" --sdk_root="$SDK_ROOT" --install \
  "platform-tools" "build-tools;${BUILD_TOOLS_VERSION}" "platforms;${ANDROID_PLATFORM}"
[ -x "$SDK_ROOT/build-tools/${BUILD_TOOLS_VERSION}/apksigner" ] || die "apksigner missing after SDK install"
[ -x "$SDK_ROOT/build-tools/${BUILD_TOOLS_VERSION}/zipalign" ] || die "zipalign missing after SDK install"
export ANDROID_HOME="$SDK_ROOT"
export ANDROID_SDK_ROOT="$SDK_ROOT"

# --------------------------------------------------------- Debug keystore ---
log "Debug keystore"
mkdir -p "$(dirname "$KEYSTORE")"
if [ ! -f "$KEYSTORE" ]; then
  keytool -genkeypair -v \
    -keystore "$KEYSTORE" \
    -storepass "$KEYSTORE_PASS" \
    -alias "$KEYSTORE_ALIAS" \
    -keypass "$KEYSTORE_PASS" \
    -keyalg RSA -keysize 2048 -validity 10000 \
    -dname "CN=Android Debug,O=Android,C=US" >/dev/null
fi
ls -l "$KEYSTORE"

# ----------------------------------------------------- Editor settings ------
# Godot's Android exporter reads the SDK/JDK/keystore paths from Editor
# Settings, and an unattended --headless run has none, so create the file by
# letting Godot write its defaults once and then patch the three paths in.
log "Godot editor settings (SDK, JDK, debug keystore)"
SETTINGS_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/godot"
SETTINGS_FILE="$SETTINGS_DIR/editor_settings-${GODOT_MAJOR_MINOR}.tres"
mkdir -p "$SETTINGS_DIR"
if [ ! -f "$SETTINGS_FILE" ]; then
  "$GODOT_BIN" --headless --editor --quit --path "$PROJECT_DIR" >/dev/null 2>&1 || true
fi
[ -f "$SETTINGS_FILE" ] || die "Godot did not write $SETTINGS_FILE"
SETTINGS_FILE="$SETTINGS_FILE" JAVA_HOME="${JAVA_HOME:-}" SDK_ROOT="$SDK_ROOT" \
KEYSTORE="$KEYSTORE" KEYSTORE_ALIAS="$KEYSTORE_ALIAS" KEYSTORE_PASS="$KEYSTORE_PASS" \
python3 - <<'PY'
import os, pathlib, re
path = pathlib.Path(os.environ["SETTINGS_FILE"])
text = path.read_text()
values = {
    "export/android/java_sdk_path": os.environ["JAVA_HOME"] or "/usr",
    "export/android/android_sdk_path": os.environ["SDK_ROOT"],
    "export/android/debug_keystore": os.environ["KEYSTORE"],
    "export/android/debug_keystore_user": os.environ["KEYSTORE_ALIAS"],
    "export/android/debug_keystore_pass": os.environ["KEYSTORE_PASS"],
}
for key, val in values.items():
    line = '%s = "%s"' % (key, val)
    pattern = re.compile(r'^%s\s*=.*$' % re.escape(key), re.MULTILINE)
    if pattern.search(text):
        text = pattern.sub(line, text)
    elif "[resource]" in text:
        text = text.replace("[resource]", "[resource]\n" + line, 1)
    else:
        text = text.rstrip() + "\n\n[resource]\n" + line + "\n"
path.write_text(text)
print("patched:", path)
for key in values:
    for found in re.findall(r'^%s\s*=.*$' % re.escape(key), text, re.MULTILINE):
        print("  " + found)
PY

# ------------------------------------------------------- Import and export --
log "Importing project resources"
"$GODOT_BIN" --headless --path "$PROJECT_DIR" --import || true

log "Exporting ${EXPORT_PRESET} preset to ${APK_PATH}"
rm -f "$APK_PATH"
set +e
"$GODOT_BIN" --headless --path "$PROJECT_DIR" --export-debug "$EXPORT_PRESET" "$APK_PATH" 2>&1 | tee "$WORK/export.log"
EXPORT_STATUS="${PIPESTATUS[0]}"
set -e
if [ "$EXPORT_STATUS" -ne 0 ]; then
  die "Godot export failed with exit code ${EXPORT_STATUS} (full log above)"
fi

# --------------------------------------------------------------- Verify ----
log "Verifying APK"
[ -s "$APK_PATH" ] || die "APK missing or empty at $APK_PATH"
ls -lh "$APK_PATH"
python3 - "$APK_PATH" <<'PY'
import sys, zipfile
apk = sys.argv[1]
with zipfile.ZipFile(apk) as z:
    names = z.namelist()
if "AndroidManifest.xml" not in names:
    raise SystemExit("not an APK: AndroidManifest.xml missing from %s" % apk)
print("APK OK: %d entries, AndroidManifest.xml present, %d bytes" % (len(names), __import__("os").path.getsize(apk)))
print("sample entries:", ", ".join(names[:6]))
PY
