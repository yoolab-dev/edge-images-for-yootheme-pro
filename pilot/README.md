# Pilot: YOOtheme "Woolberry" starter (WordPress + WooCommerce)

A local copy of the Woolberry demo (4,949 originals, 2.4 GB of uploads), seeded from the
static-lab source volumes, measured without and with Edge Images. Run 2026-12-11, plugin
0.1.0-dev + M1.

```bash
bin/build.sh wordpress 0.1.0-dev
pilot/pilot.sh seed && pilot/pilot.sh up          # http://localhost:8460
pilot/pilot.sh wp plugin activate yoolab-edge-images-for-yootheme-pro
python3 -I pilot/measure.py native pilot/pages.txt /tmp/native.json
python3 -I pilot/measure.py edge   pilot/pages.txt /tmp/edge.json [https://<tunnel host>]
pilot/pilot.sh down                               # volumes stay; destroy --yes removes them
```

Gotchas: WP-CLI needs `memory_limit=1G` on this database (pilot.sh sets it); the cache folder must
be owned by www-data — creating it as root makes YOOtheme generate every variant on every request
without saving it.

## Results — 30 pages (home, 24 categories/pages, 5 products)

| | Without plugin | With plugin (Test mode, header) |
|---|---|---|
| YOOtheme image URLs in the HTML | 2,593 | **0** (2,593 → `/cdn-cgi/image/`, 0 fallbacks) |
| Server time generating variants (cold cache, GD) | **558 s** | 0 s |
| `uploads/yootheme/cache` growth | **+2,593 files, +230 MB** | **+0** |
| Billable Cloudflare transformations for these pages | — | 2,178 unique (323 originals; format/quality do not count) |

Real Cloudflare (zone lvl99.pro, temporary tunnel exposing only `/wp-content/uploads/`), sample of
4 pages (home, 2 products, 1 category) = 402 image pairs, 227 billable transformations:

| Check | Result |
|---|---|
| Delivered | ✅ 402/402 HTTP 200, same size and type as GD |
| Visual difference (mean abs RGB, 0–255) | median ~1.0–1.3, p90 2.0–2.9, max 4.47 (a 1917×2560 photo; side by side indistinguishable) |
| Bytes vs GD at the same quality value | WebP **+15 %**, JPEG +6 % |
| WebP quality sweep (30 images) | Cloudflare q85: 1.15× GD bytes, diff median 1.43 · **q80: 0.87×**, 1.53 · q75: 0.69×, 1.81 |

Finding: Cloudflare's encoder at the same `quality` number produces larger WebP files than GD.
Mapping YOOtheme's WebP quality minus 5 would make Cloudflare files ~13 % smaller than GD's with
almost the same fidelity — **applied** (`TransformUrl::WEBP_QUALITY_OFFSET`, 100 stays lossless).

Not covered: page load timing through Cloudflare (no real traffic path), AVIF (this starter's
config has AVIF off), Joomla Woolberry, quota exhaustion.

## Joomla pilot — cache mode (2026-12-11)

`pilot-jm.sh seed | up | mode <''|test|on|cache> | down | destroy --yes` runs a copy of the Joomla
Woolberry starter (SEF + URL rewriting on) on `http://localhost:8461` (`compose.jm.yml`).

- Home page, cache mode off → on: 81 route URLs (`/index.php/component/ajax?p=cache/…`) became
  81 stable URLs (`/media/yootheme/cache/<xx>/<name>-<key>.webp?src=…&hash=…`).
- A not-yet-generated variant: `200 image/webp`, `Cache-Control: public, max-age=31536000, immutable`.
  The same URL again is served by Apache as a static file (no Cache-Control unless the server adds
  it — see the README snippet, verified here with `mod_headers` enabled by hand).
- Real Cloudflare (temporary tunnel, only `/media/yootheme/cache/` exposed): `MISS` → `HIT`; the
  first, generated response was `BYPASS` because Joomla set its session cookie — fixed by dropping
  `Set-Cookie` on those responses (verified locally).

Gotchas:
- `bin/build.sh` deletes and recreates `dist/`, so the read-only bind mount goes stale: restart the
  app container after a build (`docker compose -p yooedge-pilot-jm -f pilot/compose.jm.yml restart app`).
  Same for the WordPress pilot.
- The official Joomla image has no `mod_headers`; an unguarded `Header` line in `.htaccess` makes
  the whole site answer 500.
