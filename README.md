# Yoolab Edge Images for YOOtheme Pro

Serves YOOtheme Pro's resized images (thumbnails, srcset widths, WebP/AVIF) through
**Cloudflare Image Transformations** instead of generating them with GD on your server. For
WordPress and Joomla. Code name: YOOedge. Not affiliated with YOOtheme GmbH.

**Why:** YOOtheme writes ~6 variants per original into its cache folder (measured: 749 originals →
4,507 files, 497 MB), generates them on the first visit, and its hashed URLs clash with page
caches and CDNs. With this plugin the browser asks Cloudflare for
`/cdn-cgi/image/width=768,height=480,fit=cover,format=webp,quality=85,onerror=redirect/<original>`
and the server never generates a variant. Research: `../docs/research/2026-12-11-edge-images.md`.

## Status — 0.3.1 (2026-12-11)

| Scope | State |
|---|---|
| Transform mode (Cloudflare Image Transformations) | ✅ |
| Setting in the YOOtheme customizer: Settings → Advanced → **Edge Images** = Off / Test / On / Cache | ✅ |
| Guards: `onerror=redirect`, originals that Cloudflare cannot read stay with YOOtheme, origin fallback | ✅ |
| WordPress + Joomla packages (`bin/build.sh`) | ✅ |
| Zone check shown under the setting (M1) | ✅ — real zone answer verified 2026-12-11 (lvl99.pro): `200 application/json` `{"width":1,"height":1,"original":{…}}` → "OK" |
| Pilot on the Woolberry starter (`pilot/README.md`) | ✅ 2,593/2,593 URLs converted, cache +0 (vs +230 MB, 558 s GD); 402/402 delivered by Cloudflare |
| Cache mode (M2): stable, immutable variant URLs for any CDN or page cache — no Cloudflare feature needed | ✅ WP sandbox + Joomla pilot (URL rewriting on: 81/81 stable URLs); real Cloudflare: `MISS` → `HIT` |
| Release zips: reproducible, `SHA256SUMS`, clean install on fresh WordPress + Joomla (`dev/clean-install.sh`) | ✅ |
| Quota estimate under the setting (0.2.0) | ✅ sandbox WP, pilot |
| Freeing disk space: YOOtheme's own Clear Cache, verified with transform mode On | ✅ documented |
| WordPress Plugin Check (official, 2.2.0): no errors; WordPress.org `readme.txt` (0.3.0) | ✅ |
| Replaced images get new URLs in transform mode (`?v=` source version, 0.3.1) | ✅ local + live Cloudflare |
| R2 mode | in development, tested only against a fake R2 (purge not needed: see the source version above) |

## How it works

1. `url.resolve` listener at priority 20 (YOOtheme's own image listener runs at 10). Every
   YOOtheme image URL is `image:/<file>?<ops>&cachekey=…`; `TransformUrl` maps the ops:

   | YOOtheme | Cloudflare |
   |---|---|
   | `thumbnail=W,H,flip,x,y` | `width,height,fit=cover,gravity` (`flip` only swaps W/H for orientation; the URL already holds the final size) |
   | `crop=W,H,x,y` | `width,height,fit=crop,gravity` |
   | `resize=W,H,crop` | `width,height,fit=scale-down` (a colour background falls back) |
   | `rotate=90/180/270` | `rotate=270/180/90` (GD turns counter-clockwise, Cloudflare clockwise) |
   | `flip=h,v` | `flip=h/v/hv` |
   | `type=webp|avif|jpeg|png,q` | `format`, `quality` (WebP: q−5 below 100, see `pilot/README.md`) |

   Anything else (remote images, other angles, unknown ops) → YOOtheme unchanged.

   The source path carries YOOtheme's own `cachekey` as `?v=…` (a hash of the file, the
   operations and the file's modification time). Cloudflare caches the original and all its
   variants under that source URL, so an image replaced under the same name gets new URLs at
   once — no purge needed, as with YOOtheme's own cache. Each new version counts as new unique
   transformations at Cloudflare; the quota estimate counts the image once. Checked live
   (2026-12-11, zone lvl99.pro, temporary tunnel): `?v=a` MISS → HIT; after replacing the file,
   `?v=a` still served the old 800×600 original (the bug this fixes) while `?v=b` fetched the new
   1000×500 one; the origin received the `?v=` query.
2. **Mode** (`~theme.edge_images`): *Off* (default) · *Test* — only requests with the
   `X-Edge-Images` header (compare on the live site with a browser header extension) · *On*.
   Never inside the customizer preview.
3. **Guards**
   - `onerror=redirect` on every URL: if Cloudflare fails (quota, origin error), it answers 307
     to the original.
   - `SourceGuard`: AVIF/SVG originals (AVIF input is Enterprise-only), over 100 MP or 100 MB, or
     unreadable → YOOtheme generates as before (the redirect would ship the full original).
   - `OriginFallback`: a `/cdn-cgi/image/…` request that reaches the site means Cloudflare is not
     transforming (off for the zone, or the site is not proxied). The plugin redirects to the
     original and logs `{"level":"WARN","plugin":"edge-images","event":"origin_fallback",…}` — at
   most once a minute, path clipped to 200 characters (anonymous visitors can trigger it).
     Joomla needs URL rewriting on for this; WordPress in a subfolder is not covered.

4. **Zone check** (advisory, never blocks the setting). When the customizer opens, the server
   requests `https://<site>/cdn-cgi/image/width=1,format=json/<YOOtheme placeholder image>`.
   Only a zone with Transformations on answers 200 + JSON. The result is shown at the end of the
   field description ("Zone check: OK …" / "not working — <reason>") and stored in YOOtheme's
   storage (`edge_images.zone_check`): a success is reused for 1 hour, a failure is re-checked on
   every customizer load and logged as `zone_check_failed`. The site URL comes from the CMS
   (`home_url('/')`, `Uri::root()`), because YOOtheme only keeps the base path. The request goes
   through the CMS's HTTP API (`wp_remote_get`, Joomla's `HttpFactory`), so it honours the site's
   proxy and `WP_HTTP_BLOCK_EXTERNAL` settings; 3-second timeout; no redirects followed.

5. **Quota estimate** (under the setting). Cloudflare bills each source image + options once per
   calendar month, ignoring `format` and `quality`. On every page render, in every mode (Off
   included), the plugin computes what transform mode would request and records a 12-character
   hash per unique transformation in `edge-images/usage-<YYYY-MM>.txt` next to YOOtheme's image
   cache (`wp-content/uploads/yootheme/`, `media/yootheme/`)
   (no paths; this month and the previous one are kept; capped at 20,000). The customizer shows
   "up to N unique transformations" against the 5,000 free ones, with a warning from 80 %. It is
   an upper bound: browsers download one width of each srcset, and lazy images may never load.
   Customizer previews are not counted. YOOtheme's "Clear Cache" button does not reset it.
   Checked on the Woolberry pilot (30 pages): 2,187 recorded vs 2,137 unique transformations in
   the transform-mode HTML (+2.3 %: images YOOtheme resolves but does not print); stable across
   repeated renders. On the sandbox page: 24 recorded = 24 expected (60 URLs, WebP + original).

## Freeing disk space (transform mode)

Once **On** works (Zone check OK, pages show `/cdn-cgi/image/` URLs), press YOOtheme's own
**Settings → Advanced → Cache → Clear** to delete the variants it generated before. They do not
come back: the page HTML no longer links YOOtheme's image generator, and a `/cdn-cgi/image/`
request that reaches the server is redirected to the original, never generated. Only images the
guard keeps with YOOtheme (SVG, AVIF input, over 100 MB or 100 MP) are generated again.

Verified 2026-12-11 on the Woolberry pilot: 2,594 files / 225 MB → 0, still 0 after rendering the
30 pages in On mode (4,599 edge URLs, no generator URL). The same button also empties
`~theme/cache` (compiled CSS), which YOOtheme rebuilds on the next request; the quota estimate is
kept.

## Cache mode

For sites without Image Transformations (or that would rather not pay for them): YOOtheme keeps
generating the variants with GD, but each one gets a single, stable URL that a CDN, the browser
and a page cache can keep for a year.

**The problem it solves.** By default YOOtheme points a not-yet-generated variant at its PHP route
(`/index.php?yootheme=cache/…`, `/index.php/component/ajax?p=cache/…`) and switches to the static
file once it exists. The page HTML therefore changes after the first visit (a page cache can keep
the route URL forever), the route answers `Cache-Control: max-age=600, must-revalidate`, and a CDN
does not cache a URL without an image extension.

**What it does:**

1. Turns on YOOtheme's own *cache-friendly URLs* (`~theme.image_urls`) at runtime. Every variant
   is then `…/yootheme/cache/<xx>/<name>-<key>.<ext>?src=…&<ops>&hash=…` before and after it is
   generated: the web server serves the file if it exists and hands the request to YOOtheme if not.
2. Marks the generated response `Cache-Control: public, max-age=31536000, immutable` (an
   `app.request` middleware around YOOtheme's router). Safe because `<key>` hashes the source
   file, its operations and its modification time: a changed image gets a new URL.

3. Drops Joomla's session cookie from that response: Cloudflare does not cache a response that
   sets a cookie (`cf-cache-status: BYPASS`, seen on the first live run), and an image needs no
   session.

**Verified 2026-12-11** on the Joomla pilot behind a temporary Cloudflare tunnel (zone lvl99.pro,
no Image Transformations): variant URLs answered `MISS` then `HIT` with
`Cache-Control: public, max-age=31536000, immutable`. The cookie fix was verified locally only.

**Requires** WordPress permalinks, or Joomla SEF URLs **with URL rewriting** — the same condition
YOOtheme uses (`app.sef`). Without it the mode does nothing and the customizer says so.

**Files that already exist** are served by the web server, not PHP, so their cache header comes
from the server. Give `/yootheme/cache/` the same long lifetime there, e.g.:

- Apache (`.htaccess` in the site root). Keep the `<IfModule>` guard: without `mod_headers` a bare
  `Header` line makes Apache answer 500 for the whole site (seen on the official Joomla image).

  ```apache
  <IfModule mod_headers.c>
  <If "%{REQUEST_URI} =~ m#/yootheme/cache/#">
  Header set Cache-Control "public, max-age=31536000, immutable"
  </If>
  </IfModule>
  ```
- nginx: `location ~ /yootheme/cache/ { add_header Cache-Control "public, max-age=31536000, immutable"; try_files $uri /index.php?$args; }`
- Cloudflare: a Cache Rule for `http.request.uri.path contains "/yootheme/cache/"` with Edge TTL
  and Browser TTL overridden to 1 year (status 200 only).

## Requirements

- YOOtheme Pro **5.0.60 or later** (tested on 5.0.60). Below it the plugin stays inactive and images
  keep YOOtheme's own URLs: older versions have critical security holes (CVE-2026-102785 in the image
  handler, CVE-2026-154967 in GraphQL). WordPress admins see a notice; both CMSs say so under the setting.
- PHP 8.3+, WordPress 6.4+ or Joomla 5.4/6.
- Test/On: the site proxied by Cloudflare with **Images → Transformations → Enable for zone**.
  Free plan: 5,000 unique transformations/month (format/quality do not count), then $0.50/1,000.
- With **Test** mode: requests that carry `X-Edge-Images` get `Cache-Control: private, no-store`
  and `Vary: X-Edge-Images`, so a page cache or CDN that honours them never stores that version.
  Exclude the header in caches that ignore origin headers.

## Develop

```bash
composer install           # dev tools only; versions locked (same as dark-mode)
composer check             # pint + phpstan level 8 + pest
bin/build.sh               # dist/yoolab-edge-images-for-yootheme-pro-{wordpress,joomla}-<VERSION>.zip, the Joomla update
                           # feed (…-joomla-update.xml, attach it to every release) + SHA256SUMS
dev/clean-install.sh       # installs both zips on a fresh WordPress + Joomla and smoke-tests them
tests/sandbox/run.sh       # integration test on the shared sandbox (see the script header)
```

CI (`.github/workflows/ci.yml`) runs `composer check` and the build only: the integration suites
need YOOtheme Pro (commercial) and a real zone, so they stay local. Run the job locally with
`act -j check` before pushing. Dependabot updates wait 7 days after a release.

Live Cloudflare comparison (needs a zone and a temporary tunnel): `poc/cloudflare/` and
`poc/README.md`. `poc/` is the proof of concept and is not packaged.

## License

MIT (GPL-compatible, so it can be combined with WordPress and Joomla); see `LICENSE`. Releases up
to 0.2.0 were published under GPL-2.0-or-later and stay available under it. YOOtheme Pro is not
included; see `NOTICE`.
