#!/usr/bin/env node
/**
 * Builds a single offline, CSP-locked HTML bundle wrapping @heyirisai/docx-editor-react
 * for OrbitDesk's sandboxed WKWebView Word editor.
 */
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { createRequire } from 'node:module';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const macRoot = path.resolve(__dirname, '..');
const outPath = path.join(macRoot, 'Sources/OrbitDeskApp/Resources/word-editor.html');

const require = createRequire(path.join(macRoot, 'package.json'));
const esbuild = require('esbuild');

const entrySource = `
import React from 'react';
import { createRoot } from 'react-dom/client';
import { DocxEditor } from '@heyirisai/docx-editor-react';
import { zhCN } from '@heyirisai/docx-editor-i18n';
import '@heyirisai/docx-editor-react/styles.css';

const post = (type, value) => {
  try { window.webkit.messageHandlers.wordBridge.postMessage({ type, value }); }
  catch (e) { console.error(e); }
};

function decodeBase64(b64) {
  const bin = atob(b64);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out.buffer;
}

function encodeBase64(buf) {
  const bytes = new Uint8Array(buf);
  let binary = '';
  const chunk = 0x8000;
  for (let i = 0; i < bytes.length; i += chunk) {
    binary += String.fromCharCode.apply(null, bytes.subarray(i, i + chunk));
  }
  return btoa(binary);
}

let ref = React.createRef();
let root = null;
let interacted = false;
let saving = false;

window.addEventListener('keydown', (e) => {
  if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === 's') {
    e.preventDefault();
    e.stopImmediatePropagation();
    post('save');
  } else {
    interacted = true;
  }
}, true);
window.addEventListener('pointerdown', () => { interacted = true; }, true);
window.addEventListener('beforeinput', () => { interacted = true; }, true);

const onChange = () => { if (interacted && !saving) post('changed'); };

window.__orbitdeskWord = {
  load(base64) {
    try {
      interacted = false;
      saving = false;
      ref = React.createRef();
      const buffer = decodeBase64(base64);
      if (!root) root = createRoot(document.getElementById('root'));
      root.render(
        React.createElement(DocxEditor, {
          ref,
          documentBuffer: buffer,
          i18n: zhCN,
          mode: 'editing',
          colorMode: 'light',
          initialZoom: Math.min(1, Math.max(0.4, (window.innerWidth - 48) / 810)),
          showFileOpen: false,
          showHelpMenu: false,
          showRuler: false,
          showOutline: false,
          onOpen: () => post('error', '请从项目文件打开另一份文档。'),
          onSave: () => { if (!saving) post('save'); },
          onChange,
          onCommentsChange: onChange,
          onError: (err) => post('error', String(err)),
          style: { height: '100%', width: '100%' }
        })
      );
    } catch (err) {
      post('error', String(err));
    }
  },
  async serialize() {
    saving = true;
    try {
      const bytes = await ref.current?.save();
      if (!bytes) throw new Error('Word 尚未载入或暂时无法保存。');
      post('bytes', encodeBase64(bytes));
    } catch (err) {
      post('error', String(err));
    } finally {
      saving = false;
    }
  },
  select() {
    post('selection', window.getSelection()?.toString() || '');
  }
};
`;

const result = await esbuild.build({
  stdin: {
    contents: entrySource,
    resolveDir: macRoot,
    loader: 'js',
    sourcefile: 'word-bridge-entry.js'
  },
  bundle: true,
  metafile: true,
  absWorkingDir: macRoot,
  minify: true,
  write: false,
  format: 'iife',
  platform: 'browser',
  target: 'safari17',
  define: { 'process.env.NODE_ENV': '"production"' },
  outdir: 'word',
  loader: { '.woff2': 'dataurl', '.woff': 'dataurl', '.svg': 'dataurl' }
});

const readOut = (ext) => result.outputFiles.find((f) => f.path.endsWith(ext))?.text || '';
const html = `<!doctype html><html lang="zh-CN"><meta charset="UTF-8">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data: blob:; font-src data: blob:; style-src 'unsafe-inline'; script-src 'unsafe-inline'">
<style>${readOut('.css')} html,body,#root{height:100%;margin:0;overflow:hidden;color:#1d1d1f;background:#fff}</style>
<div id="root"></div><script>${readOut('.js').replace(/<\/script/gi, '<\\/script')}</script></html>`;

fs.mkdirSync(path.dirname(outPath), { recursive: true });
fs.writeFileSync(outPath, html, 'utf8');
console.log(`Built ${outPath} (${(Buffer.byteLength(html) / 1024).toFixed(1)} KB)`);

// Collect notices only for packages that contributed to the offline editor.
const packages = new Set();
for (const input of Object.keys(result.metafile.inputs)) {
  const dir = input.match(/^(.*node_modules\/(?:@[^/]+\/)?[^/]+)\//)?.[1];
  if (dir) packages.add(dir);
}
const notices = ['OrbitDesk – Third-party notices for the offline Word editor'];
for (const dir of [...packages].sort()) {
  const root = path.join(macRoot, dir);
  const read = file => fs.readFileSync(path.join(root, file), 'utf8').replace(/\r\n?/g, '\n').trim();
  const pkg = JSON.parse(read('package.json'));
  const files = fs.readdirSync(root).filter(name => /^(license|licence|notice|copying)\b/i.test(name));
  if (!files.length) throw new Error('Missing license for ' + pkg.name);
  notices.push('============================================================\n' +
    pkg.name + ' ' + pkg.version + ' (' + pkg.license + ')', ...files.map(read));
  if (pkg.name === 'pako') {
    const header = read('lib/zlib/inflate.js').match(/\/\/ \(C\)[\s\S]*?(?=\n\s*\n)/);
    if (!header) throw new Error('Missing zlib notice');
    notices.push(header[0]);
  }
}
fs.writeFileSync(path.join(macRoot, 'THIRD_PARTY_NOTICES.txt'),
  notices.join('\n\n').replace(/[ \t]+$/gm, '') + '\n');
