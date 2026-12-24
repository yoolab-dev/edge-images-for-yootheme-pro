<?php
/**
 * Plugin Name: Edge Images for YOOtheme Pro
 * Description: Serves YOOtheme Pro's resized images through Cloudflare Image Transformations instead of generating them on your server. Not affiliated with YOOtheme GmbH.
 * Version: {{VERSION}}
 * Author: Lucas C.S.
 * Author URI: https://github.com/lucascouts
 * License: MIT
 * License URI: https://opensource.org/license/mit
 * Text Domain: edge-images-for-yootheme-pro
 * Requires at least: 6.4
 * Requires PHP: 8.3
 */

defined('ABSPATH') || exit();

use YooEdge\CustomizerField;
use YooEdge\Http;
use YooEdge\Mode;
use YooEdge\OriginFallback;
use YooEdge\R2\Settings as R2Settings;
use YooEdge\ThemeVersion;
use YOOtheme\Application;
use YOOtheme\Config;

use function YOOtheme\app;

require __DIR__ . '/vendor/autoload.php';

// A /cdn-cgi/image/ request reached WordPress: Cloudflare is not transforming. Serve the original.
add_action('plugins_loaded', function () {
    foreach (Mode::testResponseHeaders($_SERVER) as $name => $value) {
        header("{$name}: {$value}");
    }

    // phpcs:ignore WordPress.Security.ValidatedSanitizedInput.InputNotSanitized -- only a strictly matched /cdn-cgi/image/ path is used; OriginFallback::target() validates it.
    $target = OriginFallback::target(wp_unslash((string) ($_SERVER['REQUEST_URI'] ?? '')));

    if ($target === null) {
        return;
    }

    OriginFallback::log($target, $_SERVER);
    nocache_headers();
    wp_safe_redirect($target, 302, 'Edge Images for YOOtheme Pro');
    exit();
}, 0);

// Based on the YOOtheme Starter Plugin entry file (MIT, see NOTICE).
add_action('after_setup_theme', function () {
    // YOOtheme Pro is not the active theme: stay inert.
    if (!class_exists(Application::class, false)) {
        return;
    }

    Application::getInstance()->load(__DIR__ . '/modules/*/bootstrap.php');
    // The core checks the version itself and stays inactive; this only tells the admin why.
    $version = app(Config::class)->get(ThemeVersion::CONFIG_KEY);
    if (!ThemeVersion::supported($version)) {
        add_action('admin_notices', static function () use ($version): void {
            if (current_user_can('update_themes')) {
                printf('<div class="notice notice-error"><p>%s</p></div>', esc_html(ThemeVersion::message($version)));
            }
        });
    }
    app(Config::class)->set(CustomizerField::SITE_URL_KEY, home_url('/'));
    // Zone check and R2 through the WordPress HTTP API: no redirects, short timeout.
    Http::useTransport(static function (string $method, string $url, array $headers, string $body, int $timeout): array {
        $response = wp_remote_request($url, [
            'method' => $method,
            'timeout' => $timeout,
            'redirection' => 0,
            'user-agent' => $headers['User-Agent'] ?? Http::USER_AGENT,
            'headers' => array_diff_key($headers, ['User-Agent' => true]),
            'body' => $body === '' ? null : $body,
            'limit_response_size' => Http::MAX_BODY,
        ]);

        if (is_wp_error($response)) {
            return ['status' => 0, 'type' => '', 'body' => '', 'error' => $response->get_error_message()];
        }

        $type = wp_remote_retrieve_header($response, 'content-type');

        return [
            'status' => (int) wp_remote_retrieve_response_code($response),
            'type' => is_array($type) ? implode(', ', $type) : (string) $type,
            'body' => (string) wp_remote_retrieve_body($response),
            'error' => '',
        ];
    });
    // R2 mode: constants in wp-config.php first, then environment variables. Never the theme config.
    R2Settings::use(R2Settings::resolve(
        static fn(string $name): ?string => defined($name) ? (string) constant($name) : null,
        static fn(string $name): ?string => getenv($name) ?: null,
    ));
}, 20);
