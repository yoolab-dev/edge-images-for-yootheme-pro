<?php

declare(strict_types=1);

namespace YooEdge;

use YooEdge\R2\Check;
use YooEdge\R2\Client;
use YooEdge\R2\Index;
use YooEdge\R2\Settings;
use YOOtheme\Config;
use YOOtheme\Path;
use YOOtheme\Storage;
use YOOtheme\Url;

use function YOOtheme\app;

/** Adds the setting to Settings → Advanced, right below YOOtheme's own "Image URLs". */
final class CustomizerField
{
    public const NAME = 'edge_images';
    /** Public site root URL, set by the CMS adapters (YOOtheme only keeps the base path). */
    public const SITE_URL_KEY = 'edgeimages.siteUrl';
    private const FIELDS = 'customizer.panels.advanced.fields';
    public const R2_STORAGE_KEY = 'edge_images.r2_check';
    public const CACHE_NEEDS_PRETTY_URLS = 'Cache and R2 modes are inactive on this site: they need WordPress permalinks'
        . ' or Joomla SEF URLs with URL rewriting.';

    public function __construct(private Config $config) {}

    public function handle(): void
    {
        $fields = $this->config->get(self::FIELDS);

        if (!is_array($fields)) {
            return;
        }

        $fields = self::insert($fields);
        $version = $this->config->get(ThemeVersion::CONFIG_KEY);

        if (!ThemeVersion::supported($version)) {
            // The setting stays visible (and saved); the checks below would describe an inactive plugin.
            $fields[self::NAME]['description'] = htmlspecialchars(ThemeVersion::message($version), ENT_QUOTES | ENT_SUBSTITUTE, 'UTF-8');
            $this->config->set(self::FIELDS, $fields);

            return;
        }

        $r2 = $this->config->get(Mode::CONFIG_KEY) === Mode::R2;
        // R2 mode does not use Image Transformations: its own status replaces the zone check and quota.
        $fields[self::NAME]['description'] .= ' ' . ($r2 ? $this->r2Status() : ZoneCheck::describe($this->zoneStatus())
            . ' ' . UsageMeter::describe(UsageMeter::usage(ResolveListener::usageDir($this->config), time())));

        if (!$this->config->get(Mode::PRETTY_URLS_KEY)) {
            $fields[self::NAME]['description'] .= ' ' . self::CACHE_NEEDS_PRETTY_URLS;
        }
        $this->config->set(self::FIELDS, $fields);
    }

    /** @return array{ok: bool|null, reason: string, at: int, fresh: bool} */
    private function zoneStatus(): array
    {
        $storage = app(Storage::class);
        $cached = $storage->get(ZoneCheck::STORAGE_KEY);
        $image = self::absolute(
            (string) Url::to(Path::relative('~', '~assets/images/element-image-placeholder.png')),
            (string) $this->config->get(self::SITE_URL_KEY, ''),
        );
        $status = ZoneCheck::status(is_array($cached) ? $cached : null, ZoneCheck::probeUrl($image), [Http::class, 'get'], time());

        if ($status['fresh']) {
            $storage->set(ZoneCheck::STORAGE_KEY, ['ok' => $status['ok'], 'reason' => $status['reason'], 'at' => $status['at']]);

            if ($status['ok'] === false) {
                Log::warn('zone_check_failed', ['reason' => $status['reason']]);
            }
        }

        return $status;
    }

    /** Only when R2 mode is selected: the check writes a probe object (one Class A operation). */
    private function r2Status(): string
    {
        $settings = Settings::current();

        if ($settings === null) {
            return 'R2: not available on this site.';
        }
        if (!$settings->usable()) {
            return 'R2: ' . self::r2Describe(['ok' => false, 'reason' => 'missing or invalid: ' . implode(', ', $settings->problems()), 'at' => 0], 0);
        }

        $storage = app(Storage::class);
        $cached = $storage->get(self::R2_STORAGE_KEY);
        $cached = is_array($cached) && ($cached['fingerprint'] ?? '') === $settings->fingerprint() ? $cached : null;
        $now = time();

        if ($cached === null || $now - (int) ($cached['at'] ?? 0) > ($cached['ok'] ?? false ? ZoneCheck::TTL_OK : ZoneCheck::TTL_FAIL)) {
            $result = Check::run($settings, new Client($settings), [Check::class, 'fetch'], $now);
            $cached = ['ok' => $result['ok'], 'reason' => $result['reason'], 'at' => $now, 'fingerprint' => $settings->fingerprint()];
            $storage->set(self::R2_STORAGE_KEY, $cached);

            if (!$result['ok']) {
                Log::warn('r2_check_failed', ['reason' => Log::clip($result['reason'])]);
            }
        }

        $index = Index::forSettings(ResolveListener::usageDir($this->config), $settings);

        return 'R2: ' . self::r2Describe(['ok' => (bool) $cached['ok'], 'reason' => (string) $cached['reason'], 'at' => (int) $cached['at']], $index->count());
    }

    /** @param array{ok: bool, reason: string, at: int} $status */
    public static function r2Describe(array $status, int $uploaded): string
    {
        $text = $status['ok']
            ? $status['reason'] . '. ' . number_format($uploaded) . ' variants uploaded so far; new ones are copied after their first view.'
            : 'not working, images stay on this server (' . $status['reason'] . '). Set EDGE_IMAGES_R2_* in wp-config.php,'
                . ' the environment, or the Joomla plugin options.';

        return htmlspecialchars($text, ENT_QUOTES | ENT_SUBSTITUTE, 'UTF-8');
    }

    /** Url::to returns a path; complete it with the site's scheme and host. */
    public static function absolute(string $url, string $siteUrl): string
    {
        if (!str_starts_with($url, '/') || str_starts_with($url, '//')) {
            return $url;
        }

        $base = Urls::parse($siteUrl);

        return isset($base['scheme'], $base['host'])
            ? "{$base['scheme']}://{$base['host']}" . (isset($base['port']) ? ":{$base['port']}" : '') . $url
            : $url;
    }

    /**
     * @param array<string, mixed> $fields
     * @return array<string, mixed>
     */
    public static function insert(array $fields): array
    {
        $out = [];

        foreach ($fields as $name => $field) {
            if ($name !== self::NAME) {
                $out[$name] = $field;
            }

            if ($name === 'image_urls') {
                $out[self::NAME] = self::field();
            }
        }

        return $out + [self::NAME => self::field()];
    }

    /** @return array<string, mixed> */
    public static function field(): array
    {
        return [
            'label' => 'Edge Images',
            'description' => 'Test/On serve resized images through Cloudflare Image Transformations instead of'
                . ' generating them on this server; enable Transformations for the zone in Cloudflare first.'
                . ' Test only changes requests that send the X-Edge-Images header.'
                . ' Cache keeps YOOtheme\'s images but gives each one a stable URL that any CDN or page cache'
                . ' can keep for a year. R2 also copies each variant to your Cloudflare R2 bucket and serves'
                . ' it from the bucket\'s domain.',
            'type' => 'select',
            'options' => [
                'Off' => Mode::OFF,
                'Test (X-Edge-Images header only)' => Mode::TEST,
                'On' => Mode::ON,
                'Cache (stable, long-lived image URLs)' => Mode::CACHE,
                'R2 (cache mode + copy variants to a Cloudflare R2 bucket)' => Mode::R2,
            ],
        ];
    }
}
