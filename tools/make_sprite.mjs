// Build an SVG symbol sprite from a directory of 24x24 outline SVGs.
//
// Usage: node tools/make_sprite.mjs <src_dir> <out.svg>
// Each `<name>.svg` becomes `<symbol id="<name>" viewBox="...">` with the source
// element's children copied verbatim (attributes other than viewBox are dropped so
// stroke colour/size stay controllable through CSS).
import fs from 'node:fs';
import path from 'node:path';

const [srcDir, outFile] = process.argv.slice(2);
if (!srcDir || !outFile) {
	console.error('usage: make_sprite.mjs <src_dir> <out.svg>');
	process.exit(2);
}
const entries = fs.readdirSync(srcDir).filter(f => f.endsWith('.svg')).sort();
const symbols = [];
for (const file of entries) {
	const name = path.basename(file, '.svg');
	const raw = fs.readFileSync(path.join(srcDir, file), 'utf8');
	const viewBox = /viewBox="([^"]+)"/.exec(raw)?.[1] || '0 0 24 24';
	const body = raw.replace(/^[\s\S]*?<svg[^>]*>/, '').replace(/<\/svg>[\s\S]*$/, '').trim();
	symbols.push(`<symbol id="${name}" viewBox="${viewBox}">${body}</symbol>`);
}
const sprite = `<svg xmlns="http://www.w3.org/2000/svg" width="0" height="0" style="position:absolute" aria-hidden="true" focusable="false">\n${symbols.join('\n')}\n</svg>\n`;
fs.writeFileSync(outFile, sprite);
console.log(`sprite: ${symbols.length} symbols -> ${outFile}`);
