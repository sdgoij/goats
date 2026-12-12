#!/usr/bin/env sh
#
# Package the browser build: export the Godot client into `<out>/client/` and
# put the shell page beside it at `<out>/index.html` (`godot/WEB.md`).
#
#   GODOT=/path/to/Godot sh godot/tools/package_web.sh [out]
#
# The engine is `godot-bin.sh`'s to find (`GODOT_BIN`, or `godot` on `PATH`); `GODOT` is this
# script's own older name for the override and still works.
#
# `out` defaults to `target/godot-web`. The shell (`godot/web/index.html`) is
# plain, dependency-free HTML: it frames the client at a 16:9 stage, offers a
# client switcher, and holds the mod editor's place in the page. The reference
# client, when its browser build exists, goes under `<out>/reference/`.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
godot_dir=$root/godot
out=${1:-$root/target/godot-web}
if [ -n "${GODOT:-}" ] && [ -z "${GODOT_BIN:-}" ]; then
    GODOT_BIN=$GODOT
    export GODOT_BIN
fi
godot=$(sh "$here/godot-bin.sh") || exit 1

# A build stamp for cache busting (`?v=`). A normal reload revalidates the shell
# but not the `.pck` underneath it, so the stamp is written into the shell's
# client URLs and into the export's `mainPack` URL.
stamp=$(date +%Y%m%d%H%M%S)

if [ ! -f "$godot_dir/addons/goats_godot/bin/web/goats_godot.wasm" ]; then
    echo "package_web.sh: no web extension yet -- run godot/tools/build_web.sh first" >&2
    exit 1
fi

mkdir -p "$out/client"
# Godot resolves a relative output path against `--path`, not the caller's cwd,
# so make `out` absolute before handing the file path over.
out=$(CDPATH= cd -- "$out" && pwd)

# The two mods the desktop release carries, staged as zips for the export's
# `bundled_mods/*` include filter. A zip is what keeps the mod's raw bytes
# (`mod.js`, a `.glb`, `.mp3`): Godot imports a raw media file into its own
# resource, so the loader would otherwise never see the file the manifest names.
# `mods.gd` reads these back with `ZIPReader` on boot.
stage=$godot_dir/bundled_mods
rm -rf "$stage"
mkdir -p "$stage"
trap 'rm -rf "$stage"' EXIT INT TERM
python_bin=""
for candidate in "${PYTHON:-}" python3 python py; do
    [ -n "$candidate" ] || continue
    if "$candidate" -c 'import shutil' >/dev/null 2>&1; then
        python_bin=$candidate
        break
    fi
done
if [ -z "$python_bin" ]; then
    echo "package_web.sh: need python3 (or python/py) with shutil for the bundled mod zips" >&2
    exit 1
fi
for mod in birds fatguy; do
    if [ ! -d "$root/mods/$mod" ]; then
        echo "package_web.sh: missing $root/mods/$mod" >&2
        exit 1
    fi
    "$python_bin" -c 'import shutil,sys; shutil.make_archive(sys.argv[1], "zip", sys.argv[2])' \
        "$stage/$mod" "$root/mods/$mod"
    if [ ! -f "$stage/$mod.zip" ]; then
        echo "package_web.sh: $mod.zip was not created" >&2
        exit 1
    fi
done

# Godot wants a host path; MSYS/Git Bash paths (`/c/...`) are not it.
case "$(uname -s)" in
    MINGW*|MSYS*|CYGWIN*)
        godot_path=$(cygpath -m "$godot_dir")
        out_html=$(cygpath -m "$out/client/index.html")
        ;;
    *)
        godot_path=$godot_dir
        out_html=$out/client/index.html
        ;;
esac

# Godot does not create the output directory; `mkdir` above did. This writes
# index.html, index.js, index.wasm, index.side.wasm, index.pck and the
# extension into `client/`.
echo "package_web.sh: exporting Web -> $out/client/"
"$godot" --headless --path "$godot_path" --export-release "Web" "$out_html"

# The exporter writes `mainPack` only when the preset names one, so add it here:
# the pack is the file that changes on every content rebuild, and a query on it
# is what makes a plain reload see the new content (the engine fetches the URL
# and mounts it at the same name in its virtual FS, so `--main-pack` still
# resolves).
if grep -q 'const GODOT_CONFIG = {' "$out/client/index.html"; then
    # A temp file and a move rather than `sed -i`: BSD sed's `-i` takes the
    # backup extension as its argument, and CI's GNU sed would read the script
    # as the extension. Both accept this.
    sed "s|const GODOT_CONFIG = {|const GODOT_CONFIG = {\"mainPack\":\"index.pck?v=$stamp\",|" "$out/client/index.html" > "$out/client/index.html.tmp" \
        && mv "$out/client/index.html.tmp" "$out/client/index.html"
else
    echo "package_web.sh: unexpected export shell; cannot stamp the pack URL" >&2
    exit 1
fi

# The extension the shell boots the engine with. It cannot ride along inside
# `client/` for that page: Emscripten registers a dynamic library under the exact
# URL it was given, and the engine `dlopen`s the descriptor's basename
# (`goats_godot.wasm`), so a path would not resolve. It also cannot be preloaded
# instead of named -- the engine would compile it synchronously, and browsers
# refuse that above 8 MB on the main thread (`godot/web/index.html`). So the
# shell's root gets its own copy, alongside the exported page's.
if [ -f "$out/client/goats_godot.wasm" ]; then
    cp "$out/client/goats_godot.wasm" "$out/goats_godot.wasm"
else
    echo "package_web.sh: no client/goats_godot.wasm -- the Godot client will not boot" >&2
fi

cp "$godot_dir/web/index.html" "$out/index.html"
# The shell's client URLs carry the same stamp, so a rebuilt client is a new URL
# and the browser does not hand back yesterday's module.
sed "s/__BUILD__/$stamp/g" "$out/index.html" > "$out/index.html.tmp" \
    && mv "$out/index.html.tmp" "$out/index.html"
echo "package_web.sh: shell -> $out/index.html ($stamp)"

# The raylib client's own browser build (`web/build.sh client`). It is a
# separate build from the Godot one, so a Godot-only package simply omits it;
# the shell's HEAD probe then leaves the switcher's Reference option disabled.
reference=$root/web/dist
if [ -f "$reference/index.html" ] && [ -f "$reference/goats.js" ] && [ -f "$reference/goats.wasm" ] && [ -f "$reference/goats.data" ]; then
    rm -rf "$out/reference"
    mkdir -p "$out/reference"
    cp "$reference"/* "$out/reference/"
    echo "package_web.sh: reference -> $out/reference/"
else
    rm -rf "$out/reference"
    echo "package_web.sh: no complete reference build in web/dist (run web/build.sh client; goats.data carries the mods)"
fi
echo "package_web.sh: serve it with, e.g., python -m http.server 8000 --directory $out"
