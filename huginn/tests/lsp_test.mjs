// CLI/LSP smoke test: init project skeleton, fallback .hg diagnostics, OLS proxy virtual docs.
import { spawn, spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import assert from 'node:assert';

const huginc = process.argv[2] || '/tmp/huginc_lsp_test';
const sdk = process.argv[3] || process.cwd();
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'huginn-lsp-test-'));
const app = path.join(tmp, 'app');

class LspClient {
	constructor(args, env = {}) {
		this.child = spawn(huginc, ['lsp', app, ...args], { stdio: ['pipe', 'pipe', 'pipe'], env: { ...process.env, ...env } });
		this.buf = Buffer.alloc(0);
		this.nextId = 1;
		this.pending = new Map();
		this.notes = [];
		this.stderr = '';
		this.child.stdout.on('data', (d) => {
			this.buf = Buffer.concat([this.buf, d]);
			while (true) {
				const idx = this.buf.indexOf('\r\n\r\n');
				if (idx < 0) break;
				const m = /Content-Length: (\d+)/i.exec(this.buf.slice(0, idx).toString());
				if (!m) throw new Error('bad LSP header');
				const len = +m[1];
				if (this.buf.length < idx + 4 + len) break;
				const msg = JSON.parse(this.buf.slice(idx + 4, idx + 4 + len).toString());
				this.buf = this.buf.slice(idx + 4 + len);
				const p = this.pending.get(msg.id);
				if (msg.id !== undefined && p) { this.pending.delete(msg.id); p.resolve(msg); } else this.notes.push(msg);
			}
		});
		this.child.stderr.on('data', (d) => this.stderr += d);
		this.exited = new Promise((resolve) => this.child.on('exit', (code) => resolve(code)));
	}
	send(obj) {
		const s = Buffer.from(JSON.stringify(obj));
		this.child.stdin.write(`Content-Length: ${s.length}\r\n\r\n`);
		this.child.stdin.write(s);
	}
	request(method, params) {
		const id = this.nextId++;
		return new Promise((resolve, reject) => {
			this.pending.set(id, { resolve });
			this.send({ jsonrpc: '2.0', id, method, params });
			setTimeout(() => reject(new Error(`timeout ${method}: ${this.stderr}`)), 10000).unref();
		});
	}
	notify(method, params) { this.send({ jsonrpc: '2.0', method, params }); }
	async waitFor(fn, label) {
		const start = Date.now();
		while (Date.now() - start < 8000) {
			const v = fn();
			if (v) return v;
			await new Promise((r) => setTimeout(r, 40));
		}
		throw new Error(`timeout waiting ${label}: notes=${JSON.stringify(this.notes)} stderr=${this.stderr}`);
	}
	async close() {
		await this.request('shutdown', {});
		this.notify('exit', {});
		const code = await Promise.race([
			this.exited,
			new Promise((_, reject) => setTimeout(() => reject(new Error('lsp exit timeout: ' + this.stderr)), 4000)),
		]);
		assert.equal(code, 0);
	}
}

const fakeOls = `#!/usr/bin/env node
const fs = require('fs');
const logPath = process.env.FAKE_OLS_LOG;
function log(o) { if (logPath) fs.appendFileSync(logPath, JSON.stringify(o) + '\\n'); }
function send(o) { const b = Buffer.from(JSON.stringify(o)); process.stdout.write('Content-Length: ' + b.length + '\\r\\n\\r\\n'); process.stdout.write(b); }
function lineOf(text, needle) { const ls = text.split('\\n'); for (let i = 0; i < ls.length; i++) if (ls[i].includes(needle)) return i; return 0; }
let buf = Buffer.alloc(0);
const texts = new Map();
process.stdin.on('data', (d) => {
	buf = Buffer.concat([buf, d]);
	while (true) {
		const idx = buf.indexOf('\\r\\n\\r\\n'); if (idx < 0) break;
		const m = /Content-Length: (\\d+)/i.exec(buf.slice(0, idx).toString()); if (!m) break;
		const len = +m[1]; if (buf.length < idx + 4 + len) break;
		const msg = JSON.parse(buf.slice(idx + 4, idx + 4 + len).toString()); buf = buf.slice(idx + 4 + len);
		log(msg);
		const method = msg.method, id = msg.id;
		if (method === 'initialize') {
			send({ jsonrpc: '2.0', id, result: { capabilities: { textDocumentSync: 2, completionProvider: { triggerCharacters: ['.'] } } } });
		} else if (method === 'textDocument/didOpen') {
			const td = msg.params.textDocument; texts.set(td.uri, td.text);
			const line = lineOf(td.text, 'State :: struct');
			send({ jsonrpc: '2.0', method: 'textDocument/publishDiagnostics', params: { uri: td.uri, diagnostics: [{ range: { start: { line, character: 1 }, end: { line, character: 2 } }, severity: 1, source: 'fake-ols', message: 'fake open diagnostic' }] } });
		} else if (method === 'textDocument/didChange') {
			const td = msg.params.textDocument; const text = msg.params.contentChanges[0].text; texts.set(td.uri, text);
			const line = lineOf(text, 'Props :: struct');
			send({ jsonrpc: '2.0', method: 'textDocument/publishDiagnostics', params: { uri: td.uri, diagnostics: [{ range: { start: { line, character: 0 }, end: { line, character: 1 } }, severity: 2, source: 'fake-ols', message: 'fake change diagnostic' }] } });
		} else if (method === 'textDocument/completion') {
			const uri = msg.params.textDocument.uri; const text = texts.get(uri) || '';
			const line = lineOf(text, 'State :: struct');
			send({ jsonrpc: '2.0', id, result: { isIncomplete: false, items: [{ label: 'hg.get', textEdit: { range: { start: { line, character: 2 }, end: { line, character: 5 } }, newText: 'hg.get' } }] } });
		} else if (method === 'shutdown') {
			send({ jsonrpc: '2.0', id, result: null });
		} else if (method === 'exit') {
			process.exit(0);
		} else if (id !== undefined) {
			send({ jsonrpc: '2.0', id, result: null });
		}
	}
});
`;

try {
	const init = spawnSync(huginc, ['init', app, '--sdk', sdk], { encoding: 'utf8' });
	assert.equal(init.status, 0, init.stderr);
	const olsConfig = JSON.parse(fs.readFileSync(path.join(app, '.ols.json'), 'utf8'));
	assert.equal(olsConfig.collections[0].name, 'huginn');
	assert.equal(olsConfig.collections[0].path, sdk);
	const widgetDir = path.join(app, 'src', 'components');
	fs.mkdirSync(widgetDir, { recursive: true });
	fs.writeFileSync(path.join(widgetDir, 'widget.hg'), `<script lang="odin">
State :: struct { class: string }
Props :: struct {
	title: string,
	count: int,
	extra_class: string,
}
setup :: proc(ctx: ^State, props: Props) {
	ctx.class = props.extra_class
}
</script>
<template>
	<div class={ctx.class}><slot /><slot name="header" /><slot name="footer" /></div>
</template>
`);

	// ---- Fallback mode: .hg template parse + odin check diagnostics mapped back ----
	{
		const client = new LspClient(['--no-ols']);
		const initResp = await client.request('initialize', { processId: process.pid, rootUri: 'file://' + app, capabilities: {} });
		assert.equal(initResp.result.capabilities.textDocumentSync, 1);
		client.notify('initialized', {});
		const uri = 'file://' + path.join(app, 'src', 'index.hg');
		const source = `<script lang="odin">
State :: struct {}
Props :: struct {}
setup :: proc(ctx: ^State, props: Props) {
	_ = ctx
	_ = props
	bad_symbol()
}
</script>
<template><div>ok</div></template>
`;
		client.notify('textDocument/didOpen', { textDocument: { uri, languageId: 'html', version: 1, text: source } });
		const msg = await client.waitFor(() => client.notes.find((n) => n.method === 'textDocument/publishDiagnostics' && n.params.uri === uri && n.params.diagnostics.length > 0), 'fallback diagnostics');
		const d = msg.params.diagnostics[0];
		assert.equal(d.source, 'odin');
		assert.match(d.message, /bad_symbol/);
		assert.equal(d.range.start.line, 6, 'fallback diagnostic line mapped to .hg');

		// Template completions: state fields in expressions and tags after '<'.
		const tplUri = 'file://' + path.join(app, 'src', 'tpl.hg');
		const tplSource = `<script lang="odin">
State :: struct { title: string }
Props :: struct {}
setup :: proc(ctx: ^State, props: Props) { ctx.title = props.title }
</script>
<template>
  <div>{ctx.title}</div>
  <div></div>
</template>`;
		client.notify('textDocument/didOpen', { textDocument: { uri: tplUri, languageId: 'html', version: 1, text: tplSource } });
		const exprComp = await client.request('textDocument/completion', { textDocument: { uri: tplUri }, position: { line: 6, character: 8 } });
		assert(exprComp.result.items.some((i) => i.label === 'ctx.title'), 'template expression completion should suggest State fields');
		const tagComp = await client.request('textDocument/completion', { textDocument: { uri: tplUri }, position: { line: 7, character: 3 } });
		assert(tagComp.result.items.some((i) => i.label === 'div'), 'template tag completion should suggest HTML tags');
		assert(tagComp.result.items.some((i) => i.label === 'Widget'), 'template tag completion should suggest project components');

		// bind: attribute target completions (only value/checked, replacing the token).
		const bindUri = 'file://' + path.join(app, 'src', 'bindcomp.hg');
		const bindSource = `<script lang="odin">
State :: struct {
	title: string,
	agree: bool,
}
Props :: struct {}
setup :: proc(ctx: ^State, props: Props) {
	ctx.title = props.title
	ctx.agree = false
}
</script>
<template>
  <input bind: />
  <input bind:v />
  <input bind:value={ctx.} />
</template>`;
		client.notify('textDocument/didOpen', { textDocument: { uri: bindUri, languageId: 'html', version: 1, text: bindSource } });
		const bindLines = bindSource.split('\n');
		const bindEmptyLine = bindLines.findIndex(l => l.includes('<input bind: '));
		const bindEmptyText = bindLines[bindEmptyLine];
		const bindEmptyCol = bindEmptyText.indexOf('bind:') + 'bind:'.length;
		const bindEmptyComp = await client.request('textDocument/completion', { textDocument: { uri: bindUri }, position: { line: bindEmptyLine, character: bindEmptyCol } });
		const bindEmptyItems = bindEmptyComp.result.items;
		assert.deepEqual(bindEmptyItems.map(i => i.label).sort(), ['bind:checked', 'bind:value'], 'bind: completion should list only supported bindings');
		const bindValueItem = bindEmptyItems.find(i => i.label === 'bind:value');
		assert.equal(bindValueItem.textEdit.newText, 'bind:value');
		assert.equal(bindValueItem.textEdit.range.start.character, bindEmptyText.indexOf('bind:'));
		assert.equal(bindValueItem.textEdit.range.end.character, bindEmptyCol);
		const bindPartialLine = bindLines.findIndex(l => l.includes('<input bind:v '));
		const bindPartialText = bindLines[bindPartialLine];
		const bindPartialCol = bindPartialText.indexOf('bind:v') + 'bind:v'.length;
		const bindPartialComp = await client.request('textDocument/completion', { textDocument: { uri: bindUri }, position: { line: bindPartialLine, character: bindPartialCol } });
		assert.deepEqual(bindPartialComp.result.items.map(i => i.label), ['bind:value'], 'bind:v should filter to value');
		assert.equal(bindPartialComp.result.items[0].textEdit.newText, 'bind:value');
		assert.equal(bindPartialComp.result.items[0].textEdit.range.start.character, bindPartialText.indexOf('bind:'));
		assert.equal(bindPartialComp.result.items[0].textEdit.range.end.character, bindPartialCol);
		const bindExprLine = bindLines.findIndex(l => l.includes('bind:value={ctx.}'));
		const bindExprText = bindLines[bindExprLine];
		const bindExprCol = bindExprText.indexOf('ctx.') + 'ctx.'.length;
		const bindExprComp = await client.request('textDocument/completion', { textDocument: { uri: bindUri }, position: { line: bindExprLine, character: bindExprCol } });
		const bindExprLabels = bindExprComp.result.items.map(i => i.label);
		assert(bindExprLabels.includes('ctx.title') && bindExprLabels.includes('ctx.agree'), 'binding expression should suggest state fields');

		// Component props + named slot completions from project component files.
		const compUri = 'file://' + path.join(app, 'src', 'comp.hg');
		const compSource = `<script lang="odin">
State :: struct { title: string, count: int }
Props :: struct { heading: string, count: int }
setup :: proc(ctx: ^State, props: Props) {
	ctx.title = props.heading
	_ = props.
	_ = ctx.
}
</script>
<template>
  <Widget  />
  <Widget ex />
  <Widget>
    <div slot=""></div>
  </Widget>
</template>`;
		client.notify('textDocument/didOpen', { textDocument: { uri: compUri, languageId: 'html', version: 1, text: compSource } });
		const compLines = compSource.split('\n');
		const compAllLine = compLines.findIndex(l => l.includes('<Widget  />'));
		const compAllCol = compLines[compAllLine].indexOf('<Widget ') + '<Widget '.length;
		const compAll = await client.request('textDocument/completion', { textDocument: { uri: compUri }, position: { line: compAllLine, character: compAllCol } });
		const compAllLabels = compAll.result.items.map(i => i.label);
		assert(compAllLabels.includes('title') && compAllLabels.includes('count') && compAllLabels.includes('extra_class'), 'component tag completion should suggest Props fields');
		const compFilteredLine = compLines.findIndex(l => l.includes('<Widget ex />'));
		const compFilteredCol = compLines[compFilteredLine].indexOf('ex') + 2;
		const compFiltered = await client.request('textDocument/completion', { textDocument: { uri: compUri }, position: { line: compFilteredLine, character: compFilteredCol } });
		assert.deepEqual(compFiltered.result.items.map(i => i.label), ['extra_class'], 'partial component prop should filter by prefix');
		const slotLine = compLines.findIndex(l => l.includes('<div slot=""'));
		const slotCol = compLines[slotLine].indexOf('slot="') + 'slot="'.length;
		const slotComp = await client.request('textDocument/completion', { textDocument: { uri: compUri }, position: { line: slotLine, character: slotCol } });
		assert.deepEqual(slotComp.result.items.map(i => i.label).sort(), ['footer', 'header'], 'slot value completion should suggest child named slots');
		const propsLine = compLines.findIndex(l => l.trim() === '_ = props.');
		const propsCol = compLines[propsLine].indexOf('props.') + 'props.'.length;
		const propsComp = await client.request('textDocument/completion', { textDocument: { uri: compUri }, position: { line: propsLine, character: propsCol } });
		const propsLabels = propsComp.result.items.map(i => i.label);
		assert(propsLabels.includes('props.heading') && propsLabels.includes('props.count'), 'script props completion should suggest Props fields');
		const propsItem = propsComp.result.items.find(i => i.label === 'props.heading');
		assert.equal(propsItem.textEdit.newText, 'props.heading');
		assert.equal(propsItem.textEdit.range.start.character, compLines[propsLine].indexOf('props.'));
		const ctxLine = compLines.findIndex(l => l.trim() === '_ = ctx.');
		const ctxCol = compLines[ctxLine].indexOf('ctx.') + 'ctx.'.length;
		const ctxComp = await client.request('textDocument/completion', { textDocument: { uri: compUri }, position: { line: ctxLine, character: ctxCol } });
		const ctxLabels = ctxComp.result.items.map(i => i.label);
		assert(ctxLabels.includes('ctx.title') && ctxLabels.includes('ctx.count'), 'script ctx completion should suggest State fields');

		// Local template diagnostics (unsupported binding).
		const badUri = 'file://' + path.join(app, 'src', 'badbind.hg');
		const badSource = `<script lang="odin">
State :: struct { x: string }
</script>
<template><div><span bind:foo="x">x</span></div></template>`;
		client.notify('textDocument/didOpen', { textDocument: { uri: badUri, languageId: 'html', version: 1, text: badSource } });
		const badDiag = await client.waitFor(() => client.notes.find((n) => n.method === 'textDocument/publishDiagnostics' && n.params.uri === badUri && n.params.diagnostics.some((d) => d.source === 'huginn' && /unsupported binding/.test(d.message))), 'template diagnostic');
		assert(badDiag, 'unsupported bind diagnostic expected');
		await client.close();
	}

	// ---- OLS proxy mode: virtual .odin doc, full sync, rewritten diagnostics/completions ----
	{
		const fakePath = path.join(tmp, 'fake_ols.cjs');
		const logPath = path.join(tmp, 'fake_ols.jsonl');
		fs.writeFileSync(fakePath, fakeOls);
		fs.chmodSync(fakePath, 0o755);
		const client = new LspClient(['--ols', fakePath], { FAKE_OLS_LOG: logPath });
		const initResp = await client.request('initialize', { processId: process.pid, rootUri: 'file://' + app, capabilities: {} });
		assert.equal(initResp.result.capabilities.textDocumentSync, 1, 'sync forced to full for virtual docs');
		client.notify('initialized', {});
		const uri = 'file://' + path.join(app, 'src', 'tricky.hg');
		const source = `<script lang="odin">
State :: struct {
	count: ^hg.Signal(int),
}

Props :: struct {}

setup :: proc(ctx: ^State, props: Props) {
	_ = props
	ctx.count = hg.create_signal(1)
}

@(form_action)
save :: proc(req: ^server.Request, res: ^server.Response) -> server.Form_Result {
	_ = req
	_ = res
	return server.Form_Result{redirect = "/"}
}
</script>
<template><div>{hg.get(ctx.count)}</div></template>
`;
		client.notify('textDocument/didOpen', { textDocument: { uri, languageId: 'html', version: 1, text: source } });
		const diagMsg = await client.waitFor(() => client.notes.find((n) => n.method === 'textDocument/publishDiagnostics' && n.params.uri === uri && n.params.diagnostics.length > 0), 'mapped open diagnostics');
		assert.equal(diagMsg.params.diagnostics[0].source, 'fake-ols');
		assert.equal(diagMsg.params.diagnostics[0].range.start.line, 1, 'virtual diagnostic line mapped back');

		const log = () => fs.readFileSync(logPath, 'utf8').trim().split('\n').map(JSON.parse);
		let entries = log();
		const opened = entries.find((m) => m.method === 'textDocument/didOpen');
		assert(opened, 'OLS received didOpen');
		assert(opened.params.textDocument.uri.endsWith('script.odin'));
		assert.match(opened.params.textDocument.text, /^package huginn_virtual/);
		assert.match(opened.params.textDocument.text, /import hg "huginn:core"/);
		assert.match(opened.params.textDocument.text, /import server "huginn:server"/);
		assert(!opened.params.textDocument.text.includes('@(form_action)'), 'form_action annotation stripped');
		assert(!entries.some((m) => m.method === 'textDocument/didOpen' && m.params.textDocument.uri === uri), 'raw .hg never sent to OLS');

		const completion = await client.request('textDocument/completion', { textDocument: { uri }, position: { line: 8, character: 0 } });
		const item = completion.result.items[0];
		assert.equal(item.textEdit.range.start.line, 1, 'completion range mapped back');
		assert.equal(item.textEdit.range.start.character, 2);

		const source2 = source.replace('Props :: struct {}', 'Props :: struct { name: string }');
		client.notify('textDocument/didChange', { textDocument: { uri, version: 2 }, contentChanges: [{ text: source2 }] });
		const changeMsg = await client.waitFor(() => client.notes.find((n) => n.method === 'textDocument/publishDiagnostics' && n.params.uri === uri && n.params.diagnostics[0]?.severity === 2), 'mapped change diagnostics');
		assert.equal(changeMsg.params.diagnostics[0].range.start.line, 5, 'change diagnostic line mapped');
		entries = log();
		const changed = entries.filter((m) => m.method === 'textDocument/didChange').at(-1);
		assert(changed && changed.params.textDocument.uri.endsWith('script.odin'));
		assert(changed.params.contentChanges[0].text.includes('name: string'));

		// Template completion bypasses OLS in proxy mode; template diagnostics merge into OLS diagnostics.
		const tplProxyUri = 'file://' + path.join(app, 'src', 'tplproxy.hg');
		const tplProxySource = `<script lang="odin">
State :: struct { title: string }
Props :: struct {}
setup :: proc(ctx: ^State, props: Props) { ctx.title = props.title }
</script>
<template><div bind:foo="x"><span>{ctx.title}</span></div></template>`;
		client.notify('textDocument/didOpen', { textDocument: { uri: tplProxyUri, languageId: 'html', version: 1, text: tplProxySource } });
		const proxyMerged = await client.waitFor(() => client.notes.find((n) => n.method === 'textDocument/publishDiagnostics' && n.params.uri === tplProxyUri && n.params.diagnostics.some((d) => d.source === 'huginn')), 'merged proxy diagnostics');
		assert(proxyMerged.params.diagnostics.some((d) => d.source === 'fake-ols'), 'OLS diagnostics should still be present');
		const proxyLines = tplProxySource.split('\n');
		const proxyLine = proxyLines.findIndex((l) => l.includes('{ctx.title}'));
		const proxyChar = proxyLines[proxyLine].indexOf('{') + 1;
		const proxyComp = await client.request('textDocument/completion', { textDocument: { uri: tplProxyUri }, position: { line: proxyLine, character: proxyChar } });
		assert(proxyComp.result.items.some((i) => i.label === 'ctx.title'), 'proxy template completion should be served locally');
		await client.close();
	}
	console.log('lsp test: OK');
} finally {
	fs.rmSync(tmp, { recursive: true, force: true });
}
