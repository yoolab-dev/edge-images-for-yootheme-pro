<?php

declare(strict_types=1);

use YooEdge\CacheHeaders;
use YooEdge\CustomizerField;
use YooEdge\Http;
use YooEdge\Mode;
use YooEdge\R2\Client;
use YooEdge\R2\Index;
use YooEdge\R2\Uploader;
use YooEdge\ResolveListener;

afterEach(fn() => Http::useTransport(null));

function edgeR2Dir(): string
{
    $dir = sys_get_temp_dir() . '/edge-images-r2-' . getmypid() . '-' . bin2hex(random_bytes(4));
    mkdir($dir, 0755, true);

    return $dir;
}

/** YOOtheme's naming, for the tests only: `xx/<name>-<key>.<type>`. */
function edgeCacheKey(string $file, array $params): string
{
    $type = empty($params['type']) ? pathinfo($file, PATHINFO_EXTENSION) : explode(',', $params['type'])[0];

    return substr($params['cachekey'], 0, 2) . '/' . pathinfo($file, PATHINFO_FILENAME) . "-{$params['cachekey']}.{$type}";
}

it('selects R2 only with pretty URLs, and keeps cache mode behaviour', function () {
    expect(Mode::r2(Mode::R2, true))->toBeTrue()
        ->and(Mode::r2(Mode::R2, false))->toBeFalse()
        ->and(Mode::r2(Mode::CACHE, true))->toBeFalse()
        ->and(Mode::cache(Mode::R2, true))->toBeTrue();
});

it('gives each bucket configuration its own index, without the credentials', function () {
    $a = edgeR2Settings();
    $b = edgeR2Settings(['EDGE_IMAGES_R2_BUCKET' => 'other-bucket']);
    $c = edgeR2Settings(['EDGE_IMAGES_R2_SECRET_ACCESS_KEY' => 'rotated']);

    expect($a->fingerprint())->not->toBe($b->fingerprint())
        ->and($a->fingerprint())->toBe($c->fingerprint())
        ->and($a->usable())->toBeTrue();
});

it('records variants per shard and ignores anything that is not a variant path', function () {
    $dir = edgeR2Dir();
    $index = new Index($dir);

    $index->add('c6/a-c6d9.webp');
    $index->add('c6/a-c6d9.webp');
    $index->add('0f/b-0f12.jpg');
    file_put_contents("$dir/c6.txt", "../etc/passwd\n", FILE_APPEND);

    $fresh = new Index($dir);
    expect($fresh->has('c6/a-c6d9.webp'))->toBeTrue()
        ->and($fresh->has('0f/b-0f12.jpg'))->toBeTrue()
        ->and($fresh->has('c6/other.webp'))->toBeFalse()
        ->and($fresh->count())->toBe(2)
        ->and(file_get_contents("$dir/c6.txt"))->toStartWith("c6/a-c6d9.webp\n")
        ->and(Index::valid('../x/y.jpg'))->toBeFalse()
        ->and(Index::valid('c6/.hidden'))->toBeFalse()
        ->and(Index::valid('zz/a.jpg'))->toBeFalse();
    expect(fn() => $index->add('../../wp-config.php'))->toThrow(InvalidArgumentException::class);
});

it('maps an image path to the variant YOOtheme stores', function () {
    $key = 'c6d9c4e5';
    expect(ResolveListener::variant("image:/wp-content/uploads/a.jpg?thumbnail=600,400&type=webp,85&cachekey={$key}", 'edgeCacheKey'))
        ->toBe("c6/a-{$key}.webp")
        ->and(ResolveListener::variant('image:/a.jpg?thumbnail=600,400', 'edgeCacheKey'))->toBeNull()
        ->and(ResolveListener::variant("image:/a.jpg?cachekey={$key}&cache=false", 'edgeCacheKey'))->toBeNull()
        ->and(ResolveListener::variant('/plain/path.jpg', 'edgeCacheKey'))->toBeNull();
});

it('serves an uploaded variant from the bucket and queues a local-only one', function () {
    $path = 'image:/a.jpg?thumbnail=600,400&cachekey=c6d9c4e5';
    $queued = [];
    $call = function (bool $indexed, bool $exists) use ($path, &$queued) {
        return ResolveListener::r2Url(
            $path,
            'edgeCacheKey',
            fn() => $indexed,
            fn() => $exists,
            function (string $r) use (&$queued) {
                $queued[] = $r;
            },
            fn(string $r) => "https://img.example.net/yootheme-cache/{$r}",
        );
    };

    expect($call(true, true))->toBe('https://img.example.net/yootheme-cache/c6/a-c6d9c4e5.jpg')
        ->and($queued)->toBe([])
        ->and($call(false, false))->toBeNull()
        ->and($queued)->toBe([])
        ->and($call(false, true))->toBeNull()
        ->and($queued)->toBe(['c6/a-c6d9c4e5.jpg']);
});

it('finds the variant of an image route request', function (string $path, array $query, ?string $expected) {
    expect(CacheHeaders::variant($path, $query))->toBe($expected);
})->with([
    'pretty URL' => ['/wp-content/uploads/yootheme/cache/c6/a-c6d9c4e5.webp', [], 'c6/a-c6d9c4e5.webp'],
    'encoded name' => ['/media/yootheme/cache/c6/my%20photo-c6d9c4e5.jpg', [], 'c6/my photo-c6d9c4e5.jpg'],
    'WordPress route' => ['/wp-admin/admin-ajax.php', ['yootheme' => 'cache/c6/a-c6d9c4e5.jpg'], 'c6/a-c6d9c4e5.jpg'],
    'Joomla route' => ['/index.php', ['p' => 'cache/c6/a-c6d9c4e5.jpg'], 'c6/a-c6d9c4e5.jpg'],
    'traversal' => ['/index.php', ['p' => 'cache/../../x.php'], null],
    'not the cache' => ['/sample-page/', [], null],
]);

it('uploads local variants once, with their type and an immutable Cache-Control', function () {
    $cache = edgeR2Dir();
    mkdir("$cache/c6");
    file_put_contents("$cache/c6/a-c6d9.webp", 'RIFFwebp');
    file_put_contents("$cache/c6/b-c6aa.svg", '<svg/>');
    $index = new Index(edgeR2Dir());
    $log = [];
    edgeR2Transport(fn() => ['status' => 200], $log);

    $result = Uploader::upload(['c6/a-c6d9.webp', 'c6/b-c6aa.svg', 'c6/missing-c6bb.jpg'], new Client(edgeR2Settings()), $index, $cache, fn() => 1765000000, fn() => 0.0);
    $again = Uploader::upload(['c6/a-c6d9.webp'], new Client(edgeR2Settings()), $index, $cache, fn() => 1765000000, fn() => 0.0);

    expect($result)->toBe(['uploaded' => 1, 'failed' => ''])
        ->and($again['uploaded'])->toBe(0)
        ->and($log)->toHaveCount(1)
        ->and($log[0]['method'])->toBe('PUT')
        ->and($log[0]['url'])->toBe('https://' . EDGE_R2_ACCOUNT . '.r2.cloudflarestorage.com/edge-test/yootheme-cache/c6/a-c6d9.webp')
        ->and($log[0]['headers']['content-type'])->toBe('image/webp')
        ->and($log[0]['headers']['cache-control'])->toBe(CacheHeaders::VALUE)
        ->and($log[0]['body'])->toBe('RIFFwebp')
        ->and($index->has('c6/a-c6d9.webp'))->toBeTrue();
});

it('stops and pauses uploads after a failure', function () {
    $cache = edgeR2Dir();
    mkdir("$cache/c6");
    file_put_contents("$cache/c6/a-c6d9.jpg", 'jpeg');
    file_put_contents("$cache/c6/b-c6aa.jpg", 'jpeg');
    $indexDir = edgeR2Dir();
    $log = [];
    edgeR2Transport(fn() => ['status' => 403], $log);
    $now = time();

    $result = Uploader::upload(['c6/a-c6d9.jpg', 'c6/b-c6aa.jpg'], new Client(edgeR2Settings()), new Index($indexDir), $cache, fn() => $now, fn() => 0.0);

    expect($result)->toBe(['uploaded' => 0, 'failed' => 'R2 answered HTTP 403'])
        ->and($log)->toHaveCount(1)
        ->and(Uploader::pausedUntil($indexDir, $now))->toBe(Uploader::BACKOFF_SECONDS)
        ->and(Uploader::pausedUntil($indexDir, $now + Uploader::BACKOFF_SECONDS))->toBe(0)
        ->and((new Index($indexDir))->has('c6/a-c6d9.jpg'))->toBeFalse();
});

it('respects the time budget', function () {
    $cache = edgeR2Dir();
    mkdir("$cache/c6");
    file_put_contents("$cache/c6/a-c6d9.jpg", 'jpeg');
    file_put_contents("$cache/c6/b-c6aa.jpg", 'jpeg');
    $log = [];
    edgeR2Transport(fn() => ['status' => 200], $log);
    $ticks = [0.0, 0.0, Uploader::BUDGET_SECONDS + 1];

    $result = Uploader::upload(['c6/a-c6d9.jpg', 'c6/b-c6aa.jpg'], new Client(edgeR2Settings()), new Index(edgeR2Dir()), $cache, fn() => 0, function () use (&$ticks) {
        return array_shift($ticks) ?? 99.0;
    });

    expect($result['uploaded'])->toBe(1)->and($log)->toHaveCount(1);
});

it('describes the R2 status for the customizer, escaped', function () {
    expect(CustomizerField::r2Describe(['ok' => true, 'reason' => 'OK — bucket b', 'at' => 1], 1234))->toContain('1,234 variants uploaded')
        ->and(CustomizerField::r2Describe(['ok' => false, 'reason' => 'HTTP <b>403</b>', 'at' => 1], 0))
        ->toContain('not working')->toContain('&lt;b&gt;')->not->toContain('<b>');
});

it('offers R2 in the setting', function () {
    expect(CustomizerField::field()['options'])->toContain(Mode::R2);
});

it('leaves a variant that YOOtheme is still writing for a later request', function () {
    $cache = edgeR2Dir();
    mkdir("$cache/c6");
    $index = new Index(edgeR2Dir());
    $log = [];
    edgeR2Transport(fn() => ['status' => 200], $log);
    $upload = fn() => Uploader::upload(['c6/a-c6d9.jpg'], new Client(edgeR2Settings()), $index, $cache, fn() => 0, fn() => 0.0);

    // As file_put_contents(…, LOCK_EX) does: half of the bytes are on disk, the lock is held.
    $writer = fopen("$cache/c6/a-c6d9.jpg", 'c');
    flock($writer, LOCK_EX);
    fwrite($writer, 'first half,');
    fflush($writer);

    expect($upload())->toBe(['uploaded' => 0, 'failed' => ''])
        ->and($log)->toBe([])
        ->and($index->has('c6/a-c6d9.jpg'))->toBeFalse();

    fwrite($writer, 'second half');
    fclose($writer);

    expect($upload()['uploaded'])->toBe(1)->and($log[0]['body'])->toBe('first half,second half');
});

it('uploads nothing when the index cannot be written', function () {
    $cache = edgeR2Dir();
    mkdir("$cache/c6");
    file_put_contents("$cache/c6/a-c6d9.jpg", 'jpeg');
    // A file where the index directory should be: fails for root too, unlike chmod.
    $blocked = edgeR2Dir() . '/blocked';
    touch($blocked);
    $log = [];
    edgeR2Transport(fn() => ['status' => 200], $log);

    expect(fn() => Uploader::upload(['c6/a-c6d9.jpg'], new Client(edgeR2Settings()), new Index("$blocked/idx"), $cache, fn() => 0, fn() => 0.0))
        ->toThrow(RuntimeException::class)
        ->and($log)->toBe([]);
});

it('pauses when an uploaded variant cannot be recorded', function () {
    $cache = edgeR2Dir();
    mkdir("$cache/c6");
    file_put_contents("$cache/c6/a-c6d9.jpg", 'jpeg');
    $dir = edgeR2Dir();
    mkdir("$dir/c6.txt"); // the shard cannot be opened for writing
    $log = [];
    edgeR2Transport(fn() => ['status' => 200], $log);
    $now = time();

    expect(fn() => Uploader::upload(['c6/a-c6d9.jpg'], new Client(edgeR2Settings()), new Index($dir), $cache, fn() => $now, fn() => 0.0))
        ->toThrow(RuntimeException::class)
        ->and($log)->toHaveCount(1)
        ->and(Uploader::pausedUntil($dir, $now))->toBe(Uploader::BACKOFF_SECONDS);
});
