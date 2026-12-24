#!/usr/bin/env bash
# Installs the release zips the way a site owner would, on a disposable WordPress + Joomla with
# YOOtheme Pro (dev/clean-install/compose.yml, ports 8462/8463), then smoke-tests:
#   - the plugin installs, is active/enabled and reports the release version;
#   - WordPress: transform mode rewrites a YOOtheme image to /cdn-cgi/image/…onerror=redirect,
#     cache mode gives the stable /yootheme/cache/…?src=… URL, the customizer field is in place;
#   - both: the origin fallback redirects (302) and a test-header page is private + Vary;
#   - no PHP fatal/warning/deprecation from the plugin in the web server log.
# The stack is created fresh and removed on exit, volumes included (KEEP=1 leaves it running).
# It never touches the shared sandbox. Joomla image rewriting itself is covered by
# tests/sandbox/run.sh and pilot/ (it needs builder content).
#
# Usage: bin/build.sh && dev/clean-install.sh
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
compose=(docker compose -f "$root/dev/clean-install/compose.yml")
version="$(tr -d '[:space:]' < "$root/VERSION")"
product=yoolab-edge-images-for-yootheme-pro
rc=0

log() { printf 'event=edge_images.clean_install.%s %s\n' "$1" "${2:-}"; }
check() { # check <name> <ok:0|1> <detail>
    if [[ "$2" == 1 ]]; then log pass "check='$1' $3"; else log fail "check='$1' $3"; rc=1; fi
}

for zip in "$root/dist/$product-wordpress-$version.zip" "$root/dist/$product-joomla-$version.zip"; do
    [[ -f "$zip" ]] || { log error "missing=$zip hint=run_bin/build.sh"; exit 2; }
done

# shellcheck disable=SC2329 # invoked by the EXIT trap
cleanup() {
    if [[ "${KEEP:-0}" != 1 ]]; then
        "${compose[@]}" --profile tools down -v --remove-orphans >/dev/null 2>&1 || true
        log teardown "volumes=removed"
    fi
}
trap cleanup EXIT

log start "version=$version"
taskset -c 0-7 "${compose[@]}" up -d --wait wp-db joomla-db >/dev/null 2>&1
taskset -c 0-7 "${compose[@]}" up -d wordpress joomla >/dev/null 2>&1

# --- WordPress --------------------------------------------------------------------------------
wp() { "${compose[@]}" run --rm -T wp-cli wp "$@" 2>/dev/null; }
for _ in $(seq 1 60); do wp core version >/dev/null && break; sleep 2; done
wp core install --url=http://localhost:8462 --title="Edge Images clean install" --admin_user=admin \
    --admin_password=clean-local-123 --admin_email=admin@example.test --skip-email >/dev/null
wp theme install /pkg/yootheme.zip --activate >/dev/null
wp rewrite structure '/%postname%/' --hard >/dev/null
wp plugin install "/pkg/dist/$product-wordpress-$version.zip" --activate >/dev/null
status="$(wp plugin get "$product" --field=status || true)"
pversion="$(wp plugin get "$product" --field=version || true)"
check "WP plugin installed from the zip" "$([[ $status == active && $pversion == "$version" ]] && echo 1 || echo 0)" "status=$status version=$pversion"

wp_mode() { wp eval "set_theme_mod('config', json_encode(['edge_images' => '$1']));" >/dev/null; }
# YOOtheme's own placeholder image: present on every install, readable by the source guard.
# shellcheck disable=SC2016 # PHP code: $ is expanded by PHP, not here.
img_url() { wp eval '$f = \YOOtheme\Path::relative("~", "~assets/images/element-image-placeholder.png");
    echo $f, "|", \YOOtheme\Url::to("image:/{$f}?thumbnail=300,200&type=webp,85&cachekey=clean1"), "\n";' || true; }

wp_mode on
IFS='|' read -r img url < <(img_url)
check "WP transform mode rewrites an image" "$([[ $url == */cdn-cgi/image/*onerror=redirect*/"$img" ]] && echo 1 || echo 0)" "url=$url"
wp_mode cache
IFS='|' read -r _ url < <(img_url)
check "WP cache mode gives a stable URL" "$([[ $url == */yootheme/cache/*\?src=* ]] && echo 1 || echo 0)" "url=${url:0:120}"
fields="$(wp eval '\YOOtheme\Event::emit("customizer.init"); echo implode(",", array_keys(\YOOtheme\app(\YOOtheme\Config::class)->get("customizer.panels.advanced.fields") ?: []));' || true)"
check "WP customizer field after Image URLs" "$([[ $fields == *image_urls,edge_images* ]] && echo 1 || echo 0)" "fields=…${fields##*image_urls}"
wp_mode test

read -r code loc < <(curl -s -o /dev/null -w '%{http_code} %{redirect_url}\n' "http://localhost:8462/cdn-cgi/image/width=300,onerror=redirect/$img")
check "WP origin fallback" "$([[ $code == 302 && $loc == */"$img" ]] && echo 1 || echo 0)" "code=$code location=$loc"
hdr="$(curl -s -o /dev/null -D - -H 'X-Edge-Images: 1' http://localhost:8462/ | tr -d '\r')"
check "WP test-header page is private" "$(grep -qi '^cache-control: private, no-store' <<<"$hdr" && grep -qi '^vary:.*x-edge-images' <<<"$hdr" && echo 1 || echo 0)" "$(grep -iE '^(cache-control|vary):' <<<"$hdr" | paste -sd' ')"

# --- Joomla -----------------------------------------------------------------------------------
jexec() { "${compose[@]}" exec -T "$@"; }
for _ in $(seq 1 90); do jexec joomla test -f configuration.php 2>/dev/null && break; sleep 2; done
jcli() { jexec -u www-data joomla php cli/joomla.php "$@"; }
prefix="$(jexec joomla php -r 'include "configuration.php"; echo (new JConfig)->dbprefix;')"
jsql() { jexec joomla-db mariadb -uapp -papp-local joomla -N -e "$1"; }

# Joomla's CLI rejects packages outside the site root: stage the zips in tmp/ first.
jexec -u www-data joomla cp /pkg/yootheme.zip tmp/yootheme.zip
jcli extension:install --path=tmp/yootheme.zip >/dev/null
jsql "UPDATE ${prefix}template_styles SET home = IF(template='yootheme', '1', '0') WHERE client_id = 0;"
jexec -u www-data joomla cp "/pkg/dist/$product-joomla-$version.zip" tmp/edge-images.zip
jcli extension:install --path=tmp/edge-images.zip >/dev/null
# A plugin installed from the CLI starts disabled, as from the admin installer.
jsql "UPDATE ${prefix}extensions SET enabled = 1 WHERE type = 'plugin' AND folder = 'system' AND element = 'edgeimages';"
row="$(jsql "SELECT enabled, JSON_UNQUOTE(JSON_EXTRACT(manifest_cache, '$.version')) FROM ${prefix}extensions WHERE folder = 'system' AND element = 'edgeimages';")"
check "Joomla plugin installed from the zip" "$([[ $row == "1"$'\t'"$version" ]] && echo 1 || echo 0)" "row='${row//$'\t'/ }'"

# The origin fallback needs URL rewriting (README); turn it on as a site owner would.
jexec -u www-data joomla cp htaccess.txt .htaccess
jcli config:set sef_rewrite=true >/dev/null
sleep 3 # opcache revalidate_freq: the new autoload map and config must be picked up
code="$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:8463/)"
check "Joomla home page renders" "$([[ $code == 200 ]] && echo 1 || echo 0)" "code=$code"
jimg=images/joomla_black.png
read -r code loc < <(curl -s -o /dev/null -w '%{http_code} %{redirect_url}\n' "http://127.0.0.1:8463/cdn-cgi/image/width=300,onerror=redirect/$jimg")
check "Joomla origin fallback" "$([[ $code == 302 && $loc == */"$jimg" ]] && echo 1 || echo 0)" "code=$code location=$loc"
hdr="$(curl -s -o /dev/null -D - -H 'X-Edge-Images: 1' http://127.0.0.1:8463/ | tr -d '\r')"
check "Joomla test-header page is private" "$(grep -qi '^cache-control:.*no-store' <<<"$hdr" && grep -qi '^vary:.*x-edge-images' <<<"$hdr" && echo 1 || echo 0)" "$(grep -iE '^(cache-control|vary):' <<<"$hdr" | paste -sd' ')"

# --- Logs -------------------------------------------------------------------------------------
errors="$("${compose[@]}" logs wordpress joomla 2>&1 | grep -E 'PHP (Fatal|Warning|Parse|Deprecated|Notice)' | grep -iE 'edge-images|edgeimages|yooedge' || true)"
check "No PHP errors from the plugin" "$([[ -z $errors ]] && echo 1 || echo 0)" "$(printf '%s' "$errors" | head -c 300)"
fallbacks="$("${compose[@]}" logs wordpress joomla 2>&1 | grep -c '"event":"origin_fallback"' || true)"
check "Fallback logged as structured JSON" "$([[ $fallbacks -ge 2 ]] && echo 1 || echo 0)" "lines=$fallbacks"

log finished "overall_rc=$rc"
exit "$rc"
