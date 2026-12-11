<?php

declare(strict_types=1);

namespace YooEdge;

/**
 * Minimal HTTP for the zone check and R2: no redirects, no cookies. The request itself is made by
 * the CMS's HTTP API (WordPress: wp_remote_request, Joomla: HttpFactory), registered by each
 * adapter with self::useTransport(), so the shared core carries no HTTP client of its own.
 *
 * @phpstan-type Response array{status: int, type: string, body: string, error: string}
 * @phpstan-type Transport callable(string, string, array<string, string>, string, int): Response
 */
final class Http
{
    public const USER_AGENT = 'edge-images-zone-check';
    public const MAX_BODY = 65536;

    /** @var Transport|null */
    private static $transport = null;

    /** @param Transport|null $transport (method, url, headers, body, timeout) */
    public static function useTransport(?callable $transport): void
    {
        self::$transport = $transport;
    }

    /** @return Response */
    public static function get(string $url, int $timeout = 3): array
    {
        return self::request('GET', $url, ['Accept' => 'application/json', 'User-Agent' => self::USER_AGENT], '', $timeout);
    }

    /**
     * @param array<string, string> $headers
     * @return Response body cut to MAX_BODY
     */
    public static function request(string $method, string $url, array $headers, string $body, int $timeout): array
    {
        if (self::$transport === null) {
            return ['status' => 0, 'type' => '', 'body' => '', 'error' => 'no HTTP client registered by the CMS adapter'];
        }

        $response = (self::$transport)($method, $url, $headers, $body, $timeout);
        $response['body'] = substr($response['body'], 0, self::MAX_BODY);

        return $response;
    }
}
