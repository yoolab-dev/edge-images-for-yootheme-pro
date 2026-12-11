<?php

declare(strict_types=1);

use YooEdge\Http;
use YooEdge\Urls;

afterEach(fn() => Http::useTransport(null));

it('reports a missing CMS HTTP client instead of failing', function () {
    $r = Http::get('https://example.com/');

    expect($r['status'])->toBe(0)->and($r['error'])->toContain('no HTTP client');
});

it('sends a zone-check GET through the CMS transport and caps the body', function () {
    $seen = [];
    Http::useTransport(function (string $method, string $url, array $headers, string $body, int $timeout) use (&$seen): array {
        $seen = [$method, $url, $headers, $body, $timeout];

        return ['status' => 200, 'type' => 'application/json', 'body' => str_repeat('x', Http::MAX_BODY + 10), 'error' => ''];
    });

    $r = Http::get('https://example.com/cdn-cgi/image/width=1/p.png', 3);

    expect($seen)->toBe(['GET', 'https://example.com/cdn-cgi/image/width=1/p.png', ['Accept' => 'application/json', 'User-Agent' => Http::USER_AGENT], '', 3])
        ->and($r['status'])->toBe(200)
        ->and(strlen($r['body']))->toBe(Http::MAX_BODY);
});

it('passes any method, headers and body through', function () {
    $seen = [];
    Http::useTransport(function (string $method, string $url, array $headers, string $body, int $timeout) use (&$seen): array {
        $seen = [$method, $headers, $body];

        return ['status' => 200, 'type' => '', 'body' => '', 'error' => ''];
    });

    Http::request('PUT', 'https://a.example/b/k', ['Content-Type' => 'image/webp'], 'bytes', 10);

    expect($seen)->toBe(['PUT', ['Content-Type' => 'image/webp'], 'bytes']);
});

it('parses URLs like parse_url', function () {
    expect(Urls::parse('https://example.com:8443/a/b?x=1', PHP_URL_PATH))->toBe('/a/b')
        ->and(Urls::parse('https://example.com:8443/a')['port'] ?? null)->toBe(8443)
        ->and(Urls::parse('/cdn-cgi/image/w=1/p.png', PHP_URL_HOST))->toBeNull();
});
