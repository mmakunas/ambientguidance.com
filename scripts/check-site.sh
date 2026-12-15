#!/usr/bin/env bash
# Site checks. Same command locally and in CI: bash scripts/check-site.sh
set -euo pipefail
cd "$(dirname "$0")/.."

fail=0
step() { printf '\n== %s\n' "$1"; }
bad() { echo "FAIL: $1"; fail=1; }

step "HTML parses (html-validate 9.5.0)"
npx --yes html-validate@9.5.0 --config .htmlvalidate.json index.html rosie-demo/index.html || bad "html-validate"

step "JavaScript syntax"
node --check gate.js || bad "gate.js"
node --check tools/encrypt-gate.mjs || bad "tools/encrypt-gate.mjs"

step "CNAME"
[ "$(cat CNAME)" = "ambientguidance.com" ] || bad "CNAME must read exactly ambientguidance.com"

node --input-type=module - <<'NODE' || fail=1
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import vm from 'node:vm';

const root = process.cwd();
const htmlFiles = ['index.html', 'rosie-demo/index.html'];
let anyFail = false;

function runStep(title, fn) {
    console.log(`\n== ${title}`);
    const errs = [];
    try {
        fn(errs);
    } catch (err) {
        errs.push(err?.message || String(err));
    }
    if (errs.length > 0) {
        for (const e of errs) console.error('FAIL:', e);
        anyFail = true;
    }
}

async function runAsyncStep(title, fn) {
    console.log(`\n== ${title}`);
    const errs = [];
    try {
        await fn(errs);
    } catch (err) {
        errs.push(err?.message || String(err));
    }
    if (errs.length > 0) {
        for (const e of errs) console.error('FAIL:', e);
        anyFail = true;
    }
}

function parseHtml(html, fileLabel, errs) {
    const elements = [];
    const styles = [];
    let i = 0;
    while (i < html.length) {
        const lt = html.indexOf('<', i);
        if (lt === -1) break;
        if (html.startsWith('<!--', lt)) {
            const end = html.indexOf('-->', lt + 4);
            if (end === -1) { errs.push(`${fileLabel}: unclosed HTML comment`); break; }
            i = end + 3;
            continue;
        }
        if (html[lt + 1] === '!' || html[lt + 1] === '?' || html[lt + 1] === '/') {
            const gt = html.indexOf('>', lt + 1);
            if (gt === -1) break;
            i = gt + 1;
            continue;
        }
        let j = lt + 1;
        while (j < html.length && /[A-Za-z0-9:-]/.test(html[j])) j += 1;
        if (j === lt + 1) { i = lt + 1; continue; }
        const tag = html.slice(lt + 1, j).toLowerCase();
        const attrs = new Map();
        let selfClosing = false;
        while (j < html.length) {
            while (j < html.length && /\s/.test(html[j])) j += 1;
            if (j >= html.length) break;
            if (html[j] === '>') { j += 1; break; }
            if (html[j] === '/' && html[j + 1] === '>') { selfClosing = true; j += 2; break; }
            if (html[j] === '/') { j += 1; continue; }
            const nameStart = j;
            while (j < html.length && !/[\s=/>]/.test(html[j])) j += 1;
            const attrName = html.slice(nameStart, j).toLowerCase();
            while (j < html.length && /\s/.test(html[j])) j += 1;
            let attrVal = '';
            if (html[j] === '=') {
                j += 1;
                while (j < html.length && /\s/.test(html[j])) j += 1;
                if (html[j] === '"' || html[j] === "'") {
                    const q = html[j++];
                    const closeQ = html.indexOf(q, j);
                    if (closeQ === -1) {
                        errs.push(`${fileLabel}: unclosed quote in <${tag}>`);
                        j = html.length;
                        break;
                    }
                    attrVal = html.slice(j, closeQ);
                    j = closeQ + 1;
                } else {
                    const valStart = j;
                    while (j < html.length && !/[\s>]/.test(html[j])) j += 1;
                    attrVal = html.slice(valStart, j);
                }
            }
            if (attrName) attrs.set(attrName, attrVal);
        }
        elements.push({ tag, attrs, endOfOpen: j });
        if ((tag === 'script' || tag === 'style') && !selfClosing) {
            const m = new RegExp(`<\\/${tag}\\s*>`, 'i').exec(html.slice(j));
            if (!m) { errs.push(`${fileLabel}: unclosed <${tag}>`); break; }
            if (tag === 'style') styles.push(html.slice(j, j + m.index));
            j += m.index + m[0].length;
        }
        i = j;
    }
    return { html, elements, styles };
}

function existsExactCase(absPath) {
    const rel = path.relative(root, absPath);
    if (rel.startsWith('..') || path.isAbsolute(rel)) return false;
    if (rel === '') return true;
    let cur = root;
    for (const seg of rel.split(path.sep)) {
        if (!fs.existsSync(cur) || !fs.statSync(cur).isDirectory()) return false;
        if (!fs.readdirSync(cur).includes(seg)) return false;
        cur = path.join(cur, seg);
    }
    return true;
}

const parsedHtml = new Map();
const idsByFile = new Map();
const parseErrors = [];
for (const rel of htmlFiles) {
    const parsed = parseHtml(fs.readFileSync(path.resolve(root, rel), 'utf8'), rel, parseErrors);
    parsedHtml.set(rel, parsed);
    const ids = new Set();
    for (const { attrs } of parsed.elements) {
        const id = (attrs.get('id') || '').trim();
        if (id) ids.add(id);
    }
    idsByFile.set(rel, ids);
}

// 1. Local assets
runStep('Local assets (href, src, CSS url)', (errs) => {
    errs.push(...parseErrors);
    let resolved = 0;

    function checkRef(raw, baseDir, label, sourceFile) {
        const val = raw.trim();
        if (!val) { errs.push(`${label}: empty reference`); return; }
        if (/^(?:https?:|mailto:|tel:|data:)/i.test(val)) return;
        if (/^\/\//.test(val) || /^javascript:/i.test(val)) {
            errs.push(`${label}: disallowed URL scheme (${val})`);
            return;
        }
        const hashIdx = val.indexOf('#');
        const beforeHash = hashIdx === -1 ? val : val.slice(0, hashIdx);
        const fragRaw = hashIdx === -1 ? '' : val.slice(hashIdx + 1);
        const pathPart = beforeHash.split('?')[0];
        if (pathPart === '') {
            if (fragRaw && sourceFile) {
                let frag;
                try { frag = decodeURIComponent(fragRaw); }
                catch { errs.push(`${label}: bad fragment encoding (${val})`); return; }
                if (!idsByFile.get(sourceFile)?.has(frag)) {
                    errs.push(`${label}: missing in-page target #${frag}`);
                }
            }
            return;
        }
        let decoded;
        try { decoded = decodeURIComponent(pathPart); }
        catch { errs.push(`${label}: bad percent-encoding (${val})`); return; }
        const abs = decoded.startsWith('/')
            ? path.resolve(root, decoded.slice(1))
            : path.resolve(baseDir, decoded);
        if (abs !== root && !abs.startsWith(root + path.sep)) {
            errs.push(`${label}: path escapes repo root (${val})`);
            return;
        }
        if (!existsExactCase(abs)) { errs.push(`${label}: missing local target ${val}`); return; }
        let target = abs;
        const st = fs.statSync(abs);
        if (st.isDirectory()) {
            target = path.join(abs, 'index.html');
            if (!existsExactCase(target) || !fs.statSync(target).isFile()) {
                errs.push(`${label}: directory target missing index.html (${val})`);
                return;
            }
        } else if (!st.isFile()) {
            errs.push(`${label}: not a regular file (${val})`);
            return;
        }
        resolved += 1;
        const targetRel = path.relative(root, target);
        if (fragRaw && idsByFile.has(targetRel)) {
            let frag;
            try { frag = decodeURIComponent(fragRaw); }
            catch { errs.push(`${label}: bad fragment encoding (${val})`); return; }
            if (!idsByFile.get(targetRel).has(frag)) {
                errs.push(`${label}: missing target #${frag} in ${targetRel}`);
            }
        }
    }

    function scanCssUrls(css, baseDir, label) {
        const clean = css.replace(/\/\*[\s\S]*?\*\//g, '');
        for (const m of clean.matchAll(/url\(\s*(?:"([^"]*)"|'([^']*)'|([^)'"\s]+))\s*\)/gi)) {
            const target = m[1] ?? m[2] ?? m[3] ?? '';
            if (!target.startsWith('#')) checkRef(target, baseDir, label, null);
        }
    }

    for (const rel of htmlFiles) {
        const baseDir = path.dirname(path.resolve(root, rel));
        const { elements, styles } = parsedHtml.get(rel);
        for (const { tag, attrs } of elements) {
            for (const attr of ['href', 'src']) {
                if (attrs.has(attr)) checkRef(attrs.get(attr), baseDir, `${rel} <${tag} ${attr}>`, rel);
            }
        }
        for (const css of styles) scanCssUrls(css, baseDir, `${rel} <style> url()`);
    }
    scanCssUrls(fs.readFileSync('styles.css', 'utf8'), root, 'styles.css url()');
    if (errs.length === 0) console.log(`Resolved ${resolved} local asset references.`);
});

// 2. CSS parse and contrast assertions
runStep('CSS parse and contrast checks', (errs) => {
    function parseCss(src, label) {
        const rules = [];
        let i = 0;

        function skipWs() {
            while (i < src.length) {
                if (/\s/.test(src[i])) i += 1;
                else if (src[i] === '/' && src[i + 1] === '*') {
                    const end = src.indexOf('*/', i + 2);
                    if (end === -1) throw new Error(`${label}: unclosed comment`);
                    i = end + 2;
                } else break;
            }
        }

        function scanString(text, pos) {
            const q = text[pos++];
            while (pos < text.length) {
                const c = text[pos];
                if (c === '\\') pos += 2;
                else if (c === '\n' || c === '\r') throw new Error(`${label}: unclosed string`);
                else if (c === q) return pos + 1;
                else pos += 1;
            }
            throw new Error(`${label}: unclosed string at EOF`);
        }

        function readBlock() {
            const start = i;
            let depth = 0;
            while (i < src.length) {
                const c = src[i];
                if (c === '/' && src[i + 1] === '*') {
                    const end = src.indexOf('*/', i + 2);
                    if (end === -1) throw new Error(`${label}: unclosed comment in block`);
                    i = end + 2;
                    continue;
                }
                if (c === '"' || c === "'") { i = scanString(src, i); continue; }
                if (c === '{') depth += 1;
                else if (c === '}') {
                    depth -= 1;
                    if (depth === 0) { i += 1; return src.slice(start + 1, i - 1); }
                }
                i += 1;
            }
            throw new Error(`${label}: unclosed '{'`);
        }

        function splitTopLevel(text, sep) {
            const out = [];
            let start = 0, paren = 0, bracket = 0;
            for (let p = 0; p < text.length; p += 1) {
                const c = text[p];
                if (c === '/' && text[p + 1] === '*') {
                    const end = text.indexOf('*/', p + 2);
                    if (end === -1) throw new Error(`${label}: unclosed comment`);
                    p = end + 1;
                    continue;
                }
                if (c === '"' || c === "'") { p = scanString(text, p) - 1; continue; }
                if (c === '(') paren += 1;
                else if (c === ')') { if (--paren < 0) throw new Error(`${label}: unmatched ')'`); }
                else if (c === '[') bracket += 1;
                else if (c === ']') { if (--bracket < 0) throw new Error(`${label}: unmatched ']'`); }
                else if (c === '{' || c === '}') throw new Error(`${label}: unexpected '${c}'`);
                else if (c === sep && paren === 0 && bracket === 0) {
                    out.push(text.slice(start, p));
                    start = p + 1;
                }
            }
            if (paren !== 0 || bracket !== 0) throw new Error(`${label}: unclosed '(' or '['`);
            out.push(text.slice(start));
            return out;
        }

        function parseDecls(body) {
            const decls = [];
            for (const raw of splitTopLevel(body, ';')) {
                const s = raw.replace(/\/\*[\s\S]*?\*\//g, '').trim();
                if (!s) continue;
                const colon = s.indexOf(':');
                if (colon === -1) throw new Error(`${label}: declaration missing colon: ${s}`);
                const prop = s.slice(0, colon).trim();
                const val = s.slice(colon + 1).trim();
                if (!/^(?:--[A-Za-z0-9_-]+|-?[a-zA-Z][a-zA-Z0-9-]*)$/.test(prop)) {
                    throw new Error(`${label}: invalid property name: ${prop}`);
                }
                if (!val) throw new Error(`${label}: empty value for ${prop}`);
                let paren = 0, inUrl = false;
                for (let vp = 0; vp < val.length; vp += 1) {
                    const c = val[vp];
                    if (c === '"' || c === "'") { vp = scanString(val, vp) - 1; continue; }
                    if (val.slice(vp, vp + 4).toLowerCase() === 'url(') { inUrl = true; paren += 1; vp += 3; continue; }
                    if (c === '(') paren += 1;
                    else if (c === ')') { paren -= 1; if (paren === 0) inUrl = false; }
                    else if (c === ':' && !inUrl) {
                        throw new Error(`${label}: unexpected colon in ${prop} value (missing semicolon?): ${val}`);
                    }
                }
                decls.push({ prop: prop.startsWith('--') ? prop : prop.toLowerCase(), value: val });
            }
            return decls;
        }

        while (true) {
            skipWs();
            if (i >= src.length) break;
            if (src[i] === '}') throw new Error(`${label}: unexpected '}'`);
            const isAt = src[i] === '@';
            const headerStart = i;
            let paren = 0, bracket = 0;
            while (i < src.length) {
                const c = src[i];
                if (c === '/' && src[i + 1] === '*') {
                    const end = src.indexOf('*/', i + 2);
                    if (end === -1) throw new Error(`${label}: unclosed comment`);
                    i = end + 2;
                    continue;
                }
                if (c === '"' || c === "'") { i = scanString(src, i); continue; }
                if (c === '(') paren += 1;
                else if (c === ')') { if (--paren < 0) throw new Error(`${label}: unmatched ')'`); }
                else if (c === '[') bracket += 1;
                else if (c === ']') { if (--bracket < 0) throw new Error(`${label}: unmatched ']'`); }
                else if (paren === 0 && bracket === 0) {
                    if (c === '{') break;
                    if (c === ';') {
                        if (isAt) break;
                        throw new Error(`${label}: stray ';' in selector`);
                    }
                    if (c === '}') throw new Error(`${label}: unexpected '}'`);
                }
                i += 1;
            }
            if (i >= src.length || paren !== 0 || bracket !== 0) {
                throw new Error(`${label}: unterminated rule`);
            }
            const header = src.slice(headerStart, i);
            if (isAt && src[i] === ';') { i += 1; continue; }
            const body = readBlock();
            if (isAt) {
                if (/^@(?:font-face|page|property)\b/i.test(header.trim())) {
                    parseDecls(body);
                } else {
                    for (const r of parseCss(body, `${label} (${header.trim()})`)) {
                        rules.push({ ...r, inMedia: true });
                    }
                }
            } else {
                const selectors = splitTopLevel(header, ',').map(
                    (s) => s.replace(/\/\*[\s\S]*?\*\//g, '').trim().replace(/\s+/g, ' '));
                if (selectors.length === 0 || selectors.some((s) => !s)) {
                    throw new Error(`${label}: empty selector`);
                }
                rules.push({ selectors, decls: parseDecls(body), inMedia: false });
            }
        }
        return rules;
    }

    const cssSrc = fs.readFileSync('styles.css', 'utf8');
    const rules = parseCss(cssSrc, 'styles.css');
    const styleDefinedVars = new Set();
    const rootVars = new Map();
    for (const r of rules) {
        for (const d of r.decls) {
            if (!d.prop.startsWith('--')) continue;
            styleDefinedVars.add(d.prop);
            if (!r.inMedia && r.selectors.includes(':root')) rootVars.set(d.prop, d.value);
        }
    }
    const cssChunks = [['styles.css', cssSrc, styleDefinedVars]];
    for (const rel of htmlFiles) {
        const fileVars = new Set(styleDefinedVars);
        const chunks = [];
        for (const css of parsedHtml.get(rel).styles) {
            for (const r of parseCss(css, `${rel} <style>`)) {
                for (const d of r.decls) if (d.prop.startsWith('--')) fileVars.add(d.prop);
            }
            chunks.push(css);
        }
        for (const css of chunks) cssChunks.push([`${rel} <style>`, css, fileVars]);
    }
    for (const [label, chunk, allowedVars] of cssChunks) {
        const clean = chunk.replace(/\/\*[\s\S]*?\*\//g, '');
        for (const m of clean.matchAll(/var\(\s*(--[A-Za-z0-9_-]+)\s*([,)])/g)) {
            if (m[2] === ')' && !allowedVars.has(m[1])) errs.push(`${label}: undefined custom property ${m[1]}`);
        }
    }

    function resolveVar(val, seen = new Set()) {
        const clean = val.replace(/\s*!important\s*$/i, '').trim();
        const m = /^var\(\s*(--[A-Za-z0-9_-]+)\s*(?:,\s*(.+))?\)$/.exec(clean);
        if (!m) return clean;
        if (seen.has(m[1])) throw new Error(`Circular custom property: ${m[1]}`);
        const next = rootVars.get(m[1]) ?? m[2];
        if (!next) throw new Error(`Unresolved custom property: ${m[1]}`);
        seen.add(m[1]);
        return resolveVar(next, seen);
    }

    function parseNum(s, max) {
        const m = /^(\d+(?:\.\d+)?|\.\d+)(%)?$/.exec(s.trim());
        if (!m) return NaN;
        const n = Number(m[1]);
        return m[2] ? (n / 100) * max : n;
    }

    function parseColor(raw) {
        const val = resolveVar(raw).toLowerCase();
        let m = /^#([0-9a-f]{3}|[0-9a-f]{4}|[0-9a-f]{6}|[0-9a-f]{8})$/.exec(val);
        if (m) {
            const h = m[1];
            const pair = (k) => h.length <= 4 ? parseInt(h[k] + h[k], 16) : parseInt(h.slice(k * 2, k * 2 + 2), 16);
            return { r: pair(0), g: pair(1), b: pair(2), a: (h.length === 4 || h.length === 8) ? pair(3) / 255 : 1 };
        }
        m = /^rgba?\(\s*([^)]+)\s*\)$/.exec(val);
        if (m) {
            const inner = m[1].trim();
            let parts, alphaStr = null;
            if (inner.includes(',')) {
                parts = inner.split(',').map((s) => s.trim());
                if (parts.length === 4) alphaStr = parts.pop();
            } else {
                const slash = inner.split('/');
                if (slash.length > 2) throw new Error(`Invalid color: ${raw}`);
                parts = slash[0].trim().split(/\s+/);
                if (slash.length === 2) alphaStr = slash[1].trim();
            }
            if (parts.length !== 3) throw new Error(`Invalid color: ${raw}`);
            const ch = parts.map((p) => parseNum(p, 255));
            const a = alphaStr == null ? 1 : parseNum(alphaStr, 1);
            if (ch.some((c) => !Number.isFinite(c) || c < 0 || c > 255) || !Number.isFinite(a) || a < 0 || a > 1) {
                throw new Error(`Out-of-range color: ${raw}`);
            }
            return { r: ch[0], g: ch[1], b: ch[2], a };
        }
        throw new Error(`Unsupported color syntax: ${raw}`);
    }

    function compositeRounded(fg, opacity, bg) {
        const a = fg.a * opacity;
        return {
            r: Math.round(a * fg.r + (1 - a) * bg.r),
            g: Math.round(a * fg.g + (1 - a) * bg.g),
            b: Math.round(a * fg.b + (1 - a) * bg.b),
        };
    }

    function contrastRatio(c1, c2) {
        const lum = (rgb) => {
            const lin = (c) => (c / 255 <= 0.04045 ? c / 255 / 12.92 : Math.pow((c / 255 + 0.055) / 1.055, 2.4));
            return 0.2126 * lin(rgb.r) + 0.7152 * lin(rgb.g) + 0.0722 * lin(rgb.b);
        };
        const l1 = lum(c1), l2 = lum(c2);
        return (Math.max(l1, l2) + 0.05) / (Math.min(l1, l2) + 0.05);
    }

    function baseProps(sels) {
        const map = new Map();
        for (const r of rules) {
            if (!r.inMedia && r.selectors.some((s) => sels.includes(s))) {
                for (const d of r.decls) map.set(d.prop, d.value);
            }
        }
        return map;
    }

    const bodyProps = baseProps(['html', 'body']);
    const bgRaw = bodyProps.get('background-color') ?? bodyProps.get('background');
    if (!bgRaw) throw new Error('Missing page background on html/body');
    const bg = parseColor(bgRaw);
    if (bg.a !== 1) throw new Error('Page background must be opaque');

    function assertContrast(sel, requireOpacity) {
        const p = baseProps([sel]);
        if (!p.has('color')) { errs.push(`Missing color on ${sel}`); return null; }
        if (requireOpacity && !p.has('opacity')) {
            errs.push(`Missing explicit opacity on ${sel}`);
            return null;
        }
        const op = p.has('opacity') ? parseNum(resolveVar(p.get('opacity')), 1) : 1;
        if (!Number.isFinite(op) || op < 0 || op > 1) { errs.push(`Invalid opacity on ${sel}`); return null; }
        const ratio = contrastRatio(compositeRounded(parseColor(p.get('color')), op, bg), bg);
        if (ratio < 5.0) errs.push(`${sel} contrast ${ratio.toFixed(2)}:1 is below 5.0:1`);
        return ratio;
    }

    const phRatio = assertContrast('.gate-form input::placeholder', true);
    const ftRatio = assertContrast('footer a', false);
    for (const sel of ['.copy a', '.copy a:visited', '.copy a:active']) assertContrast(sel, false);

    if (errs.length === 0) {
        console.log(`Parsed ${rules.length} CSS rules; placeholder=${phRatio.toFixed(2)}:1, footer a=${ftRatio.toFixed(2)}:1 (>= 5.0:1).`);
    }
});

// 3. Metadata, CSP, live regions, and CNAME agreement
runStep('Metadata, CSP, and CNAME agreement', (errs) => {
    const rawCname = fs.readFileSync('CNAME', 'utf8');
    if (rawCname.includes('\r') || rawCname.trim().includes('\n')) {
        errs.push('CNAME must be a single LF-terminated hostname');
    }
    const domain = rawCname.trim();
    const origin = `https://${domain}`;

    const meta = (els, attr, key) => {
        const el = els.find((e) => e.tag === 'meta' && (e.attrs.get(attr) || '').toLowerCase() === key.toLowerCase());
        return el ? (el.attrs.get('content') ?? '') : null;
    };
    const linkRel = (els, rel) => els.find(
        (e) => e.tag === 'link' && (e.attrs.get('rel') || '').toLowerCase().split(/\s+/).includes(rel));
    const checkImg = (url, label) => {
        if (!url || !url.startsWith(`${origin}/`)) {
            errs.push(`${label} must start with ${origin}/ (got ${url || '<missing>'})`);
            return;
        }
        const relPath = url.slice(origin.length + 1).split(/[?#]/)[0];
        const abs = path.resolve(root, relPath);
        if (!existsExactCase(abs) || !fs.statSync(abs).isFile()) {
            errs.push(`${label} points to missing file ${relPath}`);
        }
    };

    const idx = parsedHtml.get('index.html');
    const idxEls = idx.elements;
    if (linkRel(idxEls, 'canonical')?.attrs.get('href') !== `${origin}/`) {
        errs.push(`index.html canonical must equal ${origin}/`);
    }
    if (!linkRel(idxEls, 'icon')) errs.push('index.html missing rel="icon"');
    if (!linkRel(idxEls, 'apple-touch-icon')) errs.push('index.html missing rel="apple-touch-icon"');
    if (!(meta(idxEls, 'name', 'description') || '').trim()) errs.push('index.html missing meta description');
    if (meta(idxEls, 'name', 'referrer') !== 'strict-origin-when-cross-origin') {
        errs.push('index.html missing referrer=strict-origin-when-cross-origin');
    }

    const csp = meta(idxEls, 'http-equiv', 'Content-Security-Policy');
    if (!csp) {
        errs.push('index.html missing Content-Security-Policy');
    } else {
        const dirs = new Map();
        for (const part of csp.split(';').map((p) => p.trim()).filter(Boolean)) {
            const [rawKey, ...rawVals] = part.split(/\s+/);
            const k = rawKey.toLowerCase();
            if (dirs.has(k)) {
                errs.push(`index.html CSP has duplicate directive ${k}`);
                continue;
            }
            dirs.set(k, rawVals.map((v) => v.toLowerCase()));
        }
        const expected = {
            'default-src': ["'self'"],
            'style-src': ["'self'", 'https://fonts.googleapis.com'],
            'font-src': ['https://fonts.gstatic.com'],
            'img-src': ["'self'", 'data:'],
            'script-src': ["'self'"],
            'connect-src': ['https://formspree.io'],
            'form-action': ['https://formspree.io'],
            'base-uri': ["'none'"],
            'object-src': ["'none'"],
        };
        for (const k of dirs.keys()) {
            if (!(k in expected)) errs.push(`index.html CSP has unexpected directive ${k}`);
        }
        for (const [k, toks] of Object.entries(expected)) {
            if (!dirs.has(k)) {
                errs.push(`index.html CSP missing directive ${k}`);
                continue;
            }
            const gotSet = new Set(dirs.get(k));
            const expSet = new Set(toks);
            for (const t of expSet) if (!gotSet.has(t)) errs.push(`index.html CSP ${k} missing ${t}`);
            for (const t of gotSet) if (!expSet.has(t)) errs.push(`index.html CSP ${k} has unexpected token ${t}`);
        }
    }

    if (meta(idxEls, 'property', 'og:type') !== 'website') errs.push('index.html og:type must be website');
    if (meta(idxEls, 'property', 'og:url') !== `${origin}/`) errs.push(`index.html og:url must be ${origin}/`);
    for (const k of ['og:title', 'og:description', 'og:image:alt']) {
        if (!(meta(idxEls, 'property', k) || '').trim()) errs.push(`index.html missing ${k}`);
    }
    checkImg(meta(idxEls, 'property', 'og:image'), 'index.html og:image');
    if (meta(idxEls, 'name', 'twitter:card') !== 'summary_large_image') errs.push('index.html twitter:card mismatch');
    for (const k of ['twitter:title', 'twitter:description', 'twitter:image:alt']) {
        if (!(meta(idxEls, 'name', k) || '').trim()) errs.push(`index.html missing ${k}`);
    }
    checkImg(meta(idxEls, 'name', 'twitter:image'), 'index.html twitter:image');

    const codeForm = idxEls.find((e) => e.tag === 'form' && e.attrs.get('id') === 'code-form');
    if (!codeForm) errs.push('index.html missing #code-form');
    else {
        if ((codeForm.attrs.get('method') || '').toLowerCase() !== 'post') errs.push('#code-form must use method="post"');
        if (codeForm.attrs.has('action')) errs.push('#code-form must not set action');
    }
    for (const [id, role] of [['code-error', 'alert'], ['interest-error', 'alert'], ['interest-thanks', 'status']]) {
        const el = idxEls.find((e) => e.attrs.get('id') === id);
        if (!el) { errs.push(`index.html missing #${id}`); continue; }
        if (el.attrs.get('role') !== role) errs.push(`#${id} must have role="${role}"`);
        if (el.attrs.get('tabindex') !== '-1') errs.push(`#${id} must have tabindex="-1"`);
        const m = new RegExp(`<\\/${el.tag}\\s*>`, 'i').exec(idx.html.slice(el.endOfOpen));
        if (!m || idx.html.slice(el.endOfOpen, el.endOfOpen + m.index) !== '') {
            errs.push(`#${id} must be rendered empty`);
        }
    }

    const rosieEls = parsedHtml.get('rosie-demo/index.html').elements;
    const robotsMeta = (meta(rosieEls, 'name', 'robots') || '').toLowerCase();
    if (!robotsMeta.includes('noindex') || !robotsMeta.includes('nofollow')) {
        errs.push('rosie-demo/index.html must stay noindex, nofollow');
    }
    if (meta(rosieEls, 'name', 'referrer') !== 'strict-origin-when-cross-origin') {
        errs.push('rosie-demo/index.html missing referrer=strict-origin-when-cross-origin');
    }
    if (!linkRel(rosieEls, 'icon')) errs.push('rosie-demo/index.html missing rel="icon"');
    if (!linkRel(rosieEls, 'apple-touch-icon')) errs.push('rosie-demo/index.html missing rel="apple-touch-icon"');
    if (meta(rosieEls, 'property', 'og:type') !== 'website') errs.push('rosie-demo/index.html og:type must be website');
    if (meta(rosieEls, 'property', 'og:url') !== `${origin}/rosie-demo/`) {
        errs.push(`rosie-demo/index.html og:url must be ${origin}/rosie-demo/`);
    }
    for (const k of ['og:title', 'og:description', 'og:image:alt']) {
        if (!(meta(rosieEls, 'property', k) || '').trim()) errs.push(`rosie-demo/index.html missing ${k}`);
    }
    checkImg(meta(rosieEls, 'property', 'og:image'), 'rosie-demo/index.html og:image');
    if (meta(rosieEls, 'name', 'twitter:card') !== 'summary_large_image') errs.push('rosie-demo/index.html twitter:card mismatch');
    for (const k of ['twitter:title', 'twitter:description', 'twitter:image:alt']) {
        if (!(meta(rosieEls, 'name', k) || '').trim()) errs.push(`rosie-demo/index.html missing ${k}`);
    }
    checkImg(meta(rosieEls, 'name', 'twitter:image'), 'rosie-demo/index.html twitter:image');

    const robotsLines = fs.readFileSync('robots.txt', 'utf8').split(/\r?\n/).map((l) => l.trim());
    if (!robotsLines.includes(`Sitemap: ${origin}/sitemap.xml`)) {
        errs.push(`robots.txt missing Sitemap: ${origin}/sitemap.xml`);
    }

    const sitemap = fs.readFileSync('sitemap.xml', 'utf8').replace(/<!--[\s\S]*?-->/g, '');
    const locs = [...sitemap.matchAll(/<loc>\s*([^<\s]+)\s*<\/loc>/gi)].map((m) => m[1]);
    if (locs.length === 0 || !locs.includes(`${origin}/`)) errs.push(`sitemap.xml missing <loc>${origin}/</loc>`);
    for (const loc of locs) {
        if (!loc.startsWith(`${origin}/`)) errs.push(`sitemap.xml <loc> disagrees with CNAME: ${loc}`);
        if (loc.includes('rosie-demo')) errs.push(`sitemap.xml must not include rosie-demo: ${loc}`);
    }

    if (errs.length === 0) console.log(`Metadata, CSP, robots.txt, and sitemap.xml agree with CNAME (${domain}).`);
});

// 4. Gate harness (tools/encrypt-gate.mjs + gate.js)
await runAsyncStep('Gate harness (gate.js and encrypt-gate.mjs)', async () => {
    const realGateSrc = fs.readFileSync('gate.js', 'utf8');
    const encryptToolSrc = fs.readFileSync('tools/encrypt-gate.mjs', 'utf8');
    const syntheticCode = 'synthetic-gate-check-code';
    const syntheticUrl = 'https://example.com/synthetic-gate-target';

    // Validate real gate.js constants and PBKDF2_ITERATIONS parity without knowing the real code
    const gateIter = /^const PBKDF2_ITERATIONS = (\d+);$/m.exec(realGateSrc)?.[1];
    const toolIter = /^const PBKDF2_ITERATIONS = (\d+);$/m.exec(encryptToolSrc)?.[1];
    assert.ok(gateIter && gateIter === toolIter, 'gate.js and tools/encrypt-gate.mjs PBKDF2_ITERATIONS must match');
    const realVerify = spawnSync(process.execPath, ['tools/encrypt-gate.mjs', '--verify', 'definitely-wrong-code'], { encoding: 'utf8' });
    assert.notEqual(realVerify.status, 0, 'real gate.js must fail decryption with a wrong code');
    assert.match(realVerify.stderr, /did not decrypt/, `real gate.js constants failed structural validation: ${realVerify.stderr}`);

    for (const badCode of ['   ', 'UpperCase', ' padded']) {
        const res = spawnSync(process.execPath, ['tools/encrypt-gate.mjs', badCode, syntheticUrl], { encoding: 'utf8' });
        assert.notEqual(res.status, 0, `code ${JSON.stringify(badCode)} must be rejected`);
    }
    const badFileFlag = spawnSync(process.execPath, ['tools/encrypt-gate.mjs', '--file', 'gate.js', syntheticCode, syntheticUrl], { encoding: 'utf8' });
    assert.notEqual(badFileFlag.status, 0, '--file without --verify must be rejected');
    const badDashArg = spawnSync(process.execPath, ['tools/encrypt-gate.mjs', '--secret-dash-code', syntheticUrl], { encoding: 'utf8' });
    assert.notEqual(badDashArg.status, 0, 'unknown dash option must fail');
    assert.ok(!badDashArg.stderr.includes('secret-dash-code'), 'unknown option error must not echo secret-looking args');

    const badUrls = [
        'http://example.com/a',
        'javascript:alert(1)',
        'https://user:pass@example.com/a',
        'https://example.com/a b',
        'https://example.com\\a',
    ];
    for (const badUrl of badUrls) {
        const r = spawnSync(process.execPath, ['tools/encrypt-gate.mjs', syntheticCode, badUrl], { encoding: 'utf8' });
        assert.notEqual(r.status, 0, `encrypt must reject URL ${JSON.stringify(badUrl)}`);
    }

    const encRes = spawnSync(process.execPath, ['tools/encrypt-gate.mjs', syntheticCode, syntheticUrl], { encoding: 'utf8' });
    assert.equal(encRes.status, 0, `encrypt-gate.mjs failed: ${encRes.stderr}`);
    assert.match(encRes.stderr, /process list/i, 'must warn about process list visibility');

    const saltM = /^const SALT = '([^']+)';$/m.exec(encRes.stdout);
    const ivM = /^const IV = '([^']+)';$/m.exec(encRes.stdout);
    const ctM = /^const CIPHERTEXT = '([^']+)';$/m.exec(encRes.stdout);
    assert.ok(saltM && ivM && ctM, 'encrypt-gate.mjs must output SALT, IV, CIPHERTEXT');

    let replaced = 0;
    const syntheticGateSrc = realGateSrc
        .replace(/^const SALT = '[^']+';$/m, () => { replaced += 1; return saltM[0]; })
        .replace(/^const IV = '[^']+';$/m, () => { replaced += 1; return ivM[0]; })
        .replace(/^const CIPHERTEXT = '[^']+';$/m, () => { replaced += 1; return ctM[0]; });
    assert.equal(replaced, 3, 'failed to replace SALT, IV, CIPHERTEXT');

    const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'ambientguidance-gate-'));
    try {
        const tmpGate = path.join(tmpDir, 'gate.js');
        fs.writeFileSync(tmpGate, syntheticGateSrc, 'utf8');
        const okV1 = spawnSync(process.execPath, ['tools/encrypt-gate.mjs', '--verify', '--file', tmpGate, syntheticCode], { encoding: 'utf8' });
        assert.equal(okV1.status, 0, `--verify (1-arg) failed: ${okV1.stderr}`);
        assert.ok(!okV1.stdout.includes(syntheticUrl) && !okV1.stderr.includes(syntheticUrl), '--verify (1-arg) must not print URL');
        const okV = spawnSync(process.execPath, ['tools/encrypt-gate.mjs', '--verify', '--file', tmpGate, syntheticCode, syntheticUrl], { encoding: 'utf8' });
        assert.equal(okV.status, 0, `--verify failed: ${okV.stderr}`);
        assert.ok(!okV.stdout.includes(syntheticUrl) && !okV.stderr.includes(syntheticUrl), '--verify must not print URL');
        assert.ok(!okV.stdout.includes(syntheticCode) && !okV.stderr.includes(syntheticCode), '--verify must not print code');
        assert.notEqual(spawnSync(process.execPath, ['tools/encrypt-gate.mjs', '--verify', '--file', tmpGate, 'wrong-code'], { encoding: 'utf8' }).status, 0);
        assert.notEqual(spawnSync(process.execPath, ['tools/encrypt-gate.mjs', '--verify', '--file', tmpGate, syntheticCode, 'https://example.com/other'], { encoding: 'utf8' }).status, 0);
        for (const badUrl of badUrls) {
            const r = spawnSync(process.execPath, ['tools/encrypt-gate.mjs', '--verify', '--file', tmpGate, syntheticCode, badUrl], { encoding: 'utf8' });
            assert.notEqual(r.status, 0, `--verify must reject expected URL ${JSON.stringify(badUrl)}`);
        }

        // Support -- end-of-options for leading-dash access codes
        const dashCode = '-dash-code';
        const dashEnc = spawnSync(process.execPath, ['tools/encrypt-gate.mjs', '--', dashCode, syntheticUrl], { encoding: 'utf8' });
        assert.equal(dashEnc.status, 0, `-- encrypt failed: ${dashEnc.stderr}`);
        const dashGate = path.join(tmpDir, 'dash-gate.js');
        fs.writeFileSync(dashGate, realGateSrc
            .replace(/^const SALT = '[^']+';$/m, /^const SALT = '[^']+';$/m.exec(dashEnc.stdout)[0])
            .replace(/^const IV = '[^']+';$/m, /^const IV = '[^']+';$/m.exec(dashEnc.stdout)[0])
            .replace(/^const CIPHERTEXT = '[^']+';$/m, /^const CIPHERTEXT = '[^']+';$/m.exec(dashEnc.stdout)[0]), 'utf8');
        const dashVer = spawnSync(process.execPath, ['tools/encrypt-gate.mjs', '--verify', '--file', dashGate, '--', dashCode, syntheticUrl], { encoding: 'utf8' });
        assert.equal(dashVer.status, 0, `-- verify failed: ${dashVer.stderr}`);

        // readGateConstants failure-path fixtures
        const badFixtures = [
            ['bad-b64.js', syntheticGateSrc.replace(/^const SALT = '[^']+';$/m, "const SALT = 'not!valid!b64!';")],
            ['bad-salt-len.js', syntheticGateSrc.replace(/^const SALT = '[^']+';$/m, "const SALT = 'AAAA';")],
            ['bad-iv-len.js', syntheticGateSrc.replace(/^const IV = '[^']+';$/m, "const IV = 'AAAA';")],
            ['bad-ct-len.js', syntheticGateSrc.replace(/^const CIPHERTEXT = '[^']+';$/m, "const CIPHERTEXT = 'AAAA';")],
            ['bad-iter.js', syntheticGateSrc.replace(/^const PBKDF2_ITERATIONS = \d+;$/m, 'const PBKDF2_ITERATIONS = 1000;')],
            ['missing-salt.js', syntheticGateSrc.replace(/^const SALT = '[^']+';$/m, '')],
        ];
        for (const [name, content] of badFixtures) {
            const p = path.join(tmpDir, name);
            fs.writeFileSync(p, content, 'utf8');
            const r = spawnSync(process.execPath, ['tools/encrypt-gate.mjs', '--verify', '--file', p, syntheticCode], { encoding: 'utf8' });
            assert.notEqual(r.status, 0, `readGateConstants must reject fixture ${name}`);
            assert.doesNotMatch(r.stderr, /did not decrypt/, `fixture ${name} must fail validation before decrypt`);
        }
    } finally {
        fs.rmSync(tmpDir, { recursive: true, force: true });
    }

    function runGate(source, { storageMode = 'memory', initialStorage = {} } = {}) {
        const store = new Map(Object.entries(initialStorage));
        const doc = { body: { tagName: 'BODY' }, activeElement: null };
        doc.activeElement = doc.body;
        const makeEl = (id, extra = {}) => {
            const listeners = new Map();
            const attrs = new Map();
            const el = {
                id, hidden: false, textContent: '', focused: 0, selected: 0, listeners,
                addEventListener(t, fn) { listeners.set(t, [...(listeners.get(t) || []), fn]); },
                setAttribute(k, v) { attrs.set(k, String(v)); },
                removeAttribute(k) { attrs.delete(k); },
                getAttribute(k) { return attrs.has(k) ? attrs.get(k) : null; },
                focus() { el.focused += 1; doc.activeElement = el; },
                select() { el.selected += 1; },
                async dispatch(t) {
                    const ev = { defaultPrevented: false, preventDefault() { this.defaultPrevented = true; } };
                    for (const fn of listeners.get(t) || []) await fn(ev);
                    return ev;
                },
                ...extra,
            };
            return el;
        };
        const codeInput = makeEl('code', { value: '' });
        const emailInput = makeEl('email', { value: '', readOnly: false });
        const interestButton = makeEl('interest-btn', { disabled: false });
        const codeForm = makeEl('code-form', { elements: { code: codeInput }, contains: (n) => n === codeForm || n === codeInput });
        const interestForm = makeEl('interest-form', {
            action: 'https://formspree.io/f/stub', elements: { email: emailInput },
            querySelector: (s) => (s === 'button' ? interestButton : null), submit() {},
        });
        const els = new Map([
            ['cta-link', makeEl('cta-link', { href: '#' })],
            ['gate-locked', makeEl('gate-locked', { hidden: false })],
            ['gate-unlocked', makeEl('gate-unlocked', { hidden: true })],
            ['code-form', codeForm], ['code-error', makeEl('code-error')],
            ['interest-form', interestForm], ['interest-error', makeEl('interest-error')], ['interest-thanks', makeEl('interest-thanks')],
        ]);
        doc.getElementById = (id) => els.get(id) ?? null;
        const sandbox = {
            document: doc, crypto: globalThis.crypto, TextEncoder, TextDecoder, Uint8Array,
            URL, atob, WeakMap, Error, AbortSignal, FormData: class {}, fetch: async () => ({ ok: true }),
        };
        if (storageMode === 'denied') {
            Object.defineProperty(sandbox, 'sessionStorage', { get() { throw new Error('SecurityError'); } });
        } else {
            sandbox.sessionStorage = {
                getItem: (k) => (store.has(k) ? store.get(k) : null),
                setItem: (k, v) => { store.set(k, String(v)); },
                removeItem: (k) => { store.delete(k); },
            };
        }
        vm.runInNewContext(source, sandbox, { filename: 'gate.js' });
        return { els, codeInput, codeForm, interestForm, store };
    }

    // Wrong code and whitespace-only code against real gate.js
    const wrong = runGate(realGateSrc);
    wrong.codeInput.value = 'definitely-wrong-code';
    await wrong.codeForm.dispatch('submit');
    assert.equal(wrong.els.get('gate-locked').hidden, false);
    assert.equal(wrong.els.get('gate-unlocked').hidden, true);
    assert.equal(wrong.els.get('cta-link').href, '#');
    assert.ok(wrong.els.get('code-error').textContent.length > 0);
    assert.equal(wrong.codeInput.getAttribute('aria-invalid'), 'true');
    assert.equal(wrong.codeInput.getAttribute('aria-describedby'), 'code-error');
    assert.ok(wrong.codeInput.focused > 0 && wrong.codeInput.selected > 0);

    await wrong.codeInput.dispatch('input');
    assert.equal(wrong.els.get('code-error').textContent, '');
    wrong.codeInput.value = '   ';
    await wrong.codeForm.dispatch('submit');
    assert.ok(wrong.els.get('code-error').textContent.length > 0);

    // Right code unlocks (trimmed + case-insensitive)
    const right = runGate(syntheticGateSrc);
    right.codeInput.value = `  ${syntheticCode.toUpperCase()}  `;
    await right.codeForm.dispatch('submit');
    assert.equal(right.els.get('gate-locked').hidden, true);
    assert.equal(right.els.get('gate-unlocked').hidden, false);
    assert.equal(right.els.get('cta-link').href, syntheticUrl);
    assert.equal(right.els.get('cta-link').focused, 1);
    assert.equal(right.els.get('code-error').textContent, '');
    assert.equal(right.store.get('gfm-url'), syntheticUrl);

    // Denied storage still loads interest form and unlocks silently
    const denied = runGate(syntheticGateSrc, { storageMode: 'denied' });
    assert.equal((denied.interestForm.listeners.get('submit') || []).length, 1);
    denied.codeInput.value = syntheticCode;
    await denied.codeForm.dispatch('submit');
    assert.equal(denied.els.get('gate-locked').hidden, true);
    assert.equal(denied.els.get('gate-unlocked').hidden, false);
    assert.equal(denied.els.get('cta-link').href, syntheticUrl);
    assert.equal(denied.els.get('code-error').textContent, '');

    // Tampered cached value is evicted; valid cached value unlocks without stealing focus
    const tampered = runGate(syntheticGateSrc, { initialStorage: { 'gfm-url': 'javascript:alert(1)' } });
    assert.equal(tampered.els.get('gate-locked').hidden, false);
    assert.equal(tampered.store.has('gfm-url'), false);

    const cached = runGate(syntheticGateSrc, { initialStorage: { 'gfm-url': syntheticUrl } });
    assert.equal(cached.els.get('gate-locked').hidden, true);
    assert.equal(cached.els.get('cta-link').href, syntheticUrl);
    assert.equal(cached.els.get('cta-link').focused, 0);

    console.log('Gate harness passed (encrypt-gate.mjs round-trip + 5 gate.js scenarios).');
});

process.exit(anyFail ? 1 : 0);
NODE

step "No plaintext TestFlight link (working tree and full history)"
needle="testflight.apple"".com"

rc=0
wt_hits="$(git grep -F -I -i -l --untracked -e "$needle" -- .)" || rc=$?
if [ "$rc" -eq 0 ]; then
    printf '%s\n' "$wt_hits"
    bad "plaintext TestFlight host found in working tree"
elif [ "$rc" -gt 1 ]; then
    bad "working-tree TestFlight scan could not run (git grep exit $rc)"
fi

if [ "$(git rev-parse --is-shallow-repository)" = "true" ]; then
    bad "shallow repository; full history is required for the TestFlight scan (fetch-depth: 0)"
else
    # Retired historical commits (owner decision A: retire link, keep history).
    allow_history=(
        "c0f39cfc0427882cc332ddc39b903b5b2dc3fb73:index.html"
        "8a4eef0be5901b7faf1a0849fdcf2f3bed0166f1:index.html"
    )
    rev_rc=0
    rev_list_out="$(git rev-list --all HEAD)" || rev_rc=$?
    if [ "$rev_rc" -ne 0 ] || [ -z "$rev_list_out" ]; then
        bad "history TestFlight scan could not list commits (git rev-list exit $rev_rc)"
    else
        all_commits=()
        while IFS= read -r c; do
            [ -n "$c" ] && all_commits+=("$c")
        done <<< "$rev_list_out"
        allowed_hits=0
        unexpected_hits=0
        hist_scan_err=0
        idx=0
        batch_size=200
        while [ "$idx" -lt "${#all_commits[@]}" ]; do
            batch=("${all_commits[@]:$idx:$batch_size}")
            idx=$((idx + batch_size))
            hrc=0
            hist_hits="$(git grep -F -I -i -l -e "$needle" "${batch[@]}" --)" || hrc=$?
            if [ "$hrc" -gt 1 ]; then
                bad "history TestFlight scan could not run (git grep exit $hrc)"
                hist_scan_err=1
                break
            fi
            if [ "$hrc" -eq 0 ]; then
                while IFS= read -r hit; do
                    [ -z "$hit" ] && continue
                    is_allowed=0
                    for ok_entry in "${allow_history[@]}"; do
                        if [ "$hit" = "$ok_entry" ]; then
                            is_allowed=1
                            break
                        fi
                    done
                    if [ "$is_allowed" -eq 1 ]; then
                        echo "allowlisted: $hit"
                        allowed_hits=$((allowed_hits + 1))
                    else
                        echo "UNEXPECTED: $hit"
                        unexpected_hits=$((unexpected_hits + 1))
                    fi
                done <<< "$hist_hits"
            fi
        done
        if [ "$hist_scan_err" -eq 0 ]; then
            if [ "$unexpected_hits" -gt 0 ]; then
                bad "unexpected TestFlight host in git history ($unexpected_hits hit(s))"
            else
                echo "Scanned ${#all_commits[@]} commits ($allowed_hits allowlisted historical hit(s), 0 unexpected)."
            fi
        fi
    fi
fi

[ "$fail" -eq 0 ] && echo && echo "site checks passed"
exit "$fail"
