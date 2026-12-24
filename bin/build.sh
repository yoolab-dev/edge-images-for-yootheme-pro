#!/usr/bin/env bash
# Builds installable packages into dist/:
#   yoolab-edge-images-for-yootheme-pro-wordpress-<version>.zip  (folder yoolab-edge-images-for-yootheme-pro/ inside)
#   yoolab-edge-images-for-yootheme-pro-joomla-<version>.zip     (manifest at the zip root, as Joomla expects)
#   yoolab-edge-images-for-yootheme-pro-joomla-update.xml        (Joomla update feed: attach it to every release)
#   SHA256SUMS                                             (target "all")
# Reproducible: dates and file times come from the last commit and entries are sorted, so the
# same commit gives the same zip bytes.
#
# Usage: bin/build.sh [wordpress|joomla|all] [version]   (default: all, the VERSION file)
set -euo pipefail
# zip stores local time: pin the zone so every machine writes the same bytes.
export TZ=UTC

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
target="${1:-all}"
version="${2:-$(tr -d '[:space:]' < "$root/VERSION")}"
# File times come from the last commit (SOURCE_DATE_EPOCH convention): the same commit gives the
# same bytes, and each release gets new times, so PHP's opcache (which compares mtimes) never keeps
# running the previous version after an update. A tree with uncommitted changes uses "now".
if epoch="$(git -C "$root" log -1 --format=%ct 2>/dev/null)" && [[ -z "$(git -C "$root" status --porcelain 2>/dev/null)" ]]; then
    :
else
    epoch="$(date -u +%s)"
fi
epoch="${SOURCE_DATE_EPOCH:-$epoch}"
date="$(date -u -d "@$epoch" +%Y-%m-%d)"
dist="$root/dist"
product="yoolab-edge-images-for-yootheme-pro"

if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$ ]]; then
    echo "build: invalid version '$version'" >&2
    exit 2
fi

# stage <cms> <folder>: copies the plugin files and installs the runtime autoloader.
stage() {
    local cms="$1" folder="$2"
    local dir="$dist/$cms/$folder"

    rm -rf "$dir"
    mkdir -p "$dir/modules"
    cp -R "$root/modules/yooedge" "$dir/modules/"
    cp "$root/composer.json" "$root/composer.lock" "$root/LICENSE" "$root/NOTICE" "$dir/"
    cp -R "$root/build/$cms/." "$dir/"
    while IFS= read -r -d '' file; do
        sed -i -e "s/{{VERSION}}/$version/g" -e "s/{{DATE}}/$date/g" "$file"
    done < <(grep -rlZ '{{VERSION}}\|{{DATE}}' "$dir" --include='*.php' --include='*.xml' --include='*.txt' || true)

    # No runtime dependencies: this only writes vendor/autoload.php for the plugin's classes.
    (cd "$dir" && taskset -c 0-7 composer install --no-dev --no-plugins --no-scripts \
        --optimize-autoloader --classmap-authoritative --no-interaction --quiet)
    # composer.json stays: it documents vendor/ (WordPress Plugin Check asks for it).
    rm "$dir/composer.lock"

    local zip="$dist/$product-$cms-$version.zip"
    rm -f "$zip"
    find "$dir" -exec touch -h -d "@$epoch" {} +
    if [[ "$cms" == joomla ]]; then
        (cd "$dir" && find . -mindepth 1 -printf '%P\n' | LC_ALL=C sort | zip -qX "$zip" -@)
    else
        (cd "$dist/$cms" && find "$folder" -print | LC_ALL=C sort | zip -qX "$zip" -@)
    fi
    echo "build: $zip"
}

# update_xml: the Joomla update feed for this version (manifest <updateservers>). The PHP minimum
# matches build/joomla/script.php.
update_xml() {
    local zip="$product-joomla-$version.zip" repo="https://github.com/yoolab-dev/$product" sha
    sha="$(sha512sum "$dist/$zip" | cut -d' ' -f1)"
    cat >"$dist/$product-joomla-update.xml" <<XML
<?xml version="1.0" encoding="utf-8"?>
<updates>
    <update>
        <name>System - Yoolab Edge Images for YOOtheme Pro</name>
        <description>Yoolab Edge Images for YOOtheme Pro $version</description>
        <element>edgeimages</element>
        <type>plugin</type>
        <folder>system</folder>
        <client>site</client>
        <version>$version</version>
        <infourl title="Release notes">$repo/releases/tag/v$version</infourl>
        <downloads>
            <downloadurl type="full" format="zip">$repo/releases/download/v$version/$zip</downloadurl>
        </downloads>
        <sha512>$sha</sha512>
        <targetplatform name="joomla" version="(5\.4|6\.\d)"/>
        <php_minimum>8.3</php_minimum>
    </update>
</updates>
XML
    echo "build: $dist/$product-joomla-update.xml"
}

case "$target" in
    wordpress) stage wordpress "$product" ;;
    joomla)
        stage joomla edgeimages
        update_xml
        ;;
    all)
        stage wordpress "$product"
        stage joomla edgeimages
        update_xml
        (cd "$dist" && sha256sum "$product"-*-"$version".zip "$product-joomla-update.xml" > SHA256SUMS)
        echo "build: $dist/SHA256SUMS"
        ;;
    *)
        echo "build: unknown target '$target' (wordpress|joomla|all)" >&2
        exit 2
        ;;
esac
