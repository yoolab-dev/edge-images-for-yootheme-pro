<?php

/**
 * Installer script: refuses to install or update below PHP 8.3. Joomla ignores a minimum PHP in
 * the install manifest, so this is the only guard; the plugin's code targets PHP 8.3 and would
 * break every request on older PHP with a parse error. Keep this file to syntax older PHP parses.
 */

defined('_JEXEC') or exit;

use Joomla\CMS\Factory;
use Joomla\CMS\Installer\InstallerAdapter;
use Joomla\CMS\Installer\InstallerScriptInterface;

return new class () implements InstallerScriptInterface {
    public function install(InstallerAdapter $adapter): bool
    {
        return true;
    }

    public function update(InstallerAdapter $adapter): bool
    {
        return true;
    }

    public function uninstall(InstallerAdapter $adapter): bool
    {
        return true;
    }

    public function preflight(string $type, InstallerAdapter $adapter): bool
    {
        // Joomla ignores a minimum PHP in the install manifest; this is the only guard. The plugin's
        // code targets PHP 8.3 and would break every request on older PHP with a parse error.
        if ($type === 'uninstall' || PHP_VERSION_ID >= 80300) {
            return true;
        }

        Factory::getApplication()->enqueueMessage(
            htmlspecialchars('Yoolab Edge Images for YOOtheme Pro needs PHP 8.3 or newer (this site runs ' . PHP_VERSION . '). Nothing was installed.', ENT_QUOTES, 'UTF-8'),
            'error',
        );

        return false;
    }

    public function postflight(string $type, InstallerAdapter $adapter): bool
    {
        return true;
    }
};
