// Runs a multi-file test fragment as one ESM module while preserving the
// original argv/cwd behavior. Keeps large smoke suites exportable as small
// named fragments without a bundler.
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

export async function runFragments(metaUrl, files) {
	const dir = path.dirname(fileURLToPath(metaUrl));
	const source = files.map(name => fs.readFileSync(path.join(dir, name), 'utf8')).join('\n');
	const tmp = path.join(os.tmpdir(), `muninn-test-${process.pid}-${Date.now()}-${Math.random().toString(36).slice(2)}.mjs`);
	fs.writeFileSync(tmp, source);
	try {
		await import(pathToFileURL(tmp).href);
	} finally {
		try { fs.unlinkSync(tmp); } catch {}
	}
}
