import fs from 'node:fs';
import path from 'node:path';
import {fileURLToPath} from 'node:url';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const pkg = path.join(root, 'node_modules/katex');
const dist = path.join(pkg, 'dist');
const read = f => fs.readFileSync(f, 'utf8');
const css = read(path.join(dist, 'katex.min.css')).replace(/src:url\((fonts\/[^)]+\.woff2)\)[^}]+/g, (_, filename) =>
  'src:url(data:font/woff2;base64,' + fs.readFileSync(path.join(dist, filename)).toString('base64') + ') format("woff2")');
if (css.includes('url(fonts/')) throw new Error('Unbundled math fonts');
const template = read(path.join(root, 'scripts/math.html'));
const html = template.replace('/* CSS */', () => css).replace('/* JS */', () => read(path.join(dist, 'katex.min.js')));
const out = path.join(root, 'Sources/OrbitDeskApp/Resources');
fs.writeFileSync(path.join(out, 'math.html'), html);
fs.copyFileSync(path.join(pkg, 'LICENSE'), path.join(out, 'KaTeX-LICENSE.txt'));
