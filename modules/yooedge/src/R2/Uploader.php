<?php

declare(strict_types=1);

namespace YooEdge\R2;

use YooEdge\CacheHeaders;
use YooEdge\Log;

/**
 * Copies variants to R2 after the response is sent. YOOtheme writes a new variant to its cache
 * dir only while it streams the image body, so nothing can be uploaded earlier in the request.
 *
 * Each request uploads a few files within a time budget; a failure pauses all uploads for a
 * few minutes so a wrong token or an R2 outage does not slow down every page view.
 */
final class Uploader
{
    public const MAX_PER_REQUEST = 10;
    public const BUDGET_SECONDS = 8.0;
    public const MAX_BYTES = 20 * 1024 * 1024;
    public const BACKOFF_SECONDS = 300;
    public const TYPES = [
        'avif' => 'image/avif',
        'gif' => 'image/gif',
        'jpeg' => 'image/jpeg',
        'jpg' => 'image/jpeg',
        'png' => 'image/png',
        'webp' => 'image/webp',
    ];

    /** @var array<string, true> */
    private static array $queue = [];
    private static bool $hooked = false;

    /** Queues a variant (`xx/name-key.ext`); one shutdown handler uploads the queue. */
    public static function queue(string $relative, Settings $settings, string $cacheDir, string $indexBaseDir): void
    {
        if (!Index::valid($relative) || count(self::$queue) >= self::MAX_PER_REQUEST) {
            return;
        }

        self::$queue[$relative] = true;

        if (!self::$hooked) {
            self::$hooked = true;
            register_shutdown_function(static function () use ($settings, $cacheDir, $indexBaseDir): void {
                $queue = array_keys(self::$queue);
                self::$queue = [];
                self::onShutdown($queue, $settings, $cacheDir, $indexBaseDir);
            });
        }
    }

    /** @return list<string> */
    public static function queued(): array
    {
        return array_keys(self::$queue);
    }

    /** @param list<string> $queue */
    private static function onShutdown(array $queue, Settings $settings, string $cacheDir, string $indexBaseDir): void
    {
        try {
            $index = Index::forSettings($indexBaseDir, $settings);
            $todo = array_values(array_filter($queue, static fn(string $r): bool => !$index->has($r)));

            if ($todo === [] || self::pausedUntil($index->dir(), time()) > 0) {
                return;
            }

            // Let the visitor go before talking to R2 (PHP-FPM, LiteSpeed). Elsewhere (mod_php) the
            // body is already sent, but the connection stays open while files upload: up to the budget
            // below plus one request timeout, since the budget is checked before each file.
            ignore_user_abort(true);
            if (function_exists('fastcgi_finish_request')) {
                fastcgi_finish_request();
            } elseif (function_exists('litespeed_finish_request')) {
                litespeed_finish_request();
            }

            self::upload($todo, new Client($settings), $index, $cacheDir, time(...), static fn(): float => microtime(true));
        } catch (\Throwable $e) {
            Log::warnThrottled('r2_upload_failed', ['reason' => Log::clip($e->getMessage())], 300);
        }
    }

    /**
     * @param list<string> $relatives
     * @param callable(): int $now
     * @param callable(): float $clock seconds, for the time budget
     * @return array{uploaded: int, failed: string}
     */
    public static function upload(array $relatives, Client $client, Index $index, string $cacheDir, callable $now, callable $clock): array
    {
        $index->prepare();
        $start = $clock();
        $uploaded = 0;

        foreach (array_slice($relatives, 0, self::MAX_PER_REQUEST) as $relative) {
            if ($clock() - $start > self::BUDGET_SECONDS) {
                break;
            }

            $type = self::TYPES[strtolower(pathinfo($relative, PATHINFO_EXTENSION))] ?? null;
            $key = $client->key($relative);
            $file = rtrim($cacheDir, '/') . '/' . $relative;

            if ($type === null || $key === null || $index->has($relative) || !is_file($file) || filesize($file) > self::MAX_BYTES) {
                continue;
            }

            $body = self::read($file);
            if ($body === '') {
                continue;
            }

            $response = $client->put($key, $body, $type, CacheHeaders::VALUE);

            if ($response['status'] !== 200) {
                $reason = $response['status'] === 0
                    ? 'could not reach R2: ' . $response['error']
                    : 'R2 answered HTTP ' . $response['status'];
                self::pause($index->dir(), $now());
                Log::warnThrottled('r2_upload_failed', ['reason' => Log::clip($reason), 'variant' => Log::clip($relative)], 300);

                return ['uploaded' => $uploaded, 'failed' => $reason];
            }

            try {
                $index->add($relative);
            } catch (\RuntimeException $e) {
                self::pause($index->dir(), $now());

                throw $e;
            }
            $uploaded++;
        }

        return ['uploaded' => $uploaded, 'failed' => ''];
    }

    /**
     * The whole file, or '' to try again on a later request. YOOtheme writes a variant under an
     * exclusive lock, so a file still being written cannot be locked here: uploading half of it
     * would publish a cut image, cached for a year.
     */
    private static function read(string $file): string
    {
        // phpcs:disable WordPress.WP.AlternativeFunctions -- needs flock(); a local file in YOOtheme's cache dir, shared with Joomla.
        $handle = @fopen($file, 'r');
        if ($handle === false) {
            return '';
        }

        try {
            return flock($handle, LOCK_SH | LOCK_NB) ? (string) stream_get_contents($handle) : '';
        } finally {
            fclose($handle);
        }
        // phpcs:enable WordPress.WP.AlternativeFunctions
    }

    /** Seconds left in the pause after a failed upload; 0 = uploads allowed. */
    public static function pausedUntil(string $indexDir, int $now): int
    {
        $marker = $indexDir . '/paused';
        $at = is_file($marker) ? filemtime($marker) : false;

        return $at === false ? 0 : max(0, $at + self::BACKOFF_SECONDS - $now);
    }

    private static function pause(string $indexDir, int $now): void
    {
        // phpcs:disable WordPress.WP.AlternativeFunctions -- marker next to the index; shared with Joomla.
        if (is_dir($indexDir) || @mkdir($indexDir, 0755, true)) {
            @touch($indexDir . '/paused', $now);
        }
        // phpcs:enable WordPress.WP.AlternativeFunctions
    }
}
