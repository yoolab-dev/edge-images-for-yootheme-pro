<?php

declare(strict_types=1);

use YooEdge\ThemeVersion;

it('refuses YOOtheme Pro below the minimum and unknown versions', function (mixed $version, bool $ok) {
    expect(ThemeVersion::supported($version))->toBe($ok);
})->with([
    ['5.0.52', false],
    ['5.0.59', false],
    ['4.5.37', false],
    ['5.0.60-beta.1', false],
    ['', false],
    [null, false],
    ['5.0.60', true],
    ['5.0.100', true],
    ['5.1.0', true],
]);

it('says which version is needed and which one runs', function () {
    expect(ThemeVersion::message('5.0.59'))->toContain(ThemeVersion::MINIMUM)->toContain('5.0.59')
        ->and(ThemeVersion::message(null))->toContain('an unknown version');
});
