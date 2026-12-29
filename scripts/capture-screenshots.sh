#!/bin/zsh
# B-69: Automated marketing and documentation screenshot capture harness.
# Reuses the D-01 Bench handshake (`req-<n>.json` + `screencapture -l`) against an APFS clone of FOLDER.
# Never modifies source photos, user defaults, SessionStore, or light-table.json.
# Usage: [OUT=<dir>] [SPEC=<spec.json>] [OPTIMIZE=1] scripts/capture-screenshots.sh <folder> [path/to/Oxys.app]
set -eu
cd "$(dirname "$0")/.."

if [ $# -lt 1 ] || [ -z "${1:-}" ]; then
  echo "Usage: make screenshots FOLDER=<path> [OUT=<dir>] [SPEC=<spec.json>] [OPTIMIZE=1]" >&2
  exit 2
fi

source_folder=$(cd "$1" && pwd)
app=${2:-build/Build/Products/Bench/Oxys.app}
out=${OUT:-build/screenshots/$(date +%Y%m%d-%H%M%S)}
spec=${SPEC:-}
optimize=${OPTIMIZE:-0}

for tool in jq sips exiftool screencapture python3; do
  command -v "$tool" >/dev/null 2>&1 || { echo "screenshots: missing required tool '$tool'" >&2; exit 1; }
done
[ -d "$app" ] || { echo "screenshots: app not found at $app (run make build-bench)" >&2; exit 1; }
[ -d "$source_folder" ] || { echo "screenshots: folder not found at $source_folder" >&2; exit 1; }

spec_abs=""
if [ -n "$spec" ]; then
  [ -f "$spec" ] || { echo "screenshots: spec not found at $spec" >&2; exit 1; }
  spec_abs=$(cd "$(dirname "$spec")" && pwd)/$(basename "$spec")
fi

mkdir -p "$out"
out=$(cd "$out" && pwd)

listing() { find "$source_folder" -type f -exec stat -f '%N %z %m' {} + | sort }
before=$(listing)

tmp_root=$(mktemp -d "${TMPDIR:-/tmp}/oxys-screenshots.XXXXXX")
work_folder="$tmp_root/photos"
stage_dir="$tmp_root/stage"
defaults_backup="$tmp_root/defaults.plist"
mkdir -p "$stage_dir"

domain=com.thanosam.Oxys
had_defaults=0
if defaults export "$domain" "$defaults_backup" 2>/dev/null && [ -s "$defaults_backup" ]; then
  had_defaults=1
fi

app_pid=""
restore() {
  if [ -n "$app_pid" ]; then
    kill "$app_pid" 2>/dev/null || true
  fi
  pkill -x Oxys 2>/dev/null || true
  if [ "$had_defaults" -eq 1 ]; then
    defaults delete "$domain" 2>/dev/null || true
    defaults import "$domain" "$defaults_backup" 2>/dev/null || true
  else
    defaults delete "$domain" 2>/dev/null || true
  fi
  rm -rf "$tmp_root"
}
trap restore EXIT INT TERM

# Clone source folder with APFS copy-on-write so originals and sidecars stay untouched.
if ! cp -cR "$source_folder" "$work_folder" 2>/dev/null; then
  cp -R "$source_folder" "$work_folder"
fi

# Apply optional SPEC ratings/labels strictly onto sidecars inside the cloned working folder.
if [ -n "$spec_abs" ]; then
  python3 - "$spec_abs" "$work_folder" <<'PY'
import json
import pathlib
import subprocess
import sys

spec_path = pathlib.Path(sys.argv[1])
work_root = pathlib.Path(sys.argv[2])
spec = json.loads(spec_path.read_text(encoding="utf-8"))
ratings = spec.get("ratings") or {}
if not ratings:
    raise SystemExit(0)

by_name = {}
for item in work_root.rglob("*"):
    if item.is_file() and item.suffix.lower() != ".xmp":
        by_name.setdefault(item.name, item)

for filename, entry in ratings.items():
    target = by_name.get(filename)
    if target is None:
        continue
    sidecar = target.with_suffix(".xmp")
    args = ["exiftool", "-overwrite_original", "-q"]
    if entry.get("rejected"):
        args.append("-xmp:Rating=-1")
    elif entry.get("stars") is not None:
        args.append(f"-xmp:Rating={int(entry['stars'])}")
    if entry.get("label") is not None:
        label = str(entry["label"]).strip()
        if label:
            args.append(f"-xmp:Label={label}")
        else:
            args.append("-xmp:Label=")
    if len(args) > 3:
        if sidecar.exists():
            subprocess.run(args + [str(sidecar)], check=True)
        else:
            rating_val = -1 if entry.get("rejected") else entry.get("stars")
            label_val = entry.get("label")
            attrs = []
            if rating_val is not None:
                attrs.append(f'xmp:Rating="{int(rating_val)}"')
            if label_val:
                attrs.append(f'xmp:Label="{str(label_val).strip()}"')
            if attrs:
                xml = (
                    '<?xpacket begin="" id="W5M0MpCehiHzreSzNTczkc9d"?>\n'
                    '<x:xmpmeta xmlns:x="adobe:ns:meta/">\n'
                    ' <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">\n'
                    '  <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" '
                    + " ".join(attrs)
                    + '/>\n'
                    ' </rdf:RDF>\n'
                    '</x:xmpmeta>\n'
                    '<?xpacket end="w"?>\n'
                )
                sidecar.write_text(xml, encoding="utf-8")
PY
fi

pkill -x Oxys 2>/dev/null || true

env_args=(
  --env OXYS_BENCH=screenshots
  --env OXYS_OPEN="$work_folder"
  --env OXYS_SCREENSHOT_DIR="$stage_dir"
  --env OXYS_PERF_LOG="$stage_dir/bench.tsv"
)
if [ -n "$spec_abs" ]; then
  env_args+=(--env OXYS_SCREENSHOT_SPEC="$spec_abs")
fi

open -n -W "${env_args[@]}" "$app" --args -AppleLanguages '(en)' -AppleLocale en_US -rawMode onDemand &
app_pid=$!

n=0
while :; do
  request="$stage_dir/req-$n.json"
  if [ -f "$request" ]; then
    window=$(jq -r .window "$request")
    image=$(jq -r .image "$request")
    rm -f "$stage_dir/capture.tmp.png"
    for try in 1 2 3 4 5; do
      ! screencapture -l"$window" -o -x "$stage_dir/capture.tmp.png" 2>/dev/null || break
      sleep 0.3
    done
    if [ ! -f "$stage_dir/capture.tmp.png" ]; then
      echo "screenshots: cannot capture window $window. Check Screen Recording permission." >&2
      exit 1
    fi
    mv "$stage_dir/capture.tmp.png" "$stage_dir/$image"
    n=$((n + 1))
    continue
  fi
  [ ! -f "$stage_dir/done" ] || break
  kill -0 "$app_pid" 2>/dev/null || break
  sleep 0.05
done
wait "$app_pid" || true
app_pid=""

[ -f "$stage_dir/done" ] || { echo "screenshots: harness did not finish cleanly" >&2; exit 1; }

expected=(grid.png loupe.png inspect-1to1.png compare-1to1.png similar-photos.png light-table.png)
for name in "${expected[@]}"; do
  src="$stage_dir/$name"
  dst="$out/$name"
  [ -f "$src" ] || { echo "screenshots: missing expected capture $name" >&2; exit 1; }
  sips -z 941 1600 "$src" --out "$dst" >/dev/null
  exiftool -all= -overwrite_original -q "$dst"
  if [ "$optimize" = "1" ]; then
    if command -v oxipng >/dev/null 2>&1; then
      oxipng -o 4 --strip all -q "$dst" || true
    elif command -v pngquant >/dev/null 2>&1; then
      pngquant --force --ext .png --quality=80-95 --skip-if-larger "$dst" >/dev/null 2>&1 || true
    fi
    exiftool -all= -overwrite_original -q "$dst"
  fi
  w=$(sips -g pixelWidth "$dst" | awk '/pixelWidth/{print $2}')
  h=$(sips -g pixelHeight "$dst" | awk '/pixelHeight/{print $2}')
  if [ "$w" != "1600" ] || [ "$h" != "941" ]; then
    echo "screenshots: $name has size ${w}x${h}, expected 1600x941" >&2
    exit 1
  fi
  leaked=$(exiftool -G0 -s -a "$dst" | grep -E '^\[(EXIF|GPS|XMP|IPTC|Photoshop|MakerNotes)\]' || true)
  if [ -n "$leaked" ]; then
    echo "screenshots: metadata leaked in $name:" >&2
    echo "$leaked" >&2
    exit 1
  fi
done

[ "$before" = "$(listing)" ] || { echo "screenshots: source folder changed during capture!" >&2; exit 1; }
echo "screenshots: wrote ${#expected[@]} verified PNGs (1600x941, metadata-free) to $out"
