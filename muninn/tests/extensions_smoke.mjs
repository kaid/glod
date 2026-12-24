// Compile-time extension contract smoke test.
//
// Build a test binary with the fixture extension first:
//   huginc build <project-with-[extensions]-review>  (see tests/fixtures/review_ext)
// Then run:
//   node tests/extensions_smoke.mjs /path/to/build/app
//
// Covers: extension registration via huginc, attachment module CRUD/validation,
// single-cardinality, sidebar placement rendering (only on stories with the
// module) and revision snapshot/restore.
import { spawn, execFileSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import assert from 'node:assert';

const serverBin = path.resolve(process.argv[2] || './build/app');
const port = 18660 + Math.floor(Math.random() * 80);
const base = `http://127.0.0.1:${port}`;
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'muninn-ext-smoke-'));
let server = null;

function startServer() {
	server = spawn(serverBin, [String(port)], { cwd: tmp, env: { ...process.env, MUNINN_CONFIG: path.join(tmp, 'muninn.toml') }, stdio: 'ignore' });
}
async function waitServer() {
	for (let i = 0; i < 80; i++) {
		try { if ((await fetch(base + '/healthz')).ok) return; } catch {}
		await new Promise(r => setTimeout(r, 100));
	}
	throw new Error('server did not start');
}
function cookieOf(res) {
	const list = typeof res.headers.getSetCookie === 'function' ? res.headers.getSetCookie() : [res.headers.get('set-cookie') || ''];
	const raw = list.find(x => x && x.includes('muninn_session=')) || '';
	const m = /muninn_session=([^;]+)/.exec(raw);
	return m ? `muninn_session=${m[1]}` : '';
}
async function postForm(urlPath, fields, cookie = '') {
	const body = new URLSearchParams();
	for (const [k, v] of Object.entries(fields)) body.append(k, v);
	const res = await fetch(base + urlPath, {
		method: 'POST',
		headers: { 'Content-Type': 'application/x-www-form-urlencoded', ...(cookie ? { Cookie: cookie } : {}) },
		body: body.toString(),
		redirect: 'manual',
	});
	return { res, status: res.status, text: await res.text(), cookie: cookieOf(res) };
}
function queryDb(sql) {
	return execFileSync('sqlite3', [path.join(tmp, 'muninn.db'), sql], { encoding: 'utf8' }).trim();
}
function jsonField(res, key) {
	const data = JSON.parse(res.text);
	return data[key];
}

try {
	startServer();
	await waitServer();
	const setup = await postForm('/setup', {
		site_name: 'Muninn', base_url: '', db_path: '', uploads_dir: 'uploads',
		storage_backend: 'filesystem', s3_endpoint: '', s3_bucket: '', s3_region: '', s3_access_key: '', s3_secret_key: '', s3_prefix: '',
		admin_username: 'ada', admin_display_name: 'Ada Lovelace', admin_password: 'secret12',
	});
	assert.equal(setup.status, 303);
	const ada = setup.cookie;

	// Extension routes, middleware phases, path resolver and permalink generation.
	const guardAnon = await fetch(base + '/ext-guard', { redirect: 'manual' });
	assert.equal(guardAnon.status, 303, 'anonymous After_Session middleware guard redirects');
	assert.equal(guardAnon.headers.get('location'), '/login');
	const guardAuthed = await fetch(base + '/ext-guard', { headers: { Cookie: ada }, redirect: 'manual' });
	assert.equal(guardAuthed.status, 200);
	assert.match(await guardAuthed.text(), /guarded uid=1 marker=1/);
	const hello = await fetch(base + '/ext-test/hello/ada');
	assert.equal(hello.status, 200);
	assert.equal(await hello.text(), 'hello ada uid=0');
	assert.equal(hello.headers.get('x-ext-after'), 'yes', 'After_Response middleware header set');
	const reserved = await fetch(base + '/workspace/stories', { redirect: 'manual' });
	assert.equal(reserved.status, 303, 'extension routes cannot claim reserved core paths');
	assert.equal(reserved.headers.get('location'), '/login');
	execFileSync('sqlite3', [path.join(tmp, 'muninn.db'), "INSERT INTO pages (author_id, slug, title, excerpt, body, status, created_at, updated_at, published_at) VALUES (1,'about','About','','<p>Custom page body</p>','published',strftime('%s','now'),strftime('%s','now'),strftime('%s','now'));"]);
	const pagePermalink = await fetch(base + '/pages/about');
	assert.equal(pagePermalink.status, 200, 'page path resolver rewrites /pages/:name to /p/:name');
	assert((await pagePermalink.text()).includes('Custom page body'));
	// Auth contracts: OAuth/SMS registries, legacy password verifier with
	// transparent Argon2id upgrade, identity table and extension login helper.
	const authContract = await fetch(base + '/ext-test/auth-contract');
	assert.equal(await authContract.text(), 'sms=true err= providers=1 found=true');
	assert.equal(queryDb("SELECT password_hash FROM users WHERE username='ada'").startsWith('argon2id$'), true);
	execFileSync('sqlite3', [path.join(tmp, 'muninn.db'), "UPDATE users SET password_hash = 'legacy$test_legacy$magic' WHERE username = 'ada';"]);
	const legacyLogin = await postForm('/login', { username: 'ada', password: 'legacypass' });
	assert.equal(legacyLogin.status, 303, 'legacy password verifier signs in');
	assert(legacyLogin.cookie);
	assert.equal(queryDb("SELECT password_hash FROM users WHERE username='ada'").startsWith('argon2id$'), true, 'legacy hash upgraded to argon2id');
	assert.equal(queryDb("SELECT COUNT(*) FROM audit_log WHERE action='password_upgrade' AND detail='test_legacy'"), '1');
	const upgradedLogin = await postForm('/login', { username: 'ada', password: 'legacypass' });
	assert.equal(upgradedLogin.status, 303, 'upgraded password still signs in');
	const idLogin = await fetch(base + '/ext-test/identity-login', { redirect: 'manual' });
	assert.equal(idLogin.status, 303, 'extension login helper redirects');
	assert(idLogin.headers.get('set-cookie')?.includes('muninn_session='), 'extension login helper sets session cookie');
	const idRow = queryDb("SELECT user_id || '|' || provider || '|' || subject FROM user_identities WHERE provider='test.oauth' AND subject='subj-xyz'");
	assert.match(idRow, /^\d+\|test.oauth\|subj-xyz$/);
	const idUser = Number(idRow.split('|')[0]);
	assert.equal(queryDb(`SELECT username FROM users WHERE id = ${idUser}`), 'extuser', 'OAuth identity auto-registers user');
	const idLoginAgain = await fetch(base + '/ext-test/identity-login', { redirect: 'manual' });
	assert.equal(idLoginAgain.status, 303);
	assert.equal(queryDb("SELECT COUNT(*) FROM user_identities WHERE provider='test.oauth' AND subject='subj-xyz'"), '1', 'identity login reuses binding');
	assert.equal(queryDb("SELECT COUNT(*) FROM users WHERE username LIKE 'extuser%'"), '1', 'no duplicate user created');
	const idCookie = (idLogin.headers.get('set-cookie') || '').split(';')[0];
	const idWorkspace = await fetch(base + '/workspace/write', { headers: { Cookie: idCookie } });
	assert.equal(idWorkspace.status, 200, 'extension-issued session can access workspace');
	const idConflict = await postForm('/api/story-modules', { intent: 'save', story_id: '1', module_type: 'test.review_radar', host: 'content', placement: 'content', data_json: '{}' }, idCookie);
	assert.notEqual(idConflict.status, 401, 'extension-issued session is recognized by middleware');

	// Embedded theme registration through the extension hook.
	const settingsBase = { site_name: 'Muninn', base_url: '', site_tagline: '', site_description: '', comments_enabled: '0', comments_enabled: '1', claps_enabled: '0', claps_enabled: '1', registration_mode: 'open', prefetch_enabled: '0', prefetch_enabled: '1' };
	const toDemo = await postForm('/workspace/settings/general', { ...settingsBase, public_theme: 'demo' }, ada);
	assert(toDemo.status === 303 || toDemo.status === 302, 'embedded theme can be activated');
	const demoHome = await (await fetch(base + '/')).text();
	assert(demoHome.includes('data-embedded-theme="demo"') && demoHome.includes('demo-theme-home'), 'embedded theme home template rendered');
	const themeCssMatch = /\/themes\/demo\/[0-9a-f]+\/theme\.css/.exec(demoHome);
	assert(themeCssMatch, 'embedded theme stylesheet URL emitted');
	const themeCss = await fetch(base + themeCssMatch[0]);
	assert.equal(themeCss.status, 200);
	assert.match(await themeCss.text(), /\.theme-demo \.demo-theme-home h1/, 'embedded theme CSS scoped to theme class');
	const toNeo = await postForm('/workspace/settings/general', { ...settingsBase, public_theme: 'neobrutalism' }, ada);
	assert(toNeo.status === 303 || toNeo.status === 302, 'switch back to builtin theme');

	// Create a review story and a plain story.
	const reviewDraft = await postForm('/workspace/write', { id: '', intent: 'save', title: 'Review Story', subtitle: 'A review', tags: 'reviews', body: '<h2>Verdict</h2><p>Great device</p>', cover_image: '' }, ada);
	assert.equal(reviewDraft.status, 303);
	const reviewId = Number(/id=(\d+)/.exec(reviewDraft.res.headers.get('location') || '')[1]);
	const reviewPub = await postForm('/workspace/write', { id: String(reviewId), intent: 'publish', title: 'Review Story', subtitle: 'A review', tags: 'reviews', body: '<h2>Verdict</h2><p>Great device</p>', cover_image: '' }, ada);
	assert.equal(reviewPub.status, 303);
	const plainDraft = await postForm('/workspace/write', { id: '', intent: 'save', title: 'Plain Story', subtitle: '', tags: 'notes', body: '<p>Just a normal article</p>', cover_image: '' }, ada);
	const plainId = Number(/id=(\d+)/.exec(plainDraft.res.headers.get('location') || '')[1]);
	await postForm('/workspace/write', { id: String(plainId), intent: 'publish', title: 'Plain Story', subtitle: '', tags: 'notes', body: '<p>Just a normal article</p>', cover_image: '' }, ada);

	// Unknown module still rejected even with an extension loaded.
	const unknown = await postForm('/api/story-modules', { intent: 'save', story_id: String(reviewId), module_type: 'acme.unknown', host: 'attachment', placement: 'sidebar', data_json: '{}' }, ada);
	assert.equal(unknown.status, 400);

	// Validation from the extension is enforced.
	const invalid = await postForm('/api/story-modules', { intent: 'save', story_id: String(reviewId), module_type: 'test.review_radar', host: 'attachment', placement: 'sidebar', data_json: '{"title":"Bad"}' }, ada);
	assert.equal(invalid.status, 400);
	assert.match(invalid.text, /requires scores/);

	// valid module save
	const saved = await postForm('/api/story-modules', {
		intent: 'save', story_id: String(reviewId), module_type: 'test.review_radar', host: 'attachment', placement: 'sidebar',
		data_json: JSON.stringify({ title: 'Scores', scores: [{ key: 'design', score: 8 }, { key: 'battery', score: 7 }] }),
	}, ada);
	assert.equal(saved.status, 200);
	const moduleId = jsonField(saved, 'id');
	assert(moduleId && moduleId.length >= 16);
	assert.equal(queryDb(`SELECT host || '|' || module_type || '|' || placement || '|' || schema_version FROM story_modules WHERE id = '${moduleId}'`), 'attachment|test.review_radar|sidebar|1');

	// single cardinality
	const second = await postForm('/api/story-modules', {
		intent: 'save', story_id: String(reviewId), module_type: 'test.review_radar', host: 'attachment', placement: 'sidebar',
		data_json: JSON.stringify({ scores: [{ key: 'x', score: 1 }] }),
	}, ada);
	assert.equal(second.status, 400);
	assert.match(second.text, /Only one test.review_radar module/);

	// placement/host restrictions
	const badHost = await postForm('/api/story-modules', {
		intent: 'save', story_id: String(reviewId), module_type: 'test.review_radar', host: 'content', placement: 'content',
		data_json: JSON.stringify({ scores: [] }),
	}, ada);
	assert.equal(badHost.status, 400);
	const badPlacement = await postForm('/api/story-modules', {
		intent: 'save', story_id: String(reviewId), module_type: 'test.review_radar', host: 'attachment', placement: 'header',
		data_json: JSON.stringify({ scores: [] }),
	}, ada);
	assert.equal(badPlacement.status, 400);

	// GET lists the module; other users cannot edit/read module APIs.
	const listed = await fetch(base + `/api/story-modules?story_id=${reviewId}`, { headers: { Cookie: ada } });
	assert.equal(listed.status, 200);
	const listJson = await listed.json();
	assert.equal(listJson.modules.length, 1);
	assert.equal(listJson.modules[0].id, moduleId);
	const bob = await postForm('/register', { username: 'bob', display_name: 'Bob', password: 'secret12' });
	const forged = await postForm('/api/story-modules', {
		intent: 'save', story_id: String(reviewId), module_type: 'test.review_radar', host: 'attachment', placement: 'sidebar',
		data_json: JSON.stringify({ scores: [] }),
	}, bob.cookie);
	assert.equal(forged.status, 403, 'non-owner cannot add modules');

	// Render: review story shows the sidebar module; plain story has no sidebar slot.
	const reviewHtml = await (await fetch(base + `/story/${reviewId}`)).text();
	assert(reviewHtml.includes('review-radar'), 'sidebar module rendered');
	assert(reviewHtml.includes('data-placement="sidebar"'), 'placement passed to renderer');
	assert(reviewHtml.includes('"battery"'), 'module data rendered');
	assert(reviewHtml.includes('data-mb-placement="sidebar"'), 'generic sidebar slot rendered');
	assert(reviewHtml.includes('has-aside'), 'layout has aside class');
	const plainHtml = await (await fetch(base + `/story/${plainId}`)).text();
	assert(!plainHtml.includes('review-radar'), 'plain story has no attachment module');
	assert(!plainHtml.includes('data-mb-placement="sidebar"'), 'plain story has no sidebar slot');
	// Permalink provider renders canonical links as /articles/:id; inbound path resolver serves it.
	assert(reviewHtml.includes(`/articles/${reviewId}`), 'permalink provider used for story links/canonical');
	const legacyPath = await fetch(base + `/articles/${reviewId}`);
	assert.equal(legacyPath.status, 200, 'path resolver rewrites /articles/:id to /story/:id');
	const legacyHtml = await legacyPath.text();
	assert(legacyHtml.includes('review-radar'), 'rewritten path renders the story');
	const oldPath = await fetch(base + `/old-article/${reviewId}`, { redirect: 'manual' });
	assert.equal(oldPath.status, 301, 'old permalink returns permanent redirect');
	assert.equal(oldPath.headers.get('location'), `/articles/${reviewId}`);

	// Updates keep the same id and replace data.
	const updated = await postForm('/api/story-modules', {
		intent: 'save', story_id: String(reviewId), id: moduleId, module_type: 'test.review_radar', host: 'attachment', placement: 'sidebar',
		data_json: JSON.stringify({ title: 'Updated', scores: [{ key: 'design', score: 9 }] }),
	}, ada);
	assert.equal(updated.status, 200);
	assert.equal(jsonField(updated, 'id'), moduleId);
	assert.equal(queryDb(`SELECT COUNT(*) FROM story_modules WHERE story_id = ${reviewId}`), '1');

	// Editing the story snapshots the module into story_revision_modules.
	const edit1 = await postForm('/api/autosave', { id: String(reviewId), title: 'Review Story', subtitle: 'A review', tags: 'reviews', body: '<h2>Verdict</h2><p>Second edit</p>', cover_image: '' }, ada);
	assert.equal(edit1.status, 200);
	const rev1 = queryDb(`SELECT id FROM story_revisions WHERE story_id = ${reviewId} ORDER BY id DESC LIMIT 1`);
	assert(rev1 && Number(rev1) > 0, 'revision exists');
	assert.equal(queryDb(`SELECT COUNT(*) FROM story_revision_modules WHERE revision_id = ${rev1}`), '1');
	assert.equal(queryDb(`SELECT data_json FROM story_revision_modules WHERE revision_id = ${rev1}`).includes('Updated'), true);

	// Change module after snapshot, then restore revision -> module reverts.
	await postForm('/api/story-modules', {
		intent: 'save', story_id: String(reviewId), id: moduleId, module_type: 'test.review_radar', host: 'attachment', placement: 'sidebar',
		data_json: JSON.stringify({ title: 'After Snapshot', scores: [{ key: 'design', score: 6 }] }),
	}, ada);
	const restore = await postForm(`/workspace/story/${reviewId}/revisions`, { story_id: String(reviewId), revision_id: rev1 }, ada);
	assert.equal(restore.status, 303);
	assert.equal(queryDb(`SELECT COUNT(*) FROM story_modules WHERE story_id = ${reviewId}`), '1');
	assert(queryDb(`SELECT data_json FROM story_modules WHERE id = '${moduleId}'`).includes('Updated'), 'revision restore brings module data back');

	// Content-model extension block: module rows with host=content are resolved
	// through the content document by module id and rendered inline.
	const noteSaved = await postForm('/api/story-modules', {
		intent: 'save', story_id: String(reviewId), module_type: 'test.content_note', host: 'content', placement: 'content',
		data_json: JSON.stringify({ text: 'inline-note-42' }),
	}, ada);
	assert.equal(noteSaved.status, 200);
	const noteId = jsonField(noteSaved, 'id');
	const contentDoc = JSON.stringify({
		version: 1,
		blocks: [
			{ id: 'b1', type: 'paragraph', html: 'Before extension' },
			{ id: 'b2', type: 'module', module_id: noteId, module_type: 'test.content_note' },
			{ id: 'b3', type: 'paragraph', html: 'After extension' },
		],
	});
	execFileSync('sqlite3', [path.join(tmp, 'muninn.db'), `UPDATE stories SET content_json='${contentDoc.replaceAll("'", "''")}' WHERE id=${reviewId};`]);
	const contentHtml = await (await fetch(base + `/story/${reviewId}`)).text();
	assert(contentHtml.includes('Before extension') && contentHtml.includes('After extension'), 'content document paragraphs rendered');
	assert(contentHtml.includes('class="content-note"') && contentHtml.includes('inline-note-42'), 'content module rendered via extension registry');
	assert(contentHtml.includes('data-module-id="' + noteId + '"'), 'content module id passed to renderer');
	// Content-host module with unknown id is skipped without losing paragraphs.
	const unknownDoc = JSON.stringify({ version: 1, blocks: [{ id: 'b1', type: 'paragraph', html: 'Kept paragraph' }, { id: 'b2', type: 'module', module_id: 'missing-id', module_type: 'test.content_note' }] });
	execFileSync('sqlite3', [path.join(tmp, 'muninn.db'), `UPDATE stories SET content_json='${unknownDoc.replaceAll("'", "''")}' WHERE id=${reviewId};`]);
	const fallbackHtml = await (await fetch(base + `/story/${reviewId}`)).text();
	assert(fallbackHtml.includes('Kept paragraph'), 'missing module block keeps surrounding content');
	await postForm('/api/story-modules', { intent: 'delete', story_id: String(reviewId), id: noteId }, ada);

	// Generic locked/read-only extension content: offline import only, immutable
	// through normal saves, metadata edits allowed, extension renderer used.
	const lockedDocObj = { version: 1, locked: true, blocks: [{ id: 'locked-1', type: 'extension', block_type: 'test.locked_note', read_only: true, data: { text: 'Locked note body' } }] };
	const lockedDoc = JSON.stringify(lockedDocObj);
	const newLocked = await postForm('/api/autosave', { id: '', title: 'New Locked', subtitle: '', tags: '', body: '', content_json: lockedDoc, cover_image: '' }, ada);
	assert.equal(newLocked.status, 400, 'locked content cannot be introduced through normal API');
	assert.match(newLocked.text, /can only be imported offline/);
	execFileSync('sqlite3', [path.join(tmp, 'muninn.db'), `UPDATE stories SET content_json='${lockedDoc.replaceAll("'", "''")}', body='<p>Locked note body</p>' WHERE id=${plainId};`]);
	const lockedChanged = JSON.stringify({ version: 1, locked: true, blocks: [{ id: 'locked-1', type: 'extension', block_type: 'test.locked_note', read_only: true, data: { text: 'Tampered' } }] });
	const lockedMutate = await postForm('/api/autosave', { id: String(plainId), title: 'Plain Story', subtitle: '', tags: 'notes', body: '', content_json: lockedChanged, cover_image: '' }, ada);
	assert.equal(lockedMutate.status, 400, 'locked content mutation rejected');
	assert.match(lockedMutate.text, /read-only/);
	const lockedReplace = await postForm('/api/autosave', { id: String(plainId), title: 'Plain Story', subtitle: '', tags: 'notes', body: '', content_json: JSON.stringify({ version: 1, blocks: [{ id: 'p1', type: 'paragraph', html: 'replace' }] }), cover_image: '' }, ada);
	assert.equal(lockedReplace.status, 400, 'locked content cannot be replaced');
	const lockedMeta = await postForm('/api/autosave', { id: String(plainId), title: 'Plain Story', subtitle: 'Locked meta updated', tags: 'notes', body: '', content_json: lockedDoc, cover_image: '' }, ada);
	assert.equal(lockedMeta.status, 200, 'metadata edit allowed while locked content preserved');
	const storedLocked = JSON.parse(queryDb(`SELECT content_json FROM stories WHERE id=${plainId}`));
	assert.equal(storedLocked.locked, true);
	assert.equal(storedLocked.blocks[0].block_type, 'test.locked_note');
	assert.deepEqual(storedLocked.blocks[0].data, { text: 'Locked note body' });
	const lockedPage = await (await fetch(base + `/articles/${plainId}`)).text();
	assert(lockedPage.includes('class="locked-note"') && lockedPage.includes('data-locked-note="1"'), 'locked content rendered by extension block renderer');
	const lockedWriteHtml = await (await fetch(base + `/workspace/write?id=${plainId}`, { headers: { Cookie: ada } })).text();
	assert(lockedWriteHtml.includes('data-editor-locked-preview'), 'write page exposes locked preview field');
	assert(lockedWriteHtml.includes('locked-note') && lockedWriteHtml.includes('Locked note body'), 'locked preview rendered by extension for read-only editor');
	// restore normal content for the remaining story assertions
	execFileSync('sqlite3', [path.join(tmp, 'muninn.db'), `UPDATE stories SET content_json='${JSON.stringify({ version: 1, blocks: [{ id: 'p1', type: 'paragraph', html: 'Just a normal article' }] }).replaceAll("'", "''")}' WHERE id=${plainId};`]);

	// Delete module: page loses the module immediately.
	const del = await postForm('/api/story-modules', { intent: 'delete', story_id: String(reviewId), id: moduleId }, ada);
	assert.equal(del.status, 200);
	assert.equal(queryDb(`SELECT COUNT(*) FROM story_modules WHERE story_id = ${reviewId}`), '0');
	const afterDelete = await (await fetch(base + `/story/${reviewId}`)).text();
	assert(!afterDelete.includes('review-radar'), 'deleted module no longer rendered');

	console.log('extensions smoke: OK');
} finally {
	if (server && server.exitCode === null) {
		server.kill('SIGKILL');
		await new Promise(r => setTimeout(r, 150));
	}
	try { fs.rmSync(tmp, { recursive: true, force: true }); } catch {}
}
