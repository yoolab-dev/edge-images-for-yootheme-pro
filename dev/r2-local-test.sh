#!/usr/bin/env bash
# R2 mode, end to end on a disposable WordPress + Joomla with YOOtheme Pro, WITHOUT a real bucket:
# dev/r2-fake/bootstrap.php replaces the HTTP transport with a fake R2 that checks each signed PUT
# (SigV4 header shape, payload hash) and stores it. Checks, per CMS, on a builder page:
#   1. first render: local cache URLs (nothing generated or uploaded yet);
#   2. fetching an image URL generates the variant, and it is uploaded after the response;
#   3. next render: every variant is served from the bucket's public URL;
#   4. variants that exist only locally are uploaded after a page render, then served from R2;
#   5. on a YOOtheme Pro version below the minimum the plugin stays inactive;
#   6. a failing R2 (403) pauses uploads, logs once, and URLs stay local.
# Deviation from production: no real R2 or custom domain (the signature itself is tested against
# the AWS CLI in tests/Unit/SigV4Test.php), no Cloudflare in front. Uses the dev/clean-install
# stack (ports 8462/8463); created fresh and removed on exit (KEEP=1 leaves it running).
#
# Usage: bin/build.sh && dev/r2-local-test.sh
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
compose=(docker compose -f "$root/dev/clean-install/compose.yml")
product=yoolab-edge-images-for-yootheme-pro
version="$(tr -d '[:space:]' < "$root/VERSION")"
public=https://img.r2.test/yootheme-cache/
rc=0

log() { printf 'event=edge_images.r2_local.%s %s\n' "$1" "${2:-}"; }
check() { # check <name> <ok:0|1> <detail>
    if [[ "$2" == 1 ]]; then log pass "check='$1' $3"; else log fail "check='$1' $3"; rc=1; fi
}
count() { { grep -oE "$1" <<<"$2" || true; } | wc -l; }
# local_urls <html> <base>: unique local variant URLs, HTML-unescaped and absolute.
local_urls() {
    { grep -oE '(https?://[^" ]+)?/[^" ]*/yootheme/cache/[^" ]+' <<<"$1" || true; } \
        | sed -e 's/&amp;/\&/g' -e 's/,$//' | sed -E "s#^/#$2/#" | sort -u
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

# run_scenario <cms> <service> <web root> <page url> <base url> <usage dir> <cache dir> <theme dir>
run_scenario() {
    local cms="$1" svc="$2" web="$3" page="$4" base="$5" usage="$6" html urls n url code
    sh_in() { "${compose[@]}" exec -T -u www-data "$svc" sh -c "$1"; }

    html="$(curl -sL "$page")"
    mapfile -t urls < <(local_urls "$html" "$base")
    check "$cms first render uses local cache URLs" "$([[ ${#urls[@]} -gt 0 && $(count "$public" "$html") == 0 ]] && echo 1 || echo 0)" "local=${#urls[@]}"

    for url in "${urls[@]}"; do curl -s -o /dev/null "$url"; done
    sleep 1 # the upload runs after the response
    n="$(sh_in "find $web/fake-r2/objects -type f 2>/dev/null | wc -l")"
    check "$cms generated variants are uploaded" "$([[ $n -ge ${#urls[@]} ]] && echo 1 || echo 0)" "objects=$n"
    # shellcheck disable=SC2016 # expanded by the container shell
    code="$(sh_in 'cd '"$web"'/fake-r2/objects/yootheme-cache && for f in */*; do cmp -s "$f" '"$web"'/'"$7"'/"$f" || echo "differs: $f"; done')"
    check "$cms uploaded bytes match the local variant" "$([[ -z $code ]] && echo 1 || echo 0)" "${code:0:200}"
    code="$(sh_in "grep -c ' immutable' $web/fake-r2/requests.log; grep -vc '^200 PUT yootheme-cache/[0-9a-f][0-9a-f]/.* image/' $web/fake-r2/requests.log || true" | paste -sd' ')"
    check "$cms PUTs are signed, typed and immutable" "$([[ $code == "$n 0" ]] && echo 1 || echo 0)" "immutable,other=$code"

    html="$(curl -sL "$page")"
    check "$cms next render serves every variant from R2" "$([[ $(count "$public" "$html") -gt 0 && -z $(local_urls "$html" "$base") ]] && echo 1 || echo 0)" "r2_urls=$(count "$public" "$html")"

    # Variants that exist only locally (e.g. generated before R2 mode was on).
    sh_in "rm -rf $web/$usage/r2-* $web/fake-r2"
    html="$(curl -sL "$page")"
    sleep 1
    n="$(sh_in "find $web/fake-r2/objects -type f 2>/dev/null | wc -l")"
    check "$cms local-only variants are uploaded after a page render" "$([[ $(count "$public" "$html") == 0 && $n -gt 0 ]] && echo 1 || echo 0)" "objects=$n"
    html="$(curl -sL "$page")"
    check "$cms then served from R2" "$([[ $(count "$public" "$html") -gt 0 && -z $(local_urls "$html" "$base") ]] && echo 1 || echo 0)" ""

    # Below the minimum YOOtheme Pro version the plugin stays inactive (ThemeVersion::MINIMUM).
    sh_in "sed -i.edge \"s/'version' => '5\.[0-9.]*'/'version' => '5.0.59'/\" $web/$8/config.php"
    code="$(sh_in "grep -c \"'version' => '5.0.59'\" $web/$8/config.php || true")"
    sleep 3 # opcache revalidate_freq
    html="$(curl -sL "$page")"
    check "$cms stays inactive on YOOtheme Pro 5.0.59" "$([[ $code == 1 && $(count "$public" "$html") == 0 && $(count '/yootheme/cache/' "$html") -gt 0 ]] && echo 1 || echo 0)" "patched=$code r2_urls=$(count "$public" "$html")"
    sh_in "mv $web/$8/config.php.edge $web/$8/config.php && touch $web/$8/config.php"
    sleep 3
    html="$(curl -sL "$page")"
    check "$cms active again on the supported version" "$([[ $(count "$public" "$html") -gt 0 ]] && echo 1 || echo 0)" "r2_urls=$(count "$public" "$html")"

    # R2 refuses: one PUT, a pause, a log line, local URLs.
    sh_in "rm -rf $web/$usage/r2-* $web/fake-r2 && mkdir -p $web/fake-r2 && touch $web/fake-r2/fail"
    curl -sL -o /dev/null "$page"; sleep 1
    html="$(curl -sL "$page")"; sleep 1
    n="$(sh_in "wc -l < $web/fake-r2/requests.log")"
    code="$(sh_in "ls $web/$usage/r2-*/paused 2>/dev/null | wc -l")"
    check "$cms a failing R2 pauses uploads, URLs stay local" "$([[ $n == 1 && $code == 1 && $(count "$public" "$html") == 0 ]] && echo 1 || echo 0)" "puts=$n paused=$code"
    sh_in "rm -rf $web/fake-r2"
}

# --- WordPress --------------------------------------------------------------------------------
wp() { "${compose[@]}" run --rm -T wp-cli wp "$@" 2>/dev/null; }
for _ in $(seq 1 60); do wp core version >/dev/null && break; sleep 2; done
wp core install --url=http://localhost:8462 --title="Edge Images R2" --admin_user=admin \
    --admin_password=clean-local-123 --admin_email=admin@example.test --skip-email >/dev/null
wp theme install /pkg/yootheme.zip --activate >/dev/null
wp rewrite structure '/%postname%/' --hard >/dev/null
wp plugin install "/pkg/dist/$product-wordpress-$version.zip" --activate >/dev/null
"${compose[@]}" exec -T -u www-data wordpress mkdir -p "wp-content/plugins/$product/modules/zz-fake-r2"
"${compose[@]}" exec -T -u www-data wordpress sh -c "cat > wp-content/plugins/$product/modules/zz-fake-r2/bootstrap.php" < "$root/dev/r2-fake/bootstrap.php"
wp eval "set_theme_mod('config', json_encode(['edge_images' => 'r2']));" >/dev/null
layout='<!-- {"type":"layout","children":[{"type":"section","children":[{"type":"row","children":[{"type":"column","children":[{"type":"image","props":{"image":"wp-content/themes/yootheme/assets/images/element-image-placeholder.png","image_width":300,"image_height":200}}]}]}]}]} -->'
page_id="$(wp post create --post_type=page --post_status=publish --post_title='Edge R2' --post_content="$layout" --porcelain)"
wurl="$(wp eval "echo get_permalink($page_id);")"
run_scenario WP wordpress /var/www/html "$wurl" http://localhost:8462 wp-content/uploads/yootheme/edge-images wp-content/uploads/yootheme/cache wp-content/themes/yootheme

# --- Joomla -----------------------------------------------------------------------------------
jrun() { "${compose[@]}" exec -T "$@"; }
for _ in $(seq 1 90); do jrun joomla test -f configuration.php 2>/dev/null && break; sleep 2; done
jcli() { jrun -u www-data joomla php cli/joomla.php "$@"; }
prefix="$(jrun joomla php -r 'include "configuration.php"; echo (new JConfig)->dbprefix;')"
jsql() { jrun joomla-db mariadb -uapp -papp-local joomla -N -e "$1"; }
jrun -u www-data joomla cp /pkg/yootheme.zip tmp/yootheme.zip
jcli extension:install --path=tmp/yootheme.zip >/dev/null
jsql "UPDATE ${prefix}template_styles SET home = IF(template='yootheme', '1', '0') WHERE client_id = 0;"
jrun -u www-data joomla cp "/pkg/dist/$product-joomla-$version.zip" tmp/edge-images.zip
jcli extension:install --path=tmp/edge-images.zip >/dev/null
jsql "UPDATE ${prefix}extensions SET enabled = 1 WHERE type = 'plugin' AND folder = 'system' AND element = 'edgeimages';"
jrun -u www-data joomla mkdir -p plugins/system/edgeimages/modules/zz-fake-r2
jrun -u www-data joomla sh -c 'cat > plugins/system/edgeimages/modules/zz-fake-r2/bootstrap.php' < "$root/dev/r2-fake/bootstrap.php"
# R2 mode needs YOOtheme's pretty image URLs: SEF with URL rewriting.
jrun -u www-data joomla cp htaccess.txt .htaccess
jcli config:set sef_rewrite=true >/dev/null
# shellcheck disable=SC2016 # PHP code: $ is expanded by PHP, not here.
jrun -e PREFIX="$prefix" joomla php -r '
    require "configuration.php"; $j = new JConfig(); $p = getenv("PREFIX");
    $db = new PDO("mysql:host={$j->host};dbname={$j->db}", $j->user, $j->password);
    $row = $db->query("SELECT id, params FROM {$p}template_styles WHERE template=\"yootheme\" AND client_id=0 AND home=\"1\"")->fetch();
    $params = json_decode($row["params"] ?: "{}", true) ?: [];
    $params["config"] = json_encode(["edge_images" => "r2"]);
    $db->prepare("UPDATE {$p}template_styles SET params=? WHERE id=?")->execute([json_encode($params), $row["id"]]);
    $layout = "<!-- " . json_encode(["type" => "layout", "children" => [["type" => "section", "children" => [["type" => "row", "children" => [["type" => "column", "children" => [["type" => "image", "props" => ["image" => "images/headers/blue-flower.jpg", "image_width" => 600, "image_height" => 400]]]]]]]]]], JSON_UNESCAPED_SLASHES) . " -->";
    $now = gmdate("Y-m-d H:i:s");
    $db->prepare("INSERT INTO {$p}content (title, alias, introtext, `fulltext`, state, catid, created, created_by, modified, publish_up, images, urls, attribs, metakey, metadesc, metadata, access, language, version)
        VALUES (\"Edge R2\", \"edge-r2\", \"<p>Edge R2.</p>\", ?, 1, 2, ?, 0, ?, ?, \"{}\", \"{}\", \"{}\", \"\", \"\", \"{}\", 1, \"*\", 1)")->execute([$layout, $now, $now, $now]);'
article="$(jsql "SELECT id FROM ${prefix}content WHERE alias = 'edge-r2';")"
sleep 3 # opcache revalidate_freq after the CLI installs
run_scenario Joomla joomla /var/www/html "http://127.0.0.1:8463/index.php?option=com_content&view=article&catid=2&id=$article" http://127.0.0.1:8463 media/yootheme/edge-images media/yootheme/cache templates/yootheme

# --- Logs -------------------------------------------------------------------------------------
errors="$("${compose[@]}" logs wordpress joomla 2>&1 | grep -E 'PHP (Fatal|Warning|Parse|Deprecated|Notice)' | grep -iE 'edge-images|edgeimages|yooedge|fake-r2' || true)"
check "No PHP errors from the plugin" "$([[ -z $errors ]] && echo 1 || echo 0)" "$(printf '%s' "$errors" | head -c 300)"
fails="$("${compose[@]}" logs wordpress joomla 2>&1 | grep -c '"event":"r2_upload_failed"' || true)"
leak="$("${compose[@]}" logs wordpress joomla 2>&1 | grep -c 'fake-secret' || true)"
check "Upload failure logged as JSON, no secret in logs" "$([[ $fails -ge 1 && $leak == 0 ]] && echo 1 || echo 0)" "r2_upload_failed=$fails secret_hits=$leak"

log finished "overall_rc=$rc"
exit "$rc"
