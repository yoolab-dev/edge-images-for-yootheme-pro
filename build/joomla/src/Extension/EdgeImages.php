<?php

declare(strict_types=1);

namespace Joomla\Plugin\System\EdgeImages\Extension;

defined('_JEXEC') or exit;

use Joomla\CMS\Plugin\CMSPlugin;
use Joomla\CMS\Uri\Uri;
use Joomla\Event\SubscriberInterface;
use Joomla\Http\HttpFactory;
use YooEdge\CustomizerField;
use YooEdge\Http;
use YooEdge\Mode;
use YooEdge\OriginFallback;
use YooEdge\R2\Settings as R2Settings;
use YOOtheme\Application;
use YOOtheme\Config;

use function YOOtheme\app;

// Based on the YOOtheme Starter Plugin entry file (MIT, see NOTICE).
final class EdgeImages extends CMSPlugin implements SubscriberInterface
{
    public static function getSubscribedEvents(): array
    {
        return ['onAfterInitialise' => 'onAfterInitialise'];
    }

    public function onAfterInitialise(): void
    {
        require_once dirname(__DIR__, 2) . '/vendor/autoload.php';

        // A /cdn-cgi/image/ request reached Joomla (needs URL rewriting on): Cloudflare is not
        // transforming. Serve the original instead of an error page.
        $target = OriginFallback::target((string) ($_SERVER['REQUEST_URI'] ?? ''));

        if ($this->getApplication()->isClient('site')) {
            foreach (Mode::testResponseHeaders($_SERVER) as $name => $value) {
                $this->getApplication()->setHeader($name, $value, true);
            }
        }

        if ($target !== null && $this->getApplication()->isClient('site')) {
            OriginFallback::log($target, $_SERVER);
            $this->getApplication()->setHeader('Cache-Control', 'no-store', true);
            $this->getApplication()->redirect($target, 302);
        }

        // YOOtheme Pro is not installed: stay inert.
        if (!class_exists(Application::class, false)) {
            return;
        }

        Application::getInstance()->load(dirname(__DIR__, 2) . '/modules/*/bootstrap.php');
        // Uri::root() is the site root also in the administrator, where the customizer runs.
        app(Config::class)->set(CustomizerField::SITE_URL_KEY, Uri::root());
        Http::useTransport([self::class, 'request']);
        // R2 mode: environment variables first, then this plugin's parameters. Never the theme config.
        R2Settings::use(R2Settings::resolve(
            static fn(string $name): ?string => null,
            static fn(string $name): ?string => getenv($name) ?: null,
            $this->r2Params(),
        ));
    }

    /** @return array<string, string> */
    private function r2Params(): array
    {
        $params = [];
        foreach (array_keys(R2Settings::NAMES) as $key) {
            $params[$key] = (string) $this->params->get('r2_' . $key, '');
        }

        return $params;
    }

    /**
     * Zone check and R2 through Joomla's HTTP client: no redirects, short timeout.
     *
     * @param array<string, string> $headers
     * @return array{status: int, type: string, body: string, error: string}
     */
    public static function request(string $method, string $url, array $headers, string $body, int $timeout): array
    {
        try {
            $http = (new HttpFactory())->getHttp(['follow_location' => false]);
            $response = match ($method) {
                'GET' => $http->get($url, $headers, $timeout),
                'HEAD' => $http->head($url, $headers, $timeout),
                'PUT' => $http->put($url, $body, $headers, $timeout),
                'DELETE' => $http->delete($url, $headers, $timeout),
                default => throw new \InvalidArgumentException("unsupported method {$method}"),
            };
        } catch (\Throwable $e) {
            return ['status' => 0, 'type' => '', 'body' => '', 'error' => $e->getMessage()];
        }

        return [
            'status' => $response->getStatusCode(),
            'type' => $response->getHeaderLine('Content-Type'),
            'body' => (string) $response->getBody(),
            'error' => '',
        ];
    }
}
