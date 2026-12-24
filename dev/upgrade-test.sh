#!/usr/bin/env bash
# Upgrade test: installs the published release FROM (default 0.3.1, downloaded from GitHub and
# checked against its SHA256SUMS) on a disposable WordPress + Joomla with YOOtheme Pro, then
# upgrades to dist/<VERSION> through each CMS's own installer, the way a site owner would. Checks:
#   - before and after: version, active/enabled, transform URLs on a builder page (Test header);
#   - after: the setting survived, the quota estimate records a page view, and the web server
#     runs the NEW code: a throwaway probe served by the web server loads the plugin's autoloader
#     and evaluates NEW_CHECK, a PHP expression true only with the new release (an opcache
#     holding the old code would answer false). Update its default with each release;
#   - no PHP fatal/warning/deprecation from the plugin.
# Uses the dev/clean-install stack (ports 8462/8463); created fresh and removed on exit, volumes
# included (KEEP=1 leaves it running). Never touches the shared sandbox.
#
# Usage: bin/build.sh && dev/upgrade-test.sh   (FROM=0.3.1 by default)
# WordPress: up to 0.3.1 the plugin had another folder (FROM_PRODUCT), so the new copy is installed next
# to the old one, must wait while that one is active, and takes over once it is deleted.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
compose=(docker compose -f "$root/dev/clean-install/compose.yml")
product=yoolab-edge-images-for-yootheme-pro
repo="${REPO:-yoolab-dev/yoolab-edge-images-for-yootheme-pro}"
from="${FROM:-0.3.1}"
# Name of the release files and of the WordPress folder in FROM.
from_product="${FROM_PRODUCT:-edge-images-for-yootheme-pro}"
# ThemeVersion (the YOOtheme version lock) does not exist up to 0.3.1.
new_check="${NEW_CHECK:-class_exists('YooEdge\\\\ThemeVersion')}"
to="$(tr -d '[:space:]' < "$root/VERSION")"
# probe_php <autoload path relative to the web root>: PHP for a throwaway web probe.
probe_php() {
    printf '<?php require __DIR__ . "/%s"; echo (%s) ? "new" : "old";\n' "$1" "$new_check"
}
old="$root/dist/upgrade-from"
rc=0

log() { printf 'event=edge_images.upgrade.%s %s\n' "$1" "${2:-}"; }
check() { # check <name> <ok:0|1> <detail>
    if [[ "$2" == 1 ]]; then log pass "check='$1' $3"; else log fail "check='$1' $3"; rc=1; fi
}
count() { { grep -oE "$1" <<<"$2" || true; } | wc -l; }

for zip in "$root/dist/$product-wordpress-$to.zip" "$root/dist/$product-joomla-$to.zip"; do
    [[ -f "$zip" ]] || { log error "missing=$zip hint=run_bin/build.sh"; exit 2; }
done
rm -rf "$old" && mkdir -p "$old"
gh release download "v$from" --repo "$repo" --dir "$old" >/dev/null
(cd "$old" && sha256sum --quiet -c SHA256SUMS) || { log error "release v$from does not match its SHA256SUMS"; exit 2; }

# shellcheck disable=SC2329 # invoked by the EXIT trap
cleanup() {
    if [[ "${KEEP:-0}" != 1 ]]; then
        "${compose[@]}" --profile tools down -v --remove-orphans >/dev/null 2>&1 || true
        log teardown "volumes=removed"
    fi
}
trap cleanup EXIT

log start "from=$from to=$to"
taskset -c 0-7 "${compose[@]}" up -d --wait wp-db joomla-db >/dev/null 2>&1
taskset -c 0-7 "${compose[@]}" up -d wordpress joomla >/dev/null 2>&1

# --- WordPress --------------------------------------------------------------------------------
wp() { "${compose[@]}" run --rm -T wp-cli wp "$@" 2>/dev/null; }
wrun() { "${compose[@]}" exec -T wordpress "$@"; }
for _ in $(seq 1 60); do wp core version >/dev/null && break; sleep 2; done
wp core install --url=http://localhost:8462 --title="Edge Images upgrade" --admin_user=admin \
    --admin_password=clean-local-123 --admin_email=admin@example.test --skip-email >/dev/null
wp theme install /pkg/yootheme.zip --activate >/dev/null
wp rewrite structure '/%postname%/' --hard >/dev/null
wp plugin install "/pkg/dist/upgrade-from/$from_product-wordpress-$from.zip" --activate >/dev/null
wp eval "set_theme_mod('config', json_encode(['edge_images' => 'test']));" >/dev/null
layout='<!-- {"type":"layout","children":[{"type":"section","children":[{"type":"row","children":[{"type":"column","children":[{"type":"image","props":{"image":"wp-content/themes/yootheme/assets/images/element-image-placeholder.png","image_width":300,"image_height":200}}]}]}]}]} -->'
page_id="$(wp post create --post_type=page --post_status=publish --post_title='Edge upgrade' --post_content="$layout" --porcelain)"
wurl="$(wp eval "echo get_permalink($page_id);")" # ?page_id= would answer 301 with permalinks on
wusage=/var/www/html/wp-content/uploads/yootheme/edge-images

check "WP $from installed" "$([[ $(wp plugin get "$from_product" --field=version) == "$from" ]] && echo 1 || echo 0)" "url=$wurl"
check "WP $from rewrites with the test header" "$([[ $(count '/cdn-cgi/image/' "$(curl -s -H 'X-Edge-Images: 1' "$wurl")") -gt 0 ]] && echo 1 || echo 0)" "builder image → /cdn-cgi/image/"

wp plugin install "/pkg/dist/$product-wordpress-$to.zip" --force --activate >/dev/null
if [[ "$from_product" != "$product" ]]; then
    # shellcheck disable=SC2016 # PHP code: $ is expanded by PHP, not here.
    notice="$(wp --user=admin eval 'do_action("admin_notices");' || true)"
    code="$(curl -s -o /dev/null -w '%{http_code}' "$wurl")"
    check "WP new copy waits while the old one is active" "$([[ $notice == *"this copy waits"* && $code == 200 ]] && echo 1 || echo 0)" "code=$code"
    wp plugin deactivate "$from_product" >/dev/null
    wp plugin delete "$from_product" >/dev/null
    notice="$(wp --user=admin eval 'do_action("admin_notices");' || true)"
    check "WP old copy deleted, notice gone" "$([[ $notice != *"this copy waits"* ]] && ! wp plugin is-installed "$from_product" && echo 1 || echo 0)" ""
fi
status="$(wp plugin get "$product" --field=status)"; version="$(wp plugin get "$product" --field=version)"
check "WP new version active" "$([[ $status == active && $version == "$to" ]] && echo 1 || echo 0)" "status=$status version=$version"
mode="$(wp eval 'echo json_decode((string) get_theme_mod("config"), true)["edge_images"] ?? "";')"
check "WP setting kept" "$([[ $mode == test ]] && echo 1 || echo 0)" "edge_images=$mode"
curl -s -o /dev/null "$wurl"
keys="$(wrun sh -c "cat $wusage/usage-*.txt 2>/dev/null | grep -cE '^[0-9a-f]{12}\$' || true")"
check "WP quota estimate records a page view" "$([[ $keys -gt 0 ]] && echo 1 || echo 0)" "keys after one page view: $keys"
probe_php "wp-content/plugins/$product/vendor/autoload.php" | wrun sh -c 'cat > /var/www/html/edge-probe.php'
code="$(curl -s http://127.0.0.1:8462/edge-probe.php)"; wrun rm -f /var/www/html/edge-probe.php
check "WP web runs the $to code" "$([[ $code == new ]] && echo 1 || echo 0)" "probe: $code"
check "WP $to rewrites with the test header" "$([[ $(count '/cdn-cgi/image/' "$(curl -s -H 'X-Edge-Images: 1' "$wurl")") -gt 0 ]] && echo 1 || echo 0)" ""

# --- Joomla -----------------------------------------------------------------------------------
jrun() { "${compose[@]}" exec -T "$@"; }
for _ in $(seq 1 90); do jrun joomla test -f configuration.php 2>/dev/null && break; sleep 2; done
jcli() { jrun -u www-data joomla php cli/joomla.php "$@"; }
prefix="$(jrun joomla php -r 'include "configuration.php"; echo (new JConfig)->dbprefix;')"
jsql() { jrun joomla-db mariadb -uapp -papp-local joomla -N -e "$1"; }
jversion() { jsql "SELECT CONCAT(enabled, ' ', JSON_UNQUOTE(JSON_EXTRACT(manifest_cache, '$.version'))) FROM ${prefix}extensions WHERE folder = 'system' AND element = 'edgeimages';"; }

jrun -u www-data joomla cp /pkg/yootheme.zip tmp/yootheme.zip
jcli extension:install --path=tmp/yootheme.zip >/dev/null
jsql "UPDATE ${prefix}template_styles SET home = IF(template='yootheme', '1', '0') WHERE client_id = 0;"
jrun -u www-data joomla cp "/pkg/dist/upgrade-from/$from_product-joomla-$from.zip" tmp/edge-old.zip
jcli extension:install --path=tmp/edge-old.zip >/dev/null
jsql "UPDATE ${prefix}extensions SET enabled = 1 WHERE type = 'plugin' AND folder = 'system' AND element = 'edgeimages';"
# Setting "test" in the default YOOtheme style, and a builder article with one image.
# shellcheck disable=SC2016 # PHP code: $ is expanded by PHP, not here.
jrun -e PREFIX="$prefix" joomla php -r '
    require "configuration.php"; $j = new JConfig(); $p = getenv("PREFIX");
    $db = new PDO("mysql:host={$j->host};dbname={$j->db}", $j->user, $j->password);
    $row = $db->query("SELECT id, params FROM {$p}template_styles WHERE template=\"yootheme\" AND client_id=0 AND home=\"1\"")->fetch();
    $params = json_decode($row["params"] ?: "{}", true) ?: [];
    $params["config"] = json_encode(["edge_images" => "test"]);
    $db->prepare("UPDATE {$p}template_styles SET params=? WHERE id=?")->execute([json_encode($params), $row["id"]]);
    $layout = "<!-- " . json_encode(["type" => "layout", "children" => [["type" => "section", "children" => [["type" => "row", "children" => [["type" => "column", "children" => [["type" => "image", "props" => ["image" => "images/headers/blue-flower.jpg", "image_width" => 600, "image_height" => 400]]]]]]]]]], JSON_UNESCAPED_SLASHES) . " -->";
    $now = gmdate("Y-m-d H:i:s");
    $db->prepare("INSERT INTO {$p}content (title, alias, introtext, `fulltext`, state, catid, created, created_by, modified, publish_up, images, urls, attribs, metakey, metadesc, metadata, access, language, version)
        VALUES (\"Edge upgrade\", \"edge-upgrade\", \"<p>Edge upgrade.</p>\", ?, 1, 2, ?, 0, ?, ?, \"{}\", \"{}\", \"{}\", \"\", \"\", \"{}\", 1, \"*\", 1)")->execute([$layout, $now, $now, $now]);'
article="$(jsql "SELECT id FROM ${prefix}content WHERE alias = 'edge-upgrade';")"
jurl="http://127.0.0.1:8463/index.php?option=com_content&view=article&catid=2&id=$article"
jusage=/var/www/html/media/yootheme/edge-images
sleep 3 # opcache revalidate_freq after the CLI installs

check "Joomla $from installed" "$([[ $(jversion) == "1 $from" ]] && echo 1 || echo 0)" "url=$jurl"
check "Joomla $from rewrites with the test header" "$([[ $(count '/cdn-cgi/image/' "$(curl -s -H 'X-Edge-Images: 1' "$jurl")") -gt 0 ]] && echo 1 || echo 0)" "builder image → /cdn-cgi/image/"

jrun -u www-data joomla cp "/pkg/dist/$product-joomla-$to.zip" tmp/edge-new.zip
jcli extension:install --path=tmp/edge-new.zip >/dev/null
sleep 3
check "Joomla upgraded in place, still enabled" "$([[ $(jversion) == "1 $to" ]] && echo 1 || echo 0)" "row='$(jversion)'"
cfg="$(jsql "SELECT JSON_UNQUOTE(JSON_EXTRACT(params, '$.config')) FROM ${prefix}template_styles WHERE template='yootheme' AND client_id=0 AND home='1';")"
check "Joomla setting kept" "$([[ $cfg == *'"edge_images":"test"'* ]] && echo 1 || echo 0)" "config=$cfg"
curl -s -o /dev/null "$jurl"
keys="$(jrun joomla sh -c "cat $jusage/usage-*.txt 2>/dev/null | grep -cE '^[0-9a-f]{12}\$' || true")"
check "Joomla quota estimate records a page view" "$([[ $keys -gt 0 ]] && echo 1 || echo 0)" "keys after one page view: $keys"
probe_php plugins/system/edgeimages/vendor/autoload.php | jrun joomla sh -c 'cat > /var/www/html/edge-probe.php'
code="$(curl -s http://127.0.0.1:8463/edge-probe.php)"; jrun joomla rm -f /var/www/html/edge-probe.php
check "Joomla web runs the $to code" "$([[ $code == new ]] && echo 1 || echo 0)" "probe: $code"
check "Joomla $to rewrites with the test header" "$([[ $(count '/cdn-cgi/image/' "$(curl -s -H 'X-Edge-Images: 1' "$jurl")") -gt 0 ]] && echo 1 || echo 0)" ""

# --- Logs -------------------------------------------------------------------------------------
errors="$("${compose[@]}" logs wordpress joomla 2>&1 | grep -E 'PHP (Fatal|Warning|Parse|Deprecated|Notice)' | grep -iE 'edge-images|edgeimages|yooedge' || true)"
check "No PHP errors from the plugin" "$([[ -z $errors ]] && echo 1 || echo 0)" "$(printf '%s' "$errors" | head -c 300)"

log finished "overall_rc=$rc"
exit "$rc"
