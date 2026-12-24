<?php

declare(strict_types=1);

namespace YooEdge;

/**
 * The plugin stays inactive below this YOOtheme Pro version, and images keep YOOtheme's own URLs.
 * 5.0.0-5.0.52 allow unauthenticated code execution in the image handler this plugin builds on
 * (CVE-2026-102785), and 5.0.0-5.0.59 through GraphQL (CVE-2026-154967).
 *
 * Checked when used, not when the plugin loads: on Joomla YOOtheme sets `theme.version` later, in
 * the same step as the `~theme` settings that hold our mode.
 */
final class ThemeVersion
{
    public const MINIMUM = '5.0.60';
    public const CONFIG_KEY = 'theme.version';

    /** An unknown version counts as unsupported. */
    public static function supported(mixed $version): bool
    {
        return is_string($version) && $version !== '' && version_compare($version, self::MINIMUM, '>=');
    }

    /** Plain text: escape it where it is printed. */
    public static function message(mixed $version): string
    {
        return 'Yoolab Edge Images for YOOtheme Pro is inactive: it needs YOOtheme Pro ' . self::MINIMUM . ' or later, and this site runs '
            . (is_string($version) && $version !== '' ? $version : 'an unknown version')
            . '. Older versions have critical security holes: update YOOtheme Pro.';
    }
}
