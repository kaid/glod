// Backend/API smoke test for Muninn: sessions across restarts, uploads, CSRF,
// rich HTML sanitization, publish validation and multi-user ownership.
// Usage: node tests/api_smoke.mjs [server_bin]
import { runFragments } from './concat_module.mjs';

await runFragments(import.meta.url, [
	'api/01_harness_uploads.mjs',
	'api/02_content_media.mjs',
	'api/03_feed_admin.mjs',
	'api/04_presence_security.mjs',
	'api/05_moderation_editorial.mjs',
	'api/06_tags_final.mjs',
]);
