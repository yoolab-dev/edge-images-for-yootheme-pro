<?php

declare(strict_types=1);

use YooEdge\CustomizerField;

it('inserts the field right after Image URLs', function () {
    $out = CustomizerField::insert(['image_quality' => [], 'image_urls' => [], 'highlight' => []]);

    expect(array_keys($out))->toBe(['image_quality', 'image_urls', 'edge_images', 'highlight']);
});

it('is idempotent and appends when Image URLs is missing', function () {
    $once = CustomizerField::insert(['image_urls' => [], 'x' => []]);

    expect(array_keys(CustomizerField::insert($once)))->toBe(['image_urls', 'edge_images', 'x'])
        ->and(array_keys(CustomizerField::insert(['x' => []])))->toBe(['x', 'edge_images']);
});

it('offers off, test, on, cache and r2', function () {
    expect(array_values(CustomizerField::field()['options']))->toBe(['', 'test', 'on', 'cache', 'r2']);
});

it('completes a path with the site scheme and host for the zone check', function () {
    expect(CustomizerField::absolute('/wp-content/p.png', 'https://example.com/blog/'))->toBe('https://example.com/wp-content/p.png')
        ->and(CustomizerField::absolute('/p.png', 'http://localhost:8080/'))->toBe('http://localhost:8080/p.png')
        ->and(CustomizerField::absolute('https://cdn.example/p.png', 'https://example.com/'))->toBe('https://cdn.example/p.png')
        ->and(CustomizerField::absolute('/p.png', ''))->toBe('/p.png');
});
