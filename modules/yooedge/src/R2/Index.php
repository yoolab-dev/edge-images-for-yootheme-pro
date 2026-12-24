<?php

declare(strict_types=1);

namespace YooEdge\R2;

/**
 * Which variants are already in the bucket, as paths relative to YOOtheme's image cache dir
 * (`xx/name-key.ext`). Variant names never change content (their key hashes the source, the
 * operations and the mtime), so an entry stays valid until the bucket itself is emptied.
 *
 * One directory per bucket configuration (Settings::fingerprint), so switching bucket or domain
 * starts from an empty index. Sharded by the two-character folder YOOtheme already uses: a page
 * reads only the shards of the images it shows.
 */
final class Index
{
    public const VARIANT = '#^[0-9a-f]{2}/[^/\\\\\x00-\x1f]+$#';

    /** @var array<string, array<string, true>> shard => entries read in this request */
    private array $shards = [];

    public function __construct(private readonly string $dir) {}

    public static function forSettings(string $baseDir, Settings $settings): self
    {
        return new self(rtrim($baseDir, '/') . '/r2-' . $settings->fingerprint());
    }

    public function dir(): string
    {
        return $this->dir;
    }

    public static function valid(string $relative): bool
    {
        return preg_match(self::VARIANT, $relative) === 1 && !str_starts_with(basename($relative), '.');
    }

    public function has(string $relative): bool
    {
        if (!self::valid($relative)) {
            return false;
        }

        $shard = substr($relative, 0, 2);
        $this->shards[$shard] ??= self::parse($this->readFile($this->file($shard)));

        return isset($this->shards[$shard][$relative]);
    }

    /**
     * Makes sure the index can be written. Call it before uploading: a variant that cannot be
     * recorded would be uploaded again on every page view.
     */
    public function prepare(): void
    {
        // phpcs:disable WordPress.WP.AlternativeFunctions -- shared with Joomla, see add().
        if (!is_dir($this->dir) && !@mkdir($this->dir, 0755, true) && !is_dir($this->dir)) {
            throw new \RuntimeException('cannot create the R2 index directory');
        }
        if (!is_writable($this->dir)) {
            throw new \RuntimeException('the R2 index directory is not writable');
        }
        // phpcs:enable WordPress.WP.AlternativeFunctions
    }

    /** Appends entries under an exclusive lock; concurrent requests may add the same one. */
    public function add(string $relative): void
    {
        if (!self::valid($relative)) {
            throw new \InvalidArgumentException('not a variant path');
        }

        $this->prepare();
        $shard = substr($relative, 0, 2);
        $file = $this->file($shard);

        // Plain PHP file calls on purpose: concurrent requests append to the same file, which
        // needs flock(); WP_Filesystem has no locking, and this core is shared with Joomla.
        // phpcs:disable WordPress.WP.AlternativeFunctions
        $handle = @fopen($file, 'c+');
        if ($handle === false) {
            throw new \RuntimeException('cannot open the R2 index');
        }

        try {
            flock($handle, LOCK_EX);
            $known = self::parse((string) stream_get_contents($handle));

            if (!isset($known[$relative])) {
                fseek($handle, 0, SEEK_END);
                $line = $relative . "\n";
                // A full disk: without this check the variant would be uploaded on every page view.
                if (@fwrite($handle, $line) !== strlen($line) || !fflush($handle)) {
                    throw new \RuntimeException('cannot write the R2 index');
                }
                $known[$relative] = true;
            }
        } finally {
            flock($handle, LOCK_UN);
            fclose($handle);
        }
        // phpcs:enable WordPress.WP.AlternativeFunctions

        $this->shards[$shard] = $known;
    }

    /** Variants recorded so far (all shards). */
    public function count(): int
    {
        $count = 0;
        foreach (glob($this->dir . '/*.txt') ?: [] as $file) {
            $count += count(self::parse($this->readFile($file)));
        }

        return $count;
    }

    private function file(string $shard): string
    {
        return $this->dir . '/' . $shard . '.txt';
    }

    private function readFile(string $file): string
    {
        $data = is_file($file) ? file_get_contents($file) : '';

        return $data === false ? '' : $data;
    }

    /** @return array<string, true> */
    private static function parse(string $data): array
    {
        $entries = [];
        foreach (explode("\n", $data) as $line) {
            if ($line !== '' && self::valid($line)) {
                $entries[$line] = true;
            }
        }

        return $entries;
    }
}
