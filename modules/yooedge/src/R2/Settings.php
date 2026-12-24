<?php

declare(strict_types=1);

namespace YooEdge\R2;

/**
 * R2 connection settings. Never stored in the YOOtheme theme config (saved whole on every
 * customizer save and exported with it): WordPress reads constants (wp-config.php) or environment
 * variables, Joomla also the system plugin's parameters. The secret never leaves this object
 * except to sign requests; describe() and every error omit it.
 */
final class Settings
{
    /** Setting name => constant / environment variable name. */
    public const NAMES = [
        'accountId' => 'EDGE_IMAGES_R2_ACCOUNT_ID',
        'accessKeyId' => 'EDGE_IMAGES_R2_ACCESS_KEY_ID',
        'secretAccessKey' => 'EDGE_IMAGES_R2_SECRET_ACCESS_KEY',
        'bucket' => 'EDGE_IMAGES_R2_BUCKET',
        'publicUrl' => 'EDGE_IMAGES_R2_PUBLIC_URL',
        'prefix' => 'EDGE_IMAGES_R2_PREFIX',
    ];

    public const DEFAULT_PREFIX = 'yootheme-cache';

    private static ?self $current = null;

    private function __construct(
        public readonly string $accountId,
        public readonly string $accessKeyId,
        #[\SensitiveParameter]
        private readonly string $secretAccessKey,
        public readonly string $bucket,
        public readonly string $publicUrl,
        public readonly string $prefix,
    ) {}

    /**
     * First non-empty value wins: constant, then environment, then CMS parameters.
     *
     * @param callable(string): ?string $constant  e.g. fn($n) => defined($n) ? (string) constant($n) : null
     * @param callable(string): ?string $env       e.g. fn($n) => getenv($n) ?: null
     * @param array<string, string> $params        CMS parameters keyed by setting name
     */
    public static function resolve(callable $constant, callable $env, array $params = []): self
    {
        $v = [];
        foreach (self::NAMES as $key => $name) {
            $v[$key] = '';
            foreach ([$constant($name), $env($name), $params[$key] ?? ''] as $value) {
                $v[$key] = trim((string) $value);
                if ($v[$key] !== '') {
                    break;
                }
            }
        }

        return new self(
            $v['accountId'],
            $v['accessKeyId'],
            $v['secretAccessKey'],
            $v['bucket'],
            rtrim($v['publicUrl'], '/'),
            trim($v['prefix'] !== '' ? $v['prefix'] : self::DEFAULT_PREFIX, '/'),
        );
    }

    public static function use(?self $settings): void
    {
        self::$current = $settings;
    }

    public static function current(): ?self
    {
        return self::$current;
    }

    /** @return list<string> what is missing or invalid; empty = usable. Never includes values. */
    public function problems(): array
    {
        $p = [];

        if (preg_match('/^[0-9a-f]{32}$/', $this->accountId) !== 1) {
            $p[] = self::NAMES['accountId'] . ' (32 hexadecimal characters)';
        }
        if ($this->accessKeyId === '') {
            $p[] = self::NAMES['accessKeyId'];
        }
        if ($this->secretAccessKey === '') {
            $p[] = self::NAMES['secretAccessKey'];
        }
        if (preg_match('/^[a-z0-9][a-z0-9-]{1,61}[a-z0-9]$/', $this->bucket) !== 1) {
            $p[] = self::NAMES['bucket'] . ' (3-63 lowercase letters, digits, hyphens)';
        }
        if (preg_match('#^https://[a-z0-9.-]+(:[0-9]+)?(/[A-Za-z0-9._~/-]*)?$#', $this->publicUrl) !== 1) {
            $p[] = self::NAMES['publicUrl'] . ' (https:// custom domain of the bucket)';
        }
        if (preg_match('#^[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)*$#', $this->prefix) !== 1 || str_contains($this->prefix, '..')) {
            $p[] = self::NAMES['prefix'] . ' (letters, digits, . _ - and /)';
        }

        return $p;
    }

    /** Identifies the bucket configuration (never the credentials): a new one gets a new index. */
    public function fingerprint(): string
    {
        return substr(hash('sha256', implode('|', [$this->accountId, $this->bucket, $this->publicUrl, $this->prefix])), 0, 12);
    }

    public function usable(): bool
    {
        return $this->problems() === [];
    }

    public function secret(): string
    {
        return $this->secretAccessKey;
    }

    /** Status line for the customizer: bucket and public URL only. */
    public function describe(): string
    {
        return "bucket {$this->bucket}, served from {$this->publicUrl}/{$this->prefix}/";
    }

    /** Keeps the secret out of var_dump()/print_r() output. */
    public function __debugInfo(): array
    {
        return ['bucket' => $this->bucket, 'publicUrl' => $this->publicUrl, 'prefix' => $this->prefix, 'secretAccessKey' => '[redacted]'];
    }
}
