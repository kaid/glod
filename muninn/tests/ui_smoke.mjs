// Headless Helium + CDP smoke test: WYSIWYG selection toolbar, link popover,
// inline code, image upload, cover upload, publish/render and screenshots.
// Usage: node tests/ui_smoke.mjs [server_bin] [screenshot_dir]
import { runFragments } from './concat_module.mjs';

await runFragments(import.meta.url, [
	'ui/01_harness_editor.mjs',
	'ui/02_editor_publish.mjs',
	'ui/03_settings_library.mjs',
	'ui/04_admin_filters.mjs',
	'ui/05_public_nav.mjs',
]);
