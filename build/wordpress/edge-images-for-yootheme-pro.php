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
 * Requires PHP: 8.1
 */

defined('ABSPATH') || exit();

use YooEdge\CustomizerField;
use YooEdge\Http;
use YooEdge\Mode;
use YooEdge\OriginFallback;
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
    app(Config::class)->set(CustomizerField::SITE_URL_KEY, home_url('/'));
    // Zone-check GET through the WordPress HTTP API: no redirects, short timeout.
    Http::useTransport(static function (string $url, int $timeout): array {
        $response = wp_remote_get($url, [
            'timeout' => $timeout,
            'redirection' => 0,
            'user-agent' => Http::USER_AGENT,
            'headers' => ['Accept' => 'application/json'],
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
}, 20);
