#!/usr/bin/env bash
# Joomla pilot lifecycle. Usage: pilot-jm.sh seed | up | mode <''|test|on|cache> | down | destroy --yes
# seed copies the static-lab Joomla Woolberry starter volumes (read-only source, never started)
# into yooedge-pilot-jm-{db,html}; up starts the site on http://localhost:8461 and registers the
# plugin; mode sets the Edge Images setting in the default site style.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
compose=(docker compose -p yooedge-pilot-jm -f "$here/compose.jm.yml")
image="mariadb:lts@sha256:b34e1f2b9d369e43e98f3345357ad009bbbe05ccba97c83f1ee616b6f614d021"
cli() { taskset -c 0-7 "${compose[@]}" exec -T -u www-data app php cli/joomla.php "$@"; }
plugin_id() { cli extension:list --type=plugin 2>/dev/null | awk '/Yoolab Edge Images for YOOtheme Pro/{for(i=1;i<=NF;i++) if ($i ~ /^[0-9]+$/) {print $i; exit}}'; }

case "${1:?command}" in
  seed)
    for pair in starter-jm_woolberry-db:yooedge-pilot-jm-db starter-jm_woolberry-html:yooedge-pilot-jm-html; do
        src="${pair%%:*}" dst="${pair##*:}"
        docker volume inspect "$dst" >/dev/null 2>&1 && { echo "pilot-jm: $dst exists (destroy --yes first)" >&2; exit 1; }
        docker volume create --label yooedge-pilot=1 "$dst" >/dev/null
        echo "pilot-jm: copying $src -> $dst" >&2
        docker run --rm --network none --pull never --cpuset-cpus 0-7 -v "$src:/from:ro" -v "$dst:/to" \
            --entrypoint sh "$image" -c 'cp -a /from/. /to/'
    done
    ;;
  up)
    [[ -d "$here/../dist/joomla/edgeimages" ]] || "$here/../bin/build.sh" joomla 0.1.0-dev >/dev/null
    taskset -c 0-7 "${compose[@]}" up -d --wait db app
    if [[ -z "$(plugin_id)" ]]; then
        cli extension:discover >/dev/null
        new="$(cli extension:discover:list 2>/dev/null | awk '/Yoolab Edge Images for YOOtheme Pro/{for(i=1;i<=NF;i++) if ($i ~ /^[0-9]+$/) {print $i; exit}}')"
        cli extension:discover:install --eid="$new" >/dev/null
    fi
    cli extension:enable "$(plugin_id)" >/dev/null
    echo "pilot-jm: up at http://localhost:8461 (plugin enabled)" >&2
    ;;
  mode)
    # shellcheck disable=SC2016 # PHP code: $ is expanded by PHP, not here.
    taskset -c 0-7 "${compose[@]}" exec -T -e MODE="${2-}" app php -r '
        require "configuration.php"; $j = new JConfig();
        $db = new PDO("mysql:host={$j->host};dbname={$j->db}", $j->user, $j->password);
        $t = $j->dbprefix . "template_styles";
        $row = $db->query("SELECT id, params FROM $t WHERE template=\"yootheme\" AND client_id=0 AND home=\"1\"")->fetch();
        $p = json_decode($row["params"], true); $c = json_decode($p["config"] ?? "{}", true) ?: [];
        if (getenv("MODE") === "") { unset($c["edge_images"]); } else { $c["edge_images"] = getenv("MODE"); }
        $p["config"] = json_encode($c, JSON_UNESCAPED_SLASHES);
        $db->prepare("UPDATE $t SET params=? WHERE id=?")->execute([json_encode($p, JSON_UNESCAPED_SLASHES), $row["id"]]);
        echo "edge_images=", getenv("MODE"), " (style ", $row["id"], ")\n";'
    ;;
  down) "${compose[@]}" down ;;
  destroy)
    [[ "${2:-}" == --yes ]] || { echo "pilot-jm: destroy needs --yes" >&2; exit 2; }
    "${compose[@]}" down
    docker volume rm yooedge-pilot-jm-db yooedge-pilot-jm-html
    ;;
  *) echo "pilot-jm: unknown command $1" >&2; exit 2 ;;
esac
