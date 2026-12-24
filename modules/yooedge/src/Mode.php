<?php

declare(strict_types=1);

namespace YooEdge;

/**
 * The customizer setting `~theme.edge_images`: '' (off, default), 'test', 'on', 'cache' or 'r2'.
 * Test and On are transform mode; Test lets an admin compare both outputs on the live site: only
 * requests that carry the X-Edge-Images header get Cloudflare URLs. Cache keeps YOOtheme's own
 * variants but gives them stable, long-lived URLs any CDN can cache. R2 is cache mode plus a copy of
 * each variant in a Cloudflare R2 bucket, served from the bucket's domain once uploaded.
 */
final class Mode
{
    public const OFF = '';
    public const TEST = 'test';
    public const ON = 'on';
    public const CACHE = 'cache';
    public const R2 = 'r2';
    public const CONFIG_KEY = '~theme.edge_images';
    public const TEST_HEADER = 'HTTP_X_EDGE_IMAGES';
    /**
     * YOOtheme's own flag for `…/yootheme/cache/<file>?…` image URLs: WordPress permalinks, or
     * Joomla SEF URLs with URL rewriting.
     */
    public const PRETTY_URLS_KEY = 'app.sef';

    /** @param array<string, mixed> $server usually $_SERVER */
    public static function active(mixed $setting, array $server, bool $isCustomizer): bool
    {
        // The customizer previews unsaved changes; YOOtheme marks those URLs `cache=false`.
        if ($isCustomizer) {
            return false;
        }

        return match ($setting) {
            self::ON => true,
            self::TEST => !empty($server[self::TEST_HEADER]),
            default => false,
        };
    }

    /** Cache mode needs URLs that end in the image file, so the CDN sees an image extension. */
    public static function cache(mixed $setting, bool $prettyUrls): bool
    {
        return ($setting === self::CACHE || $setting === self::R2) && $prettyUrls;
    }

    /** R2 mode builds on cache mode: same URLs until a variant is in the bucket. */
    public static function r2(mixed $setting, bool $prettyUrls): bool
    {
        return $setting === self::R2 && $prettyUrls;
    }

    /**
     * Response headers for a request that carries the test header: its HTML differs from what
     * other visitors get, so no page cache or CDN may store it.
     *
     * @param array<string, mixed> $server
     * @return array<string, string>
     */
    public static function testResponseHeaders(array $server): array
    {
        return empty($server[self::TEST_HEADER]) ? [] : ['Cache-Control' => 'private, no-store', 'Vary' => 'X-Edge-Images'];
    }
}
