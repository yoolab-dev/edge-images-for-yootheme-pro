#!/usr/bin/env bash
# Integration test against the shared YOOtheme sandbox (page-builder/sandbox, WP :8080, Joomla :8090).
# Installs the built packages, sets the customizer setting to "test" (only requests with the
# X-Edge-Images header change, so other users of the sandbox are unaffected), checks the HTML and
# the origin fallback, then restores the setting and disables the plugins — also on failure.
#
# Needs: page 541 (WP) and article 4 (Joomla, poc/tests/joomla-article.sql) with builder images.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
sandbox="$root/../page-builder/sandbox"
wp_c=yootheme-lab-wordpress-1
jm_c=yootheme-lab-joomla-1
wp_url='http://127.0.0.1:8080/?page_id=541'
jm_url='http://127.0.0.1:8090/index.php?option=com_content&view=article&id=4'
img='wp-content/uploads/2026/12/test-image-1.jpg'
fails=0
# YOOtheme points at the cached file once a variant exists, at its generator route before that.
jm_gen='/(index\.php/component/ajax\?p=cache/|media/yootheme/cache/)'

wp() { (cd "$sandbox" && docker compose run --rm -T wp-cli wp "$@" 2>/dev/null); }
check() { # check <name> <ok:0|1> <detail>
    if [[ "$2" == 1 ]]; then echo "PASS $1 — $3"; else echo "FAIL $1 — $3"; fails=$((fails + 1)); fi
}
count() { { grep -oE "$1" "$2" || true; } | wc -l; }

wp_mode() { # wp_mode <''|test|on|cache>
    wp eval "\$c = json_decode((string) get_theme_mod('config'), true) ?: [];
        if ('$1' === '') { unset(\$c['edge_images']); } else { \$c['edge_images'] = '$1'; }
        set_theme_mod('config', json_encode(\$c, JSON_UNESCAPED_SLASHES));" >/dev/null
}
jm_mode() { # jm_mode <''|test|on|cache>; edits the default site style's YOOtheme config with PDO
    docker exec -e MODE="$1" "$jm_c" php -r '
        $db = new PDO("mysql:host=joomla-db;dbname=joomla", "app", "app-local");
        $row = $db->query("SELECT id, params FROM joom_template_styles WHERE template=\"yootheme\" AND client_id=0 AND home=\"1\"")->fetch();
        $p = json_decode($row["params"], true); $c = json_decode($p["config"] ?? "{}", true) ?: [];
        if (getenv("MODE") === "") { unset($c["edge_images"]); } else { $c["edge_images"] = getenv("MODE"); }
        $p["config"] = json_encode($c, JSON_UNESCAPED_SLASHES);
        $db->prepare("UPDATE joom_template_styles SET params=? WHERE id=?")->execute([json_encode($p, JSON_UNESCAPED_SLASHES), $row["id"]]);'
}
jm_eid() { docker exec "$jm_c" php cli/joomla.php extension:list --type=plugin 2>/dev/null | awk '/Yoolab Edge Images for YOOtheme Pro/{for(i=1;i<=NF;i++) if ($i ~ /^[0-9]+$/) {print $i; exit}}'; }

cleanup() {
    wp_mode '' || true
    wp plugin deactivate yoolab-edge-images-for-yootheme-pro >/dev/null || true
    jm_mode '' || true
    local eid; eid="$(jm_eid || true)"
    [[ -n "$eid" ]] && docker exec "$jm_c" php cli/joomla.php extension:disable "$eid" >/dev/null 2>&1 || true
    echo "cleanup: setting removed, plugins disabled"
}
trap cleanup EXIT

"$root/bin/build.sh" all 0.1.0-dev >/dev/null
tmp="$(mktemp -d)"

# --- WordPress -------------------------------------------------------------------------------
docker exec "$wp_c" rm -rf /var/www/html/wp-content/plugins/yoolab-edge-images-for-yootheme-pro
docker cp "$root/dist/wordpress/yoolab-edge-images-for-yootheme-pro" "$wp_c:/var/www/html/wp-content/plugins/"
docker exec "$wp_c" chown -R 33:33 /var/www/html/wp-content/plugins/yoolab-edge-images-for-yootheme-pro
wp plugin activate yoolab-edge-images-for-yootheme-pro >/dev/null
wp_mode test
# The sandbox is shared: make a concurrent deactivation visible instead of a confusing FAIL.
check "WP plugin active and setting = test" "$([[ $(wp plugin list --name=yoolab-edge-images-for-yootheme-pro --field=status) == active && $(wp eval 'echo json_decode((string) get_theme_mod("config"), true)["edge_images"] ?? "";') == test ]] && echo 1 || echo 0)" "precondition"

# Quota estimate: start the month's usage file from scratch, so one page render can be checked.
usage_file="/var/www/html/wp-content/uploads/yootheme/edge-images/usage-$(date -u +%Y-%m).txt"
docker exec "$wp_c" rm -f "$usage_file"
curl -s "$wp_url" > "$tmp/wp-native.html"
curl -s -D "$tmp/wp-edge.h" -H 'X-Edge-Images: 1' "$wp_url" > "$tmp/wp-edge.html"
check "WP test-header page stays out of shared caches" "$(grep -qi '^cache-control: private, no-store' "$tmp/wp-edge.h" && grep -qi '^vary:.*x-edge-images' "$tmp/wp-edge.h" && echo 1 || echo 0)" "Cache-Control private, no-store + Vary"
native=$(count '/(index\.php\?yootheme=cache/|wp-content/uploads/yootheme/cache/)' "$tmp/wp-native.html")
check "WP without header is untouched" "$([[ $native -gt 0 && $(count '/cdn-cgi/image/' "$tmp/wp-native.html") -eq 0 ]] && echo 1 || echo 0)" "$native YOOtheme URLs, 0 edge"
edge=$(count '/cdn-cgi/image/' "$tmp/wp-edge.html")
left=$(count '/(index\.php\?yootheme=cache/|wp-content/uploads/yootheme/cache/)' "$tmp/wp-edge.html")
safe=$(count '/cdn-cgi/image/[^/"]*onerror=redirect' "$tmp/wp-edge.html")
check "WP with header uses Cloudflare" "$([[ $edge -eq $native && $left -eq 0 && $safe -eq $edge ]] && echo 1 || echo 0)" "$edge edge (all with onerror=redirect: $safe), $left YOOtheme left"

# The fallback log is throttled to one line a minute; forget earlier runs.
docker exec "$wp_c" sh -c 'rm -f /tmp/edge-images-*.log-marker'
# Cloudflare bills source + options without format/quality: count those in the edge HTML.
want=$({ grep -oE '/cdn-cgi/image/[^/"]*/[^" ,]*' "$tmp/wp-edge.html" || true; } | sed -E 's#format=[^,/]*,?##; s#quality=[^,/]*,?##; s#onerror=[^,/]*,?##; s#,/#/#' | sort -u | wc -l)
got=$(docker exec "$wp_c" sh -c "grep -cE '^[0-9a-f]{12}\$' '$usage_file' 2>/dev/null || echo 0")
check "WP usage meter counts the page's unique transformations" "$([[ $want -gt 0 && $got -eq $want ]] && echo 1 || echo 0)" "recorded $got, expected $want (from $edge edge URLs)"
desc=$(wp eval '\YOOtheme\Event::emit("customizer.init"); echo \YOOtheme\app(\YOOtheme\Config::class)->get("customizer.panels.advanced.fields.edge_images.description");' || true)
check "WP customizer shows the quota estimate" "$([[ $desc == *"up to $got unique transformations"* ]] && echo 1 || echo 0)" "${desc##*Usage }"

since="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
read -r code loc < <(curl -s -o /dev/null -w '%{http_code} %{redirect_url}\n' "http://127.0.0.1:8080/cdn-cgi/image/width=300,onerror=redirect/$img")
check "WP origin fallback redirects" "$([[ $code == 302 && $loc == */$img ]] && echo 1 || echo 0)" "$code → $loc"
check "WP origin fallback logs a warning" "$(grep -q '"event":"origin_fallback"' < <(docker logs --since "$since" "$wp_c" 2>&1) && echo 1 || echo 0)" "structured JSON line in the PHP error log"
read -r code _ < <(curl -s -o /dev/null -w '%{http_code} x\n' "http://127.0.0.1:8080/cdn-cgi/image/width=300//evil.example/a.php")
check "WP origin fallback ignores non-images" "$([[ $code != 302 ]] && echo 1 || echo 0)" "HTTP $code"

field=$(wp eval '\YOOtheme\Event::emit("customizer.init"); echo implode(",", array_keys(\YOOtheme\app(\YOOtheme\Config::class)->get("customizer.panels.advanced.fields") ?: []));' || true)
check "WP customizer field sits after Image URLs" "$([[ $field == *image_urls,edge_images* ]] && echo 1 || echo 0)" "${field:0:90}"
desc=$(wp eval '\YOOtheme\Event::emit("customizer.init"); echo \YOOtheme\app(\YOOtheme\Config::class)->get("customizer.panels.advanced.fields.edge_images.description");' || true)
check "WP customizer field shows the zone check" "$([[ $desc == *"Zone check:"* ]] && echo 1 || echo 0)" "${desc##*Zone check:}"

# --- WordPress, cache mode ---------------------------------------------------------------------
# Changes every visitor's URLs (not just header requests), so it runs last on WordPress and briefly.
# A variant with a made-up cache key does not exist yet, so YOOtheme generates it on request.
probe_img='image:/wp-content/uploads/2026/12/test-image-1.jpg?thumbnail=333,222&type=webp,85'
probe_url() { # YOOtheme returns the pretty cache URL without a host
    local u; u=$(wp eval "echo \\YOOtheme\\Url::to('$probe_img&cachekey=edge$1');" || true)
    [[ $u == /* ]] && u="http://127.0.0.1:8080$u"
    echo "$u"
}
probe_file() { docker exec "$wp_c" find /var/www/html/wp-content/uploads/yootheme/cache -name "test-image-1-edge$1.webp" -delete || true; }
key="t$$"
url=$(probe_url "$key")
cc=$(curl -s -o /dev/null -D - "$url" | awk -F': ' 'tolower($1)=="cache-control"{print $2}' | tr -d '\r')
probe_file "$key"
check "WP test mode keeps YOOtheme's own cache header" "$([[ $cc == 'max-age=600, must-revalidate' ]] && echo 1 || echo 0)" "$cc"

wp_mode cache
curl -s "$wp_url" > "$tmp/wp-cache.html"
pretty=$(count '/wp-content/uploads/yootheme/cache/[^" ,?]*\?src=[^" ]*hash=' "$tmp/wp-cache.html")
all=$(count '/wp-content/uploads/yootheme/cache/' "$tmp/wp-cache.html")
route=$(count 'index\.php\?yootheme=cache/' "$tmp/wp-cache.html")
# Compared with itself, not with the native page: other sessions edit this sandbox's theme config.
check "WP cache mode gives every variant one stable URL" "$([[ $pretty -gt 0 && $pretty -eq $all && $route -eq 0 && $(count '/cdn-cgi/image/' "$tmp/wp-cache.html") -eq 0 ]] && echo 1 || echo 0)" "$pretty of $all variant URLs stable, $route route URLs"
key="c$$"
url=$(probe_url "$key")
# One request: a second one would get the static file the first one wrote.
read -r code type < <(curl -s -o /dev/null -D "$tmp/probe.h" -w '%{http_code} %{content_type}\n' "$url")
cc=$(awk -F': ' 'tolower($1)=="cache-control"{print $2}' "$tmp/probe.h" | tr -d '\r')
probe_file "$key"
check "WP cache mode marks a generated variant immutable" "$([[ $url == */wp-content/uploads/yootheme/cache/*\?src=* && $code == 200 && $type == image/webp && $cc == 'public, max-age=31536000, immutable' ]] && echo 1 || echo 0)" "$code $type, Cache-Control: $cc"
desc=$(wp eval '\YOOtheme\Event::emit("customizer.init"); echo \YOOtheme\app(\YOOtheme\Config::class)->get("customizer.panels.advanced.fields.edge_images.description");' || true)
check "WP customizer has no pretty-URL warning (permalinks on)" "$([[ $desc != *"Cache and R2 modes are inactive"* ]] && echo 1 || echo 0)" "description checked"
wp_mode ''

# --- Joomla ----------------------------------------------------------------------------------
# extension:install --path fails in this container; copy + discover works (and upgrades in place).
docker exec "$jm_c" rm -rf /var/www/html/plugins/system/edgeimages
docker cp "$root/dist/joomla/edgeimages" "$jm_c:/var/www/html/plugins/system/edgeimages"
docker exec "$jm_c" chown -R www-data:www-data /var/www/html/plugins/system/edgeimages
eid="$(jm_eid || true)"
if [[ -z "$eid" ]]; then
    docker exec "$jm_c" php cli/joomla.php extension:discover >/dev/null 2>&1
    new="$(docker exec "$jm_c" php cli/joomla.php extension:discover:list 2>/dev/null | awk '/Yoolab Edge Images for YOOtheme Pro/{for(i=1;i<=NF;i++) if ($i ~ /^[0-9]+$/) {print $i; exit}}')"
    docker exec "$jm_c" php cli/joomla.php extension:discover:install --eid="$new" >/dev/null 2>&1
    eid="$(jm_eid)"
fi
docker exec "$jm_c" php cli/joomla.php extension:enable "$eid" >/dev/null 2>&1
jm_mode test
# opcache.revalidate_freq=2 in the sandbox: right after install, web PHP still holds the old
# Joomla autoload map (seen as "class not found" or an inert plugin). Wait it out.
sleep 3

for _ in 1 2 3; do
    curl -s "$jm_url" > "$tmp/jm-native.html"
    grep -q 'not found</title>' "$tmp/jm-native.html" || break
    sleep 2
done
curl -s -D "$tmp/jm-edge.h" -H 'X-Edge-Images: 1' "$jm_url" > "$tmp/jm-edge.html"
# Joomla replaces Cache-Control later with its own no-store value; no-store + Vary is what counts.
check "Joomla test-header page stays out of shared caches" "$(grep -qi '^cache-control:.*no-store' "$tmp/jm-edge.h" && grep -qi '^vary:.*x-edge-images' "$tmp/jm-edge.h" && echo 1 || echo 0)" "$(grep -iE '^(cache-control|vary):' "$tmp/jm-edge.h" | tr -d '\r' | paste -sd' ')"
native=$(count "$jm_gen" "$tmp/jm-native.html")
edge=$(count '/cdn-cgi/image/' "$tmp/jm-edge.html")
left=$(count "$jm_gen" "$tmp/jm-edge.html")
check "Joomla without header is untouched" "$([[ $native -gt 0 && $(count '/cdn-cgi/image/' "$tmp/jm-native.html") -eq 0 ]] && echo 1 || echo 0)" "$native YOOtheme URLs, 0 edge"
check "Joomla with header uses Cloudflare" "$([[ $edge -eq $native && $left -eq 0 ]] && echo 1 || echo 0)" "$edge edge, $left YOOtheme left"

# Cache mode needs SEF URLs with rewriting; this sandbox has rewriting off, so nothing may change.
jm_mode cache
curl -s "$jm_url" > "$tmp/jm-cache.html"
check "Joomla cache mode stays inert without URL rewriting" "$([[ $(count "$jm_gen" "$tmp/jm-cache.html") -eq $native && $(count '/cdn-cgi/image/' "$tmp/jm-cache.html") -eq 0 ]] && echo 1 || echo 0)" "$(count "$jm_gen" "$tmp/jm-cache.html") YOOtheme URLs, as without the plugin"

echo "---"
if [[ $fails -gt 0 ]]; then echo "pages kept for inspection: $tmp"; else rm -rf "$tmp"; fi
if [[ $fails -eq 0 ]]; then echo "all passed"; else echo "$fails failed"; exit 1; fi
