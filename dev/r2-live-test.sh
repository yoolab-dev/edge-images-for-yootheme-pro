#!/usr/bin/env bash
# R2 mode against a REAL bucket, on a disposable WordPress + Joomla with YOOtheme Pro.
# Credentials: R2_ENV_FILE (default ~/.config/edge-images/r2-test.env, mode 600), lines
#   EDGE_IMAGES_R2_ACCOUNT_ID=… ACCESS_KEY_ID=… SECRET_ACCESS_KEY=… BUCKET=… PUBLIC_URL=https://…
# Values are never printed. Objects go under a unique prefix (edge-images-livetest-<time>) and
# are deleted at the end. Production paths: WordPress reads wp-config-style constants
# (dev/r2-live/bootstrap.php), Joomla the plugin's parameters (written to its database row).
# Checks: health check (probe PUT + public GET), variants move to the bucket's domain, every
# public object answers 200 with the same bytes as the local variant, no secret in the logs.
# Deviation from production: no Cloudflare in front of the site itself.
#
# Usage: bin/build.sh && dev/r2-live-test.sh
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
compose=(docker compose -f "$root/dev/clean-install/compose.yml")
product=yoolab-edge-images-for-yootheme-pro
version="$(tr -d '[:space:]' < "$root/VERSION")"
env_file="${R2_ENV_FILE:-$HOME/.config/edge-images/r2-test.env}"
prefix_r2="edge-images-livetest-$(date +%s)"
rc=0

log() { printf 'event=edge_images.r2_live.%s %s\n' "$1" "${2:-}"; }
check() { # check <name> <ok:0|1> <detail>
    if [[ "$2" == 1 ]]; then log pass "check='$1' $3"; else log fail "check='$1' $3"; rc=1; fi
}
count() { { grep -oE "$1" <<<"$2" || true; } | wc -l; }
local_urls() {
    { grep -oE '(https?://[^" ]+)?/[^" ]*/yootheme/cache/[^" ]+' <<<"$1" || true; } \
        | sed -e 's/&amp;/\&/g' -e 's/,$//' | sed -E "s#^/#$2/#" | sort -u
}

[[ -r "$env_file" ]] || { log error "missing=$env_file"; exit 2; }
[[ "$(stat -c %a "$env_file")" == 600 ]] || { log error "permissions: chmod 600 $env_file"; exit 2; }
# Only EDGE_IMAGES_R2_* lines, never sourced; the prefix is forced to a unique test prefix.
creds="$(grep -E '^EDGE_IMAGES_R2_(ACCOUNT_ID|ACCESS_KEY_ID|SECRET_ACCESS_KEY|BUCKET|PUBLIC_URL)=' "$env_file")"
[[ "$(wc -l <<<"$creds")" == 5 ]] || { log error "the file needs the 5 EDGE_IMAGES_R2_* settings"; exit 2; }
creds+=$'\n'"EDGE_IMAGES_R2_PREFIX=$prefix_r2"
public="$(sed -n 's/^EDGE_IMAGES_R2_PUBLIC_URL=//p' <<<"$creds" | tr -d "\"' " | sed 's#/*$##')/$prefix_r2/"

for zip in "$root/dist/$product-wordpress-$version.zip" "$root/dist/$product-joomla-$version.zip"; do
    [[ -f "$zip" ]] || { log error "missing=$zip hint=run_bin/build.sh"; exit 2; }
done

wp() { "${compose[@]}" run --rm -T wp-cli wp "$@" 2>/dev/null; }
# shellcheck disable=SC2329 # invoked by the EXIT trap
cleanup() {
    # Delete every object under the test prefix that the index or the probe knows about.
    # shellcheck disable=SC2016 # PHP code
    n="$("${compose[@]}" run --rm -T -e EXTRA_KEYS="${EXTRA_KEYS:-}" wp-cli wp eval '
        $s = \YooEdge\R2\Settings::current(); if (!$s || !$s->usable()) { echo "skipped"; return; }
        $c = new \YooEdge\R2\Client($s); $n = 0;
        $dirs = glob(WP_CONTENT_DIR . "/uploads/yootheme/edge-images/r2-*") ?: [];
        $keys = [$s->prefix . "/" . \YooEdge\R2\Check::PROBE];
        foreach (explode("\n", (string) getenv("EXTRA_KEYS")) as $k) { if ($k !== "") { $keys[] = $k; } }
        foreach ($dirs as $d) { foreach (glob("$d/*.txt") ?: [] as $f) { foreach (file($f, FILE_IGNORE_NEW_LINES) ?: [] as $r) { $keys[] = (string) $c->key($r); } } }
        foreach (array_unique($keys) as $k) { $n += $c->delete($k)["status"] === 204 ? 1 : 0; }
        echo $n;' 2>/dev/null || echo error)"
    log cleanup "deleted_objects=$n prefix=$prefix_r2"
    if [[ "${KEEP:-0}" != 1 ]]; then
        "${compose[@]}" --profile tools down -v --remove-orphans >/dev/null 2>&1 || true
        log teardown "volumes=removed"
    fi
}
trap cleanup EXIT

log start "version=$version prefix=$prefix_r2"
taskset -c 0-7 "${compose[@]}" up -d --wait wp-db joomla-db >/dev/null 2>&1
taskset -c 0-7 "${compose[@]}" up -d wordpress joomla >/dev/null 2>&1

# put_creds <service> <path>: credentials into the container, mode 600, via stdin. The first line
# makes the file inert if the web server is ever asked for it.
put_creds() { "${compose[@]}" exec -T -u www-data "$1" sh -c "umask 077 && cat > $2" <<<"<?php exit;"$'\n'"$creds"; }

# scenario <cms> <service> <page url> <base url> <cache dir>
scenario() {
    local cms="$1" svc="$2" page="$3" base="$4" cache="$5" html urls url n bad=0 rel
    html="$(curl -sL "$page")"
    mapfile -t urls < <(local_urls "$html" "$base")
    check "$cms first render uses local cache URLs" "$([[ ${#urls[@]} -gt 0 && $(count "$public" "$html") == 0 ]] && echo 1 || echo 0)" "local=${#urls[@]}"
    for url in "${urls[@]}"; do curl -s -o /dev/null "$url"; done
    sleep 5 # uploads run after each response
    html="$(curl -sL "$page")"
    n="$(count "$public" "$html")"
    check "$cms next render serves every variant from the bucket" "$([[ $n -gt 0 && -z $(local_urls "$html" "$base") ]] && echo 1 || echo 0)" "r2_urls=$n"
    for url in $({ grep -oE "${public//./\\.}[^\" ,]+" <<<"$html" || true; } | sort -u); do
        rel="${url#"$public"}"
        rel="$(printf '%b' "${rel//%/\\x}")"
        read -r code type < <(curl -s -o /tmp/edge-r2-object -w '%{http_code} %{content_type}\n' "$url")
        if [[ $code != 200 || $type != image/* ]] || ! "${compose[@]}" exec -T "$svc" sh -c "cat '$cache/$rel'" | cmp -s - /tmp/edge-r2-object; then
            bad=$((bad + 1)); log detail "url=$url code=$code type=$type"
        fi
    done
    rm -f /tmp/edge-r2-object
    check "$cms public objects answer 200 with the local bytes" "$([[ $n -gt 0 && $bad == 0 ]] && echo 1 || echo 0)" "objects=$n mismatches=$bad"
}

# --- WordPress: constants -----------------------------------------------------------------------
for _ in $(seq 1 60); do wp core version >/dev/null && break; sleep 2; done
wp core install --url=http://localhost:8462 --title="Edge Images R2 live" --admin_user=admin \
    --admin_password=clean-local-123 --admin_email=admin@example.test --skip-email >/dev/null
wp theme install /pkg/yootheme.zip --activate >/dev/null
wp rewrite structure '/%postname%/' --hard >/dev/null
wp plugin install "/pkg/dist/$product-wordpress-$version.zip" --activate >/dev/null
put_creds wordpress /var/www/html/wp-content/edge-r2-env.php
"${compose[@]}" exec -T -u www-data wordpress mkdir -p "wp-content/plugins/$product/modules/zz-r2-live"
"${compose[@]}" exec -T -u www-data wordpress sh -c "cat > wp-content/plugins/$product/modules/zz-r2-live/bootstrap.php" < "$root/dev/r2-live/bootstrap.php"
wp eval "set_theme_mod('config', json_encode(['edge_images' => 'r2']));" >/dev/null
# shellcheck disable=SC2016 # PHP code
health="$(wp eval '$s = \YooEdge\R2\Settings::current(); $r = \YooEdge\R2\Check::run($s, new \YooEdge\R2\Client($s), [\YooEdge\R2\Check::class, "fetch"], time()); echo $r["ok"] ? "ok" : "fail", "|", $r["reason"];' || echo 'fail|wp eval failed')"
check "WP health check (probe PUT + public GET)" "$([[ $health == ok\|* ]] && echo 1 || echo 0)" "${health#*|}"
layout='<!-- {"type":"layout","children":[{"type":"section","children":[{"type":"row","children":[{"type":"column","children":[{"type":"image","props":{"image":"wp-content/themes/yootheme/assets/images/element-image-placeholder.png","image_width":300,"image_height":200}}]}]}]}]} -->'
page_id="$(wp post create --post_type=page --post_status=publish --post_title='Edge R2 live' --post_content="$layout" --porcelain)"
scenario WP wordpress "$(wp eval "echo get_permalink($page_id);")" http://localhost:8462 /var/www/html/wp-content/uploads/yootheme/cache

# --- Joomla: plugin parameters ------------------------------------------------------------------
jrun() { "${compose[@]}" exec -T "$@"; }
for _ in $(seq 1 90); do jrun joomla test -f configuration.php 2>/dev/null && break; sleep 2; done
jcli() { jrun -u www-data joomla php cli/joomla.php "$@"; }
dbprefix="$(jrun joomla php -r 'include "configuration.php"; echo (new JConfig)->dbprefix;')"
jsql() { jrun joomla-db mariadb -uapp -papp-local joomla -N -e "$1"; }
jrun -u www-data joomla cp /pkg/yootheme.zip tmp/yootheme.zip
jcli extension:install --path=tmp/yootheme.zip >/dev/null
jsql "UPDATE ${dbprefix}template_styles SET home = IF(template='yootheme', '1', '0') WHERE client_id = 0;"
jrun -u www-data joomla cp "/pkg/dist/$product-joomla-$version.zip" tmp/edge-images.zip
jcli extension:install --path=tmp/edge-images.zip >/dev/null
jrun -u www-data joomla cp htaccess.txt .htaccess
jcli config:set sef_rewrite=true >/dev/null
put_creds joomla /tmp/edge-r2.env
# shellcheck disable=SC2016 # PHP code: $ is expanded by PHP, not here.
jrun -u www-data -e PREFIX="$dbprefix" joomla php -r '
    require "configuration.php"; $j = new JConfig(); $p = getenv("PREFIX");
    $db = new PDO("mysql:host={$j->host};dbname={$j->db}", $j->user, $j->password);
    $map = ["ACCOUNT_ID" => "accountId", "ACCESS_KEY_ID" => "accessKeyId", "SECRET_ACCESS_KEY" => "secretAccessKey", "BUCKET" => "bucket", "PUBLIC_URL" => "publicUrl", "PREFIX" => "prefix"];
    $params = [];
    foreach (file("/tmp/edge-r2.env", FILE_IGNORE_NEW_LINES) as $line) {
        if (preg_match("/^EDGE_IMAGES_R2_([A-Z_]+)=(.*)$/", $line, $m) && isset($map[$m[1]])) { $params["r2_" . $map[$m[1]]] = trim($m[2], " \"\x27"); }
    }
    $db->prepare("UPDATE {$p}extensions SET enabled = 1, params = ? WHERE type = \"plugin\" AND folder = \"system\" AND element = \"edgeimages\"")->execute([json_encode($params)]);
    $row = $db->query("SELECT id, params FROM {$p}template_styles WHERE template=\"yootheme\" AND client_id=0 AND home=\"1\"")->fetch();
    $tp = json_decode($row["params"] ?: "{}", true) ?: [];
    $tp["config"] = json_encode(["edge_images" => "r2"]);
    $db->prepare("UPDATE {$p}template_styles SET params=? WHERE id=?")->execute([json_encode($tp), $row["id"]]);
    $layout = "<!-- " . json_encode(["type" => "layout", "children" => [["type" => "section", "children" => [["type" => "row", "children" => [["type" => "column", "children" => [["type" => "image", "props" => ["image" => "images/headers/blue-flower.jpg", "image_width" => 600, "image_height" => 400]]]]]]]]]], JSON_UNESCAPED_SLASHES) . " -->";
    $now = gmdate("Y-m-d H:i:s");
    $db->prepare("INSERT INTO {$p}content (title, alias, introtext, `fulltext`, state, catid, created, created_by, modified, publish_up, images, urls, attribs, metakey, metadesc, metadata, access, language, version)
        VALUES (\"Edge R2 live\", \"edge-r2-live\", \"<p>Edge R2 live.</p>\", ?, 1, 2, ?, 0, ?, ?, \"{}\", \"{}\", \"{}\", \"\", \"\", \"{}\", 1, \"*\", 1)")->execute([$layout, $now, $now, $now]);'
jrun joomla rm -f /tmp/edge-r2.env
article="$(jsql "SELECT id FROM ${dbprefix}content WHERE alias = 'edge-r2-live';")"
sleep 3 # opcache revalidate_freq after the CLI installs
scenario Joomla joomla "http://127.0.0.1:8463/index.php?option=com_content&view=article&catid=2&id=$article" http://127.0.0.1:8463 /var/www/html/media/yootheme/cache
# Joomla's uploads are deleted by the WordPress cleanup (same bucket and prefix): pass its keys.
EXTRA_KEYS="$({ jrun joomla sh -c 'cat /var/www/html/media/yootheme/edge-images/r2-*/*.txt 2>/dev/null' || true; } | sed "s#^#$prefix_r2/#")"
export EXTRA_KEYS

# --- Logs ---------------------------------------------------------------------------------------
logs="$("${compose[@]}" logs wordpress joomla 2>&1)"
errors="$(grep -E 'PHP (Fatal|Warning|Parse|Deprecated|Notice)' <<<"$logs" | grep -iE 'edge-images|edgeimages|yooedge' || true)"
check "No PHP errors from the plugin" "$([[ -z $errors ]] && echo 1 || echo 0)" "$(printf '%s' "$errors" | head -c 300)"
secret="$(sed -n 's/^EDGE_IMAGES_R2_SECRET_ACCESS_KEY=//p' <<<"$creds" | tr -d "\"' ")"
check "No secret in the logs" "$([[ -n $secret ]] && ! grep -qF -- "$secret" <<<"$logs" && echo 1 || echo 0)" ""
check "No upload failures logged" "$([[ $(count '"event":"r2_upload_failed"' "$logs") == 0 ]] && echo 1 || echo 0)" ""

log finished "overall_rc=$rc"
exit "$rc"
