<?php

declare(strict_types=1);

namespace YooEdge\R2;

use YooEdge\Http;

/**
 * Health check for R2 mode: the settings are complete, a probe object can be written with the
 * token, and it is served back through the bucket's public custom domain.
 */
final class Check
{
    public const PROBE = '.edge-images-probe.txt';

    /**
     * @param callable(string): array{status: int, type: string, body: string, error: string} $fetch public GET
     * @return array{ok: bool, reason: string}
     */
    public static function run(Settings $settings, Client $client, callable $fetch, int $now): array
    {
        $problems = $settings->problems();
        if ($problems !== []) {
            return ['ok' => false, 'reason' => 'missing or invalid: ' . implode(', ', $problems)];
        }

        $key = $settings->prefix . '/' . self::PROBE;
        $token = 'edge-images ' . $now;

        $put = $client->put($key, $token, 'text/plain', 'no-store');
        if ($put['status'] !== 200) {
            return ['ok' => false, 'reason' => self::putReason($put)];
        }

        // The query makes every check a fresh request through the public domain's cache.
        $get = $fetch($client->publicUrl($key) . '?t=' . $now);
        if ($get['status'] !== 200 || trim($get['body']) !== $token) {
            return ['ok' => false, 'reason' => 'the probe was written but the public URL '
                . $settings->publicUrl . ' did not serve it (HTTP ' . $get['status']
                . ($get['error'] !== '' ? ', ' . $get['error'] : '')
                . '): connect a custom domain to the bucket'];
        }

        return ['ok' => true, 'reason' => 'OK — ' . $settings->describe()];
    }

    /** @param array{status: int, type: string, body: string, error: string} $r */
    private static function putReason(array $r): string
    {
        return match (true) {
            $r['status'] === 0 => 'could not reach R2' . ($r['error'] !== '' ? " ({$r['error']})" : ''),
            $r['status'] === 401, $r['status'] === 403 => 'R2 refused the token (HTTP ' . $r['status'] . '): it needs Object Read & Write on this bucket',
            $r['status'] === 404 => 'bucket not found (HTTP 404): check the bucket name and account ID',
            default => 'R2 answered HTTP ' . $r['status'] . ' to the probe upload',
        };
    }

    /**
     * Public GET without credentials (the CMS transport, no redirects).
     *
     * @return array{status: int, type: string, body: string, error: string}
     */
    public static function fetch(string $url): array
    {
        return Http::request('GET', $url, ['User-Agent' => Http::USER_AGENT], '', 5);
    }
}
