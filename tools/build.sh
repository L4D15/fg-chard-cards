#!/usr/bin/env bash
# Packages the extension as a .ext and, unless --no-deploy is given, copies it
# into the local Fantasy Grounds extensions folder so it can be tested.
#
#   tools/build.sh               build dist/<Name>.ext and deploy it
#   tools/build.sh --no-deploy   build only (what CI uses)
#
# The repo is the working copy; the FG extensions folder only ever receives
# the built package. Never clone the repo into the extensions folder: FG would
# load the working tree (Design/, Docs/, .git) as the extension.
#
# FG_EXTENSIONS overrides the target folder. The default is FG's stock data
# folder: ~/SmiteWorks/Fantasy Grounds on macOS, ~/.smiteworks/fgdata on
# Linux; on Windows (or a moved data folder) point it at
# <FG data folder>/extensions.
set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
deploy=true
for arg in "$@"; do
  case "$arg" in
    --no-deploy) deploy=false ;;
    -h|--help) sed -n '2,15p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown argument: $arg" >&2; exit 2 ;;
  esac
done

read_element() {
  grep -o "<$1>[^<]*</$1>" "$repo/extension.xml" | head -1 | sed "s/<[^>]*>//g;s/^[[:space:]]*//;s/[[:space:]]*\$//"
}
name=$(read_element name)
version=$(read_element version)
if [ -z "$name" ] || [ -z "$version" ]; then
  echo "extension.xml is missing <name> or <version>" >&2
  exit 1
fi
# Spaces in the manifest name are fine; spaces in a download URL are not.
slug=$(echo "$name" | tr ' ' '-')
# Deliberately UNVERSIONED: players drop it over the old copy, and the same
# name keeps releases/latest/download/<slug>.ext a stable permalink.
ext="$repo/dist/$slug.ext"

# Card themes (scripts/manager_chatcards_theme.lua): every theme must define
# each themed name of the default one under its own suffix, be loaded by
# extension.xml, have its option label and its colour table — a missing
# piece only shows in FG as a frameless card or unstyled text.
default_theme=parchment
theme_names() { grep -oE "<(framedef|font|icon) name=\"[^\"]+\"" "$1"; }
problems=0
for dir in "$repo"/graphics/themes/*/; do
  id=$(basename "$dir")
  xml="graphics/themes/$id/theme.xml"
  complain() { echo "Theme '$id': $*" >&2; problems=$((problems + 1)); }
  [ -f "$repo/$xml" ] || { complain "missing $xml"; continue; }
  grep -q "source=\"$xml\"" "$repo/extension.xml" || complain "extension.xml does not include $xml"
  grep -q "name=\"option_val_cctheme_$id\"" "$repo/common/strings_chatcards.xml" \
    || complain "no option_val_cctheme_$id string in common/strings_chatcards.xml"
  grep -qE "^[[:space:]]$id = \{" "$repo/scripts/manager_chatcards_theme.lua" \
    || complain "no colour table in scripts/manager_chatcards_theme.lua"
  [ "$id" = "$default_theme" ] && continue
  missing=$(comm -23 \
    <(theme_names "$repo/graphics/themes/$default_theme/theme.xml" | sed -E "s/\"$/__$id\"/" | LC_ALL=C sort) \
    <(theme_names "$repo/$xml" | LC_ALL=C sort))
  [ -z "$missing" ] || complain "missing $(echo "$missing" | sed -E 's/.*name="([^"]+)"/\1/' | tr '\n' ' ')"
  # Every bitmap the theme points at must exist.
  for f in $(grep -oE 'file="graphics/[^"]+"' "$repo/$xml" | sed -E 's/file="(.*)"/\1/'); do
    [ -f "$repo/$f" ] || complain "missing file $f"
  done
done
if [ "$problems" -gt 0 ]; then
  echo "Theme check failed ($problems problem(s))." >&2
  exit 1
fi

# Runtime files only: the manifest, plus every directory it reaches through
# <includefile> and <script>, and LICENSE (the MIT notice travels with every
# copy; the fonts' own licences sit next to them in graphics/fonts/).
# Design/, Docs/ and the markdown are repo documentation and never loaded by
# the ruleset.
runtime=(extension.xml LICENSE common desktop graphics scripts)

staging=$(mktemp -d)
trap 'rm -rf "$staging"' EXIT
for item in "${runtime[@]}"; do
  cp -R "$repo/$item" "$staging/"
done
# Affinity sources, Python caches and Finder droppings live alongside the
# exported PNGs but mean nothing to FG. -depth so the directory removals do
# not yank the ground from under find's own descent.
find "$staging" -depth \( -name '*.af' -o -name '.DS_Store' -o -name '__pycache__' \) -exec rm -rf {} +

mkdir -p "$repo/dist"
rm -f "$ext"
# An .ext is a plain zip with extension.xml at its ROOT — no wrapper
# directory, or the launcher will not see the extension.
( cd "$staging" && zip -q -r -X "$ext" "${runtime[@]}" )
echo "Built $name $version -> ${ext#"$repo/"}"

# For CI: expose what the release step needs.
if [ -n "${GITHUB_OUTPUT:-}" ]; then
  {
    echo "name=$name"
    echo "version=$version"
    echo "tag=v$version"
    echo "file=dist/$slug.ext"
  } >> "$GITHUB_OUTPUT"
fi

$deploy || exit 0

case "$(uname -s)" in
  Darwin) default_target="$HOME/SmiteWorks/Fantasy Grounds/extensions" ;;
  *) default_target="$HOME/.smiteworks/fgdata/extensions" ;;
esac
target="${FG_EXTENSIONS:-$default_target}"
if [ ! -d "$target" ]; then
  echo "FG extensions folder not found: $target (set FG_EXTENSIONS)" >&2
  exit 1
fi
# A same-named folder next to the .ext would load twice / shadow the package
# — typically a leftover clone of this repo.
if [ -e "$target/$slug" ]; then
  echo "Refusing to deploy: '$target/$slug' exists and would clash with $slug.ext." >&2
  echo "Remove it (if it is an old clone of this repo, check it has nothing unpushed first)." >&2
  exit 1
fi
cp "$ext" "$target/$slug.ext"
echo "Deployed -> $target/$slug.ext (reload the campaign or /reload in FG)"
