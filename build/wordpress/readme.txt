=== Yoolab Edge Images for YOOtheme Pro ===
Contributors: lucascouts
Tags: yootheme, cloudflare, images, cdn, cache
Requires at least: 6.4
Tested up to: 7.2
Requires PHP: 8.3
Stable tag: {{VERSION}}
License: MIT
License URI: https://opensource.org/license/mit

Serves YOOtheme Pro's resized images through Cloudflare instead of generating them on your server, or gives them stable cache-friendly URLs.

== Description ==

YOOtheme Pro writes several resized copies of every image (thumbnails, srcset widths, WebP/AVIF) into its cache folder and generates each one with PHP the first time a visitor asks for it. On a large site that means gigabytes of files, slow first visits, and image URLs that page caches and CDNs often freeze or break.

Edge Images adds one setting to the YOOtheme customizer (Settings → Advanced → Edge Images):

* **On** — every resized image is served by [Cloudflare Image Transformations](https://developers.cloudflare.com/images/transform-images/). Your server only serves the originals; nothing is generated or stored locally.
* **Test** — the same, but only for requests that carry an `X-Edge-Images` header, so you can compare on the live site before switching.
* **Cache** — no Cloudflare feature needed: YOOtheme still generates each image once, but its URL becomes stable and is sent with a one-year `immutable` cache header, so any CDN or page cache can keep it.
* **Off** — YOOtheme's default behaviour.

Safety nets:

* If Cloudflare cannot transform an image (quota reached, unsupported file), the visitor is redirected to the original image instead of a broken one.
* Images that Cloudflare cannot read (AVIF or SVG originals, very large files) stay with YOOtheme.
* The customizer preview is never changed.
* A zone check under the setting tells you whether Image Transformations is enabled for your site.
* A quota estimate under the setting shows how many unique transformations your pages ask for this month, against the 5,000 included in Cloudflare's free plan.

Requires YOOtheme Pro 5.0.60 or later (sold separately by YOOtheme GmbH). For the On and Test modes the site must be proxied by Cloudflare with Images → Transformations enabled for the zone.

Yoolab Edge Images for YOOtheme Pro is not affiliated with or endorsed by YOOtheme GmbH. "YOOtheme" is a trademark of its owners. "Cloudflare" is a trademark of Cloudflare, Inc.

Source code, issues and a Joomla version: https://github.com/yoolab-dev/yoolab-edge-images-for-yootheme-pro

== Installation ==

1. Install and activate the plugin.
2. Open the YOOtheme customizer → Settings → Advanced → Edge Images.
3. Read the zone check under the setting. If it says "OK", choose **Test**, compare a few pages with a browser extension that sends the `X-Edge-Images: 1` header, then choose **On**.
4. Without Cloudflare Image Transformations, choose **Cache** (needs pretty permalinks).
5. Optional: once **On** works, YOOtheme's own "Clear Cache" button removes the old resized copies; they are not generated again.

== Frequently Asked Questions ==

= Does it cost anything? =

The plugin is free. Cloudflare's free plan includes 5,000 unique transformations per month; beyond that Cloudflare bills per 1,000. Format and quality changes do not count as new transformations. The estimate under the setting helps you decide before switching on.

= What happens if Cloudflare stops transforming? =

Every transformed URL asks Cloudflare to redirect to the original image on error, and a request that reaches your server without being transformed is redirected to the original too, and logged.

= Does it work with page caches and other CDNs? =

Yes. On mode needs no generated files at all; Cache mode exists precisely for page caches and CDNs.

= Does it change my images in the editor? =

No. The customizer preview always shows YOOtheme's own output.

== External services ==

This plugin relies on Cloudflare, Inc. when the **On** or **Test** mode is selected.

* **Image Transformations.** Image URLs in your pages point to `/cdn-cgi/image/…` on your own domain. Visitors' browsers request them from Cloudflare, which fetches the original image from your site and returns the resized copy. Cloudflare receives the visitor's request (as for any page on a Cloudflare-proxied site) and the image path. Nothing is sent when the mode is Off or Cache.
* **Zone check.** When the YOOtheme customizer opens, your server requests one 1×1 transformation of YOOtheme's placeholder image from your own domain, to check that Image Transformations is enabled. No personal data is sent.

Cloudflare terms: https://www.cloudflare.com/website-terms/ · privacy policy: https://www.cloudflare.com/privacypolicy/

== Upgrade Notice ==

= 0.4.0 =
New name and folder. Coming from 0.3.1 or older (GitHub): install and activate this copy, then deactivate and delete the older one. Settings are kept.

== Changelog ==

The full changelog is in CHANGELOG.md on GitHub: https://github.com/yoolab-dev/yoolab-edge-images-for-yootheme-pro/blob/main/CHANGELOG.md

= 0.3.1 =
* Fix: an image replaced under the same file name now gets new Cloudflare URLs at once, instead of showing the old version until the cache expires.

= 0.3.0 =
* License: MIT.
* The zone check uses the WordPress HTTP API, so it honours proxy and blocked-request settings.
* Passes the WordPress Plugin Check.

= 0.2.0 =
* Quota estimate under the setting.
* Packages are safe for PHP's opcache on update.

= 0.1.0 =
* First release: transform mode (Off / Test / On), cache mode, zone check, origin fallback.
