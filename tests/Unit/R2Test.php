<?php

declare(strict_types=1);

use YooEdge\Http;
use YooEdge\R2\Check;
use YooEdge\R2\Client;
use YooEdge\R2\Settings;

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

afterEach(fn() => Http::useTransport(null));

it('takes constants first, then environment, then CMS parameters', function () {
    $s = Settings::resolve(
        fn(string $n) => $n === 'EDGE_IMAGES_R2_BUCKET' ? 'from-constant' : null,
        fn(string $n) => $n === 'EDGE_IMAGES_R2_BUCKET' ? 'from-env' : ($n === 'EDGE_IMAGES_R2_PREFIX' ? 'env/prefix/' : null),
        ['bucket' => 'from-params', 'publicUrl' => 'https://p.example/'],
    );

    expect($s->bucket)->toBe('from-constant')
        ->and($s->prefix)->toBe('env/prefix')
        ->and($s->publicUrl)->toBe('https://p.example');
});

it('lists what is missing without ever showing values', function () {
    $s = Settings::resolve(fn() => null, fn() => null, ['secretAccessKey' => 'top-secret-value', 'bucket' => 'Bad_Bucket']);
    $text = implode(' ', $s->problems());

    expect($text)->toContain('EDGE_IMAGES_R2_ACCOUNT_ID')->toContain('EDGE_IMAGES_R2_BUCKET')->toContain('EDGE_IMAGES_R2_PUBLIC_URL')
        ->not->toContain('top-secret-value')->not->toContain('EDGE_IMAGES_R2_SECRET_ACCESS_KEY')
        ->and(edgeR2Settings()->problems())->toBe([])
        ->and(print_r(edgeR2Settings(), true))->not->toContain('top-secret-value');
});

it('builds keys inside the prefix and refuses traversal', function () {
    $c = new Client(edgeR2Settings());

    expect($c->key('xx/photo-1a2b.webp'))->toBe('yootheme-cache/xx/photo-1a2b.webp')
        ->and($c->key('../etc/passwd'))->toBeNull()
        ->and($c->key('xx/../../a'))->toBeNull()
        ->and($c->key('xx\\a'))->toBeNull()
        ->and($c->publicUrl('yootheme-cache/xx/foto ação.jpg'))->toBe('https://img.example.net/yootheme-cache/xx/foto%20a%C3%A7%C3%A3o.jpg');
});

it('signs a PUT to the account endpoint with the immutable cache header', function () {
    $log = [];
    edgeR2Transport(fn() => ['status' => 200], $log);

    (new Client(edgeR2Settings(), fn() => 1765478400))->put('yootheme-cache/xx/a.webp', 'bytes', 'image/webp', 'public, max-age=31536000, immutable');

    expect($log[0]['method'])->toBe('PUT')
        ->and($log[0]['url'])->toBe('https://' . EDGE_R2_ACCOUNT . '.r2.cloudflarestorage.com/edge-test/yootheme-cache/xx/a.webp')
        ->and($log[0]['body'])->toBe('bytes')
        ->and($log[0]['headers']['x-amz-content-sha256'])->toBe(hash('sha256', 'bytes'))
        ->and($log[0]['headers']['Authorization'])->toStartWith('AWS4-HMAC-SHA256 Credential=AKIDEXAMPLE/20251211/auto/s3/aws4_request')
        ->toContain('SignedHeaders=cache-control;content-type;host;x-amz-content-sha256;x-amz-date')
        ->not->toContain('top-secret-value');
});

it('passes the health check when the probe comes back through the public domain', function () {
    $log = [];
    edgeR2Transport(fn() => ['status' => 200], $log);
    $s = edgeR2Settings();
    $fetch = fn(string $url) => ['status' => 200, 'type' => 'text/plain', 'body' => 'edge-images 1000', 'error' => '', 'url' => $url];

    $r = Check::run($s, new Client($s, fn() => 1000), $fetch, 1000);

    expect($r['ok'])->toBeTrue()->and($r['reason'])->toContain('bucket edge-test')
        ->and($log[0]['url'])->toEndWith('/edge-test/yootheme-cache/.edge-images-probe.txt');
});

it('explains why the health check failed', function (array $put, array $get, string $needle) {
    $log = [];
    edgeR2Transport(fn() => $put, $log);
    $s = edgeR2Settings();

    $r = Check::run($s, new Client($s, fn() => 1000), fn() => $get + ['type' => '', 'body' => '', 'error' => ''], 1000);

    expect($r['ok'])->toBeFalse()->and($r['reason'])->toContain($needle)->not->toContain('top-secret-value');
})->with([
    'bad token' => [['status' => 403], [], 'Object Read & Write'],
    'no bucket' => [['status' => 404], [], 'bucket not found'],
    'offline' => [['status' => 0, 'error' => 'timeout'], [], 'could not reach R2 (timeout)'],
    'no custom domain' => [['status' => 200], ['status' => 404], 'connect a custom domain'],
    'stale content' => [['status' => 200], ['status' => 200, 'body' => 'other'], 'did not serve it'],
]);

it('stops before any request when settings are incomplete', function () {
    $log = [];
    edgeR2Transport(fn() => ['status' => 200], $log);
    $s = edgeR2Settings(['EDGE_IMAGES_R2_ACCOUNT_ID' => 'nope']);

    expect(Check::run($s, new Client($s), fn() => [], 1)['reason'])->toContain('EDGE_IMAGES_R2_ACCOUNT_ID')
        ->and($log)->toBe([]);
});
