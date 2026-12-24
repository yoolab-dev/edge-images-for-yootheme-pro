<?php

declare(strict_types=1);

namespace YooEdge\R2;

use YooEdge\Http;

/** The few R2 calls Edge Images needs (S3 API, SigV4), through the CMS's HTTP client. */
final class Client
{
    public const REGION = 'auto';
    public const TIMEOUT = 10;

    /** @var callable(): int */
    private $clock;

    /** @param (callable(): int)|null $clock */
    public function __construct(private readonly Settings $settings, ?callable $clock = null)
    {
        $this->clock = $clock ?? time(...);
    }

    /** Object key for a path relative to YOOtheme's image cache dir, e.g. `xx/name-key.webp`. */
    public function key(string $relative): ?string
    {
        $relative = ltrim($relative, '/');

        if ($relative === '' || str_contains($relative, '\\') || preg_match('#(^|/)\.\.?(/|$)#', $relative) === 1) {
            return null;
        }

        return $this->settings->prefix . '/' . $relative;
    }

    public function publicUrl(string $key): string
    {
        return $this->settings->publicUrl . '/' . self::encodePath($key);
    }

    /** @return array{status: int, type: string, body: string, error: string} */
    public function put(string $key, string $body, string $contentType, string $cacheControl): array
    {
        return $this->send('PUT', $key, ['content-type' => $contentType, 'cache-control' => $cacheControl], $body);
    }

    /** @return array{status: int, type: string, body: string, error: string} */
    public function head(string $key): array
    {
        return $this->send('HEAD', $key, [], '');
    }

    /** @return array{status: int, type: string, body: string, error: string} */
    public function delete(string $key): array
    {
        return $this->send('DELETE', $key, [], '');
    }

    /**
     * @param array<string, string> $headers
     * @return array{status: int, type: string, body: string, error: string}
     */
    private function send(string $method, string $key, array $headers, string $body): array
    {
        $url = 'https://' . $this->settings->accountId . '.r2.cloudflarestorage.com/'
            . $this->settings->bucket . '/' . self::encodePath($key);

        $signed = SigV4::sign(
            $method,
            $url,
            $headers,
            $body === '' ? SigV4::EMPTY_HASH : hash('sha256', $body),
            $this->settings->accessKeyId,
            $this->settings->secret(),
            self::REGION,
            ($this->clock)(),
        );

        return Http::request($method, $url, $signed, $body, self::TIMEOUT);
    }

    private static function encodePath(string $key): string
    {
        return implode('/', array_map('rawurlencode', explode('/', $key)));
    }
}
