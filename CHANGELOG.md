# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses
[Semantic Versioning](https://semver.org/).

## [Unreleased]

### Added

- R2 mode (in progress, not released): cache mode plus a copy of each YOOtheme image variant in
  a Cloudflare R2 bucket, served from the bucket's custom domain once uploaded. Credentials come
  from `EDGE_IMAGES_R2_*` constants or environment variables (WordPress) or the plugin's options
  (Joomla), never from the theme configuration. Uploads run after the response, a few per request,
  and pause for five minutes after a failure. Signed with AWS Signature V4, no SDK.

- Joomla shows new versions under System → Update → Extensions. Sites on 0.3.1 or older have to
  install the next version by hand once.

### Changed

- **New name: Yoolab Edge Images for YOOtheme Pro** (was Edge Images for YOOtheme Pro). The
  repository, the release files and the Joomla update feed start with
  `yoolab-edge-images-for-yootheme-pro`. Settings, `EDGE_IMAGES_R2_*` names and the `X-Edge-Images`
  header do not change.
  - WordPress: the plugin folder and text domain are now `yoolab-edge-images-for-yootheme-pro`, so
    WordPress sees 0.3.1 and older as another plugin. Install and activate the new copy, then
    deactivate and delete the older one; the new copy waits while the older one is active.
  - Joomla: same element (`edgeimages`), so the new version installs over the old one.
- **Requires YOOtheme Pro 5.0.60 or later.** Older versions have critical security holes, one of
  them in the image handler this plugin builds on (CVE-2026-102785, CVE-2026-154967). Below 5.0.60
  the plugin stays inactive and images keep YOOtheme's own URLs. A notice in the WordPress admin
  and a text under the setting (both CMSs) say why.
- **Requires PHP 8.3 or newer** (was 8.1). PHP 8.1 is out of support and 8.2 ends on 2026-12-31. WordPress refuses to activate the plugin on older PHP (`Requires PHP`); on Joomla the installer now refuses to install or update it there.
- **Author:** Lucas C.S. (https://github.com/lucascouts) in the WordPress plugin header and the
  Joomla manifest, which showed no author before.

## [0.3.1] — 2026-12-11

### Fixed

- Transform mode: an image replaced under the same file name kept its old variants at
  Cloudflare until the cache expired. The source URL now carries YOOtheme's `cachekey` (which
  includes the file's modification time) as `?v=…`, so a replaced image gets new URLs, as with
  YOOtheme's own cache. Only hexadecimal keys are passed through. Verified on a real
  Cloudflare zone: the version is part of the cache key and reaches the origin.

### Verified

- Unit tests, PHPStan level 8, Pint; sandbox suite; real builder pages on a fresh WordPress and
  Joomla carry `?v=` and change it when the original's file time changes; live Cloudflare check
  (see README); clean install of both zips; upgrade from 0.3.0 on both CMSs.

## [0.3.0] — 2026-12-11

### Changed

- **License: MIT** (was GPL-2.0-or-later). Code, WordPress and Joomla packages. Releases up to
  0.2.0 keep their GPL-2.0-or-later grant.

### Added

- `readme.txt` in the WordPress package (WordPress.org format, with the External services
  section).

### Changed (WordPress Plugin Check: 20 errors and 4 warnings → none)

- The zone check uses the CMS's HTTP API (`wp_remote_get`, Joomla's `HttpFactory`) instead of
  PHP curl, so it honours the site's proxy and `WP_HTTP_BLOCK_EXTERNAL` settings and no longer
  needs the curl extension.
- URL parsing uses `wp_parse_url` on WordPress; `bootstrap.php` refuses direct access; the
  WordPress package keeps `composer.json` next to `vendor/`; the request path is unslashed.
- Usage-meter errors no longer put file paths in exception messages; the directory is a separate
  log field. Plain file calls that need `flock` are annotated with the reason.

### Verified

- WordPress Plugin Check 2.2.0: no errors. Unit tests, PHPStan level 8, Pint; zone-check transport
  exercised on WordPress and Joomla (no redirects followed, plugin user agent sent, connection
  errors reported); sandbox integration suite; clean install of both zips; upgrade from 0.2.0 on
  both CMSs (`dev/upgrade-test.sh`, web server probed for the new code).

## [0.2.0] — 2026-12-11

### Added

- **Quota estimate** under the setting: unique Cloudflare transformations the site's pages ask
  for this calendar month (format and quality excluded, as Cloudflare bills), against the
  5,000 free ones, with a warning from 80 %. Counted in every mode, so it is known before
  transform mode is switched on. Stored next to YOOtheme's image cache, so its "Clear Cache"
  button does not reset it.

### Fixed

- Package file times now come from the release commit instead of a fixed 2000-01-01. With equal
  times, a PHP opcache that checks timestamps kept running the previous version after a manual
  file copy (FTP, rsync). Updates through the WordPress or Joomla installer were not affected:
  both invalidate the opcache. Zips stay reproducible per commit.

### Documentation

- Freeing disk space: with transform mode On, YOOtheme's own Clear Cache removes the old
  variants for good (verified: 225 MB → 0 on the pilot, nothing regenerated).

## [0.1.0] — 2026-12-11

First packaged version, for WordPress and Joomla with YOOtheme Pro 5.0.

### Added

- **Setting** in the YOOtheme customizer, Settings → Advanced → **Edge Images**, right below
  *Image URLs*: Off / Test / On / Cache.
- **Transform mode (Test/On):** YOOtheme's resized images (thumbnails, srcset widths, WebP/AVIF)
  are served through Cloudflare Image Transformations (`/cdn-cgi/image/…`) instead of being
  generated with GD on the server. *Test* only changes requests that send the `X-Edge-Images`
  header, so both outputs can be compared on the live site.
  - WebP output uses YOOtheme's quality minus 5, which matches GD's file sizes more closely.
  - Guards: every URL carries `onerror=redirect`; originals Cloudflare cannot read (SVG, AVIF
    input, over 100 MB or 100 megapixels) stay with YOOtheme; the customizer preview is never
    rewritten.
  - Origin fallback: a `/cdn-cgi/image/…` request that reaches the site (Transformations off)
    is redirected to the original image and logged.
  - Zone check under the setting tells whether Cloudflare transforms images for the site.
- **Cache mode:** YOOtheme keeps generating the variants, but each one gets a single stable URL
  (YOOtheme's cache-friendly URLs) and the generated response is
  `Cache-Control: public, max-age=31536000, immutable`, so any CDN, browser or page cache can
  keep it for a year. Needs WordPress permalinks or Joomla SEF URLs with URL rewriting.

### Security

- Pages requested with `X-Edge-Images` are sent `private, no-store` with `Vary`, so a shared
  cache never stores the test version.
- The zone-check message is HTML-escaped; the origin-fallback log is throttled and clipped.

### Verified

- Unit tests, PHPStan level 8, Pint; integration tests on WordPress and Joomla sandboxes; a
  30-page pilot on the Woolberry starter (2,593 variants, none generated by GD); live Cloudflare
  checks for both modes; clean install of both zips (`dev/clean-install.sh`).
