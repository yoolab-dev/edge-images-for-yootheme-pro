<?php

declare(strict_types=1);

// DEV ONLY: real-bucket settings for dev/r2-live-test.sh on WordPress. Copied into the installed
// plugin's modules/ dir inside the disposable test stack; never packaged. YOOtheme loads modules
// before the adapter resolves the R2 settings, so these constants take the production path
// (wp-config.php constants). The credentials file is wp-content/edge-r2-env.php (mode 600, shared
// by the web and wp-cli containers); it starts with `<?php exit;` so a web request reads nothing.

defined('ABSPATH') || exit();

$file = WP_CONTENT_DIR . '/edge-r2-env.php';
foreach (is_readable($file) ? (array) file($file, FILE_IGNORE_NEW_LINES) : [] as $line) {
    if (preg_match('/^(EDGE_IMAGES_R2_[A-Z_]+)=(.*)$/', (string) $line, $m) === 1 && !defined($m[1])) {
        define($m[1], trim($m[2], " \t\"'"));
    }
}

// The clean-install stack blocks outbound HTTP (WP_HTTP_BLOCK_EXTERNAL); allow R2 and the bucket domain.
if (!defined('WP_ACCESSIBLE_HOSTS') && defined('EDGE_IMAGES_R2_PUBLIC_URL') && defined('EDGE_IMAGES_R2_ACCOUNT_ID')) {
    define('WP_ACCESSIBLE_HOSTS', EDGE_IMAGES_R2_ACCOUNT_ID . '.r2.cloudflarestorage.com,' . parse_url(EDGE_IMAGES_R2_PUBLIC_URL, PHP_URL_HOST));
}

return [];
