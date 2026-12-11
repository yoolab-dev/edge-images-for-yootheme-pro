<?php

declare(strict_types=1);

// DEV ONLY: a fake R2 for dev/r2-local-test.sh. Copied into the installed plugin's modules/ dir
// inside the disposable test stack; never packaged (bin/build.sh ships modules/yooedge only).
// It replaces the HTTP transport: PUTs to <account>.r2.cloudflarestorage.com are checked
// (SigV4 header shape, payload hash) and stored under <web root>/fake-r2/objects/.
// Creating <web root>/fake-r2/fail makes it answer 403.

namespace EdgeImagesDev;

defined('_JEXEC') || defined('ABSPATH') || exit();

use YooEdge\Http;
use YooEdge\R2\Settings;

final class FakeR2
{
    public const ACCOUNT = 'abababababababababababababababab';

    public static function install(): void
    {
        static $done = false;
        if ($done) {
            return;
        }
        $done = true;

        Settings::use(Settings::resolve(fn() => null, fn() => null, [
            'accountId' => self::ACCOUNT,
            'accessKeyId' => 'AKIDFAKE',
            'secretAccessKey' => 'fake-secret',
            'bucket' => 'edge-local',
            'publicUrl' => 'https://img.r2.test',
        ]));
        Http::useTransport([self::class, 'request']);
    }

    /** @param array<string, string> $headers */
    public static function request(string $method, string $url, array $headers, string $body, int $timeout): array
    {
        $dir = (defined('ABSPATH') ? ABSPATH : JPATH_ROOT . '/') . 'fake-r2';
        $prefix = 'https://' . self::ACCOUNT . '.r2.cloudflarestorage.com/edge-local/';
        $status = match (true) {
            is_file("$dir/fail") => 403,
            $method !== 'PUT' || !str_starts_with($url, $prefix) => 400,
            !str_starts_with($headers['Authorization'] ?? '', 'AWS4-HMAC-SHA256 Credential=AKIDFAKE/') => 401,
            ($headers['x-amz-content-sha256'] ?? '') !== hash('sha256', $body) => 400,
            default => 200,
        };

        $key = rawurldecode(substr($url, strlen($prefix)));
        @mkdir("$dir/objects/" . dirname($key), 0777, true);
        file_put_contents("$dir/requests.log", "$status $method $key " . ($headers['content-type'] ?? '') . ' ' . ($headers['cache-control'] ?? '') . "\n", FILE_APPEND | LOCK_EX);
        if ($status === 200) {
            file_put_contents("$dir/objects/$key", $body);
        }

        return ['status' => $status, 'type' => '', 'body' => '', 'error' => ''];
    }

    /** @param array<string, mixed> $parameters */
    public static function resolve(string $path, array $parameters, ?bool $secure, callable $next): ?string
    {
        self::install();

        return $next($path, $parameters, $secure);
    }

    /** @param \YOOtheme\Http\Request $request */
    public static function handle($request, callable $next): \YOOtheme\Http\Response
    {
        self::install();

        return $next($request);
    }
}

return [
    'events' => [
        // Before Edge Images' own listeners (20 and 40).
        'url.resolve' => [FakeR2::class => ['resolve', 30]],
        'app.request' => [FakeR2::class => ['handle', 50]],
    ],
];
