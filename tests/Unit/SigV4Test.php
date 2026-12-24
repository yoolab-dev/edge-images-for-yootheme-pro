<?php

declare(strict_types=1);

use YooEdge\R2\SigV4;

/** Re-signs a request captured from the AWS CLI (dev/sigv4-reference.sh) and compares. */
function edgeSigV4Fixture(string $name, string $body): array
{
    $d = json_decode((string) file_get_contents(__DIR__ . "/../fixtures/sigv4/{$name}.json"), true);
    $h = $d['headers'];
    preg_match('/SignedHeaders=([^,]+),/', $h['authorization'], $m);
    $time = (int) DateTimeImmutable::createFromFormat('Ymd\THis\Z', $h['x-amz-date'], new DateTimeZone('UTC'))->format('U');

    $pass = [];
    foreach (explode(';', $m[1]) as $n) {
        if (!in_array($n, ['host', 'x-amz-date', 'x-amz-content-sha256'], true)) {
            $pass[$n] = $h[$n];
        }
    }

    $signed = SigV4::sign(
        $d['method'],
        'http://' . $h['host'] . $d['path'],
        $pass,
        hash('sha256', $body),
        'AKIDEXAMPLE',
        'wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY',
        'auto',
        $time,
    );

    return [$signed['Authorization'], $h['authorization']];
}

it('matches the AWS CLI signature for a PutObject with cache headers', function () {
    [$ours, $aws] = edgeSigV4Fixture('put-object', 'hello r2');

    expect($ours)->toBe($aws);
});

it('matches the AWS CLI signature for a key with spaces, accents and plus', function () {
    [$ours, $aws] = edgeSigV4Fixture('head-object-encoded', '');

    expect($ours)->toBe($aws);
});

it('encodes each path segment once and keeps slashes', function () {
    expect(SigV4::canonicalUri('/b/xx/foto ação+1.jpg'))->toBe('/b/xx/foto%20a%C3%A7%C3%A3o%2B1.jpg')
        ->and(SigV4::canonicalUri('/b/xx/foto%20a.jpg'))->toBe('/b/xx/foto%20a.jpg')
        ->and(SigV4::canonicalUri(''))->toBe('/');
});

it('sorts and encodes the query string', function () {
    expect(SigV4::canonicalQuery('prefix=a b&list-type=2'))->toBe('list-type=2&prefix=a%20b')
        ->and(SigV4::canonicalQuery(''))->toBe('');
});
