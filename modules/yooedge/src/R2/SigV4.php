<?php

declare(strict_types=1);

namespace YooEdge\R2;

/**
 * AWS Signature Version 4 for header-signed S3 requests (R2's S3 API), without an SDK.
 * Pure: the caller supplies the time, so the result is reproducible in tests.
 */
final class SigV4
{
    public const ALGORITHM = 'AWS4-HMAC-SHA256';
    public const EMPTY_HASH = 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855';

    /**
     * Returns $headers plus x-amz-date, x-amz-content-sha256 and Authorization. Every header passed
     * in (and host, taken from the URL) is signed.
     *
     * @param array<string, string> $headers
     * @return array<string, string>
     */
    public static function sign(
        string $method,
        string $url,
        array $headers,
        string $payloadHash,
        string $accessKeyId,
        string $secretAccessKey,
        string $region,
        int $time,
        string $service = 's3',
    ): array {
        $parts = parse_url($url); // phpcs:ignore WordPress.WP.AlternativeFunctions.parse_url_parse_url -- pure, CMS-independent signing.
        if (!is_array($parts) || !isset($parts['host'])) {
            throw new \InvalidArgumentException('SigV4: URL without a host');
        }

        $host = $parts['host'] . (isset($parts['port']) ? ':' . $parts['port'] : '');
        $amzDate = gmdate('Ymd\THis\Z', $time);
        $day = substr($amzDate, 0, 8);

        $headers['x-amz-date'] = $amzDate;
        $headers['x-amz-content-sha256'] = $payloadHash;

        $canonical = ['host' => $host];
        foreach ($headers as $name => $value) {
            $canonical[strtolower($name)] = trim((string) preg_replace('/\s+/', ' ', $value));
        }
        ksort($canonical, SORT_STRING);

        $signedHeaders = implode(';', array_keys($canonical));
        $canonicalHeaders = '';
        foreach ($canonical as $name => $value) {
            $canonicalHeaders .= "{$name}:{$value}\n";
        }

        $request = implode("\n", [
            strtoupper($method),
            self::canonicalUri($parts['path'] ?? '/'),
            self::canonicalQuery($parts['query'] ?? ''),
            $canonicalHeaders,
            $signedHeaders,
            $payloadHash,
        ]);

        $scope = "{$day}/{$region}/{$service}/aws4_request";
        $toSign = implode("\n", [self::ALGORITHM, $amzDate, $scope, hash('sha256', $request)]);

        $key = hash_hmac('sha256', $day, 'AWS4' . $secretAccessKey, true);
        $key = hash_hmac('sha256', $region, $key, true);
        $key = hash_hmac('sha256', $service, $key, true);
        $key = hash_hmac('sha256', 'aws4_request', $key, true);
        $signature = hash_hmac('sha256', $toSign, $key);

        $headers['Authorization'] = self::ALGORITHM . " Credential={$accessKeyId}/{$scope}, "
            . "SignedHeaders={$signedHeaders}, Signature={$signature}";

        return $headers;
    }

    /** S3 style: each segment encoded once (RFC 3986), slashes kept. */
    public static function canonicalUri(string $path): string
    {
        $path = $path === '' ? '/' : $path;

        return implode('/', array_map(static fn(string $s): string => rawurlencode(rawurldecode($s)), explode('/', $path)));
    }

    public static function canonicalQuery(string $query): string
    {
        if ($query === '') {
            return '';
        }

        $pairs = [];
        foreach (explode('&', $query) as $pair) {
            [$name, $value] = array_pad(explode('=', $pair, 2), 2, '');
            $pairs[] = [rawurlencode(rawurldecode($name)), rawurlencode(rawurldecode($value))];
        }
        usort($pairs, static fn(array $a, array $b): int => [$a[0], $a[1]] <=> [$b[0], $b[1]]);

        return implode('&', array_map(static fn(array $p): string => "{$p[0]}={$p[1]}", $pairs));
    }
}
