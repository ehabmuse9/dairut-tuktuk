#!/usr/bin/env bash
#
# Builds the Godot 4.8 web export for this project.
#
# Used by .github/workflows/web.yml to publish a browser build to GitHub Pages,
# and runnable by hand on any Linux machine with curl, unzip and python3.
# Nothing here needs root, a paid service or a secret.
#
# The web build exists so the game can be tried on a phone without downloading
# and installing an APK. It is a second way to reach the same code, not a
# replacement for the Android build: the APK workflow is untouched by this.
#
# Usage:  bash scripts/ci_build_web.sh
#         BUILD_TAG=2d448c7 bash scripts/ci_build_web.sh
#
set -euo pipefail

GODOT_VERSION_TAG="${GODOT_VERSION_TAG:-4.8-stable}"
GODOT_TEMPLATE_DIR="${GODOT_TEMPLATE_DIR:-4.8.stable}"
EXPORT_PRESET="${EXPORT_PRESET:-Web}"
OUT_DIR="${OUT_DIR:-build/web}"
BUILD_TAG="${BUILD_TAG:-$(git -C "$(dirname "${BASH_SOURCE[0]}")/.." rev-parse --short HEAD 2>/dev/null || echo unknown)}"
BUILD_TIME="${BUILD_TIME:-$(date -u '+%Y-%m-%d %H:%M UTC')}"
PROJECT_DIR="${PROJECT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
WORK="${WORK_DIR:-${TMPDIR:-/tmp}/godot-web-build}"

GODOT_EDITOR_URL="https://github.com/godotengine/godot/releases/download/${GODOT_VERSION_TAG}/Godot_v${GODOT_VERSION_TAG}_linux.x86_64.zip"
GODOT_TEMPLATES_URL="https://github.com/godotengine/godot/releases/download/${GODOT_VERSION_TAG}/Godot_v${GODOT_VERSION_TAG}_export_templates.tpz"

log() { printf '\n===== %s =====\n' "$*"; }
die() { printf '\nERROR: %s\n' "$*" >&2; exit 1; }

for c in curl unzip python3; do
  command -v "$c" >/dev/null 2>&1 || die "required command not found: $c"
done

mkdir -p "$WORK" "$PROJECT_DIR/$OUT_DIR"
cd "$PROJECT_DIR"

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
if [ ! -f "$TEMPLATES_DIR/web_nothreads_release.zip" ]; then
  curl -fSL --retry 3 --retry-delay 5 -o "$WORK/templates.tpz" "$GODOT_TEMPLATES_URL"
  rm -rf "$WORK/templates-extract" "$TEMPLATES_DIR"
  mkdir -p "$WORK/templates-extract" "$TEMPLATES_DIR"
  unzip -q -o "$WORK/templates.tpz" -d "$WORK/templates-extract"
  [ -d "$WORK/templates-extract/templates" ] || die "expected a top-level 'templates' directory in the .tpz"
  cp -a "$WORK/templates-extract/templates/." "$TEMPLATES_DIR/"
fi
[ -f "$TEMPLATES_DIR/web_nothreads_release.zip" ] || die "web_nothreads_release.zip missing from export templates"
echo "templates: $TEMPLATES_DIR"

# ------------------------------------------------------- Import and export --
log "Importing project resources"
"$GODOT_BIN" --headless --path "$PROJECT_DIR" --import || true

log "Exporting ${EXPORT_PRESET} preset to ${OUT_DIR}/index.html"
rm -rf "${OUT_DIR:?}"/*
set +e
"$GODOT_BIN" --headless --path "$PROJECT_DIR" --export-release "$EXPORT_PRESET" "$OUT_DIR/index.html" 2>&1 | tee "$WORK/export.log"
EXPORT_STATUS="${PIPESTATUS[0]}"
set -e
if [ "$EXPORT_STATUS" -ne 0 ]; then
  die "Godot web export failed with exit code ${EXPORT_STATUS} (full log above)"
fi
[ -s "$OUT_DIR/index.html" ] || die "index.html missing or empty at $OUT_DIR"
[ -s "$OUT_DIR/index.wasm" ] || die "index.wasm missing or empty at $OUT_DIR"

# ------------------------------------------------------------ Build stamp ---
# The tester must be able to tell one build from another without opening a
# settings screen, so the commit and the build time go on the page itself.
log "Stamping build ${BUILD_TAG} (${BUILD_TIME})"
python3 - "$OUT_DIR/index.html" "$BUILD_TAG" "$BUILD_TIME" <<'PY'
import sys, html, pathlib
path = pathlib.Path(sys.argv[1])
tag, when = sys.argv[2], sys.argv[3]
if len(tag) > 12:
    tag = tag[:7]
stamp = 'STEP0 %s' % tag
full = 'Tuktuk STEP0 contact probe | %s | %s' % (tag, when)
# Top-right and short. The touch buttons own the bottom of a phone screen, the
# speed readout owns the top centre and the game's own input readout owns the
# top left, so the stamp takes the top-right corner, inside about 80px, and
# carries the full text in its tooltip and the page title.
div = ('<div id="build-stamp" title="%s" style="position:fixed;top:4px;right:4px;'
       'z-index:99999;font:9px/1.3 ui-monospace,monospace;color:#fff;'
       'background:rgba(0,0,0,.55);padding:1px 4px;border-radius:3px;'
       'pointer-events:none;user-select:text;white-space:nowrap">%s</div>'
       % (html.escape(full), html.escape(stamp)))
text = path.read_text(encoding="utf-8")
if 'id="build-stamp"' in text:
    raise SystemExit("build stamp already present")
if "</body>" in text:
    text = text.replace("</body>", div + "\n</body>", 1)
else:
    text = text + "\n" + div + "\n"
if "<title>" in text:
    text = text.replace("<title>", "<title>%s - " % html.escape(tag), 1)
path.write_text(text, encoding="utf-8")
print("stamped:", full)
PY
stamp_text="$(grep -o 'id="build-stamp"[^>]*>[^<]*' "$OUT_DIR/index.html" | head -1 | sed 's/.*>//')"
[ -n "$stamp_text" ] || die "the build stamp was not written into index.html"
echo "stamp in page: $stamp_text"

# --------------------------------------------------------------- Verify -----
log "Exported files"
ls -lh "$OUT_DIR"
for f in index.html index.js index.wasm index.pck; do
  [ -f "$OUT_DIR/$f" ] || die "expected $f in the web export"
done
echo "web build OK: $(du -sh "$OUT_DIR" | cut -f1) total"
