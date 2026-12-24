<?php

declare(strict_types=1);

use YooEdge\Http;
use YooEdge\R2\Settings;

/** PNG with only a signature + IHDR: enough for getimagesize, any declared size, a few bytes. */
function edgePngHeader(int $w, int $h): string
{
    $ihdr = 'IHDR' . pack('NNCCCCC', $w, $h, 8, 2, 0, 0, 0);

    return "\x89PNG\r\n\x1a\n" . pack('N', 13) . $ihdr . pack('N', crc32($ihdr));
}

function edgeTmpFile(string $name, string $bytes): string
{
    $dir = sys_get_temp_dir() . '/edge-images-test-' . getmypid();
    is_dir($dir) || mkdir($dir);
    file_put_contents("$dir/$name", $bytes);

    return "$dir/$name";
}

const EDGE_R2_ACCOUNT = '0123456789abcdef0123456789abcdef';

function edgeR2Settings(array $over = []): Settings
{
    $values = $over + [
        'EDGE_IMAGES_R2_ACCOUNT_ID' => EDGE_R2_ACCOUNT,
        'EDGE_IMAGES_R2_ACCESS_KEY_ID' => 'AKIDEXAMPLE',
        'EDGE_IMAGES_R2_SECRET_ACCESS_KEY' => 'top-secret-value',
        'EDGE_IMAGES_R2_BUCKET' => 'edge-test',
        'EDGE_IMAGES_R2_PUBLIC_URL' => 'https://img.example.net/',
    ];

    return Settings::resolve(fn(string $n) => $values[$n] ?? null, fn() => null);
}

/** Records every request; answers from $answer(method, url). */
function edgeR2Transport(callable $answer, array &$log): void
{
    Http::useTransport(function (string $method, string $url, array $headers, string $body, int $timeout) use ($answer, &$log): array {
        $log[] = compact('method', 'url', 'headers', 'body');

        return $answer($method, $url) + ['type' => '', 'body' => '', 'error' => ''];
    });
}
