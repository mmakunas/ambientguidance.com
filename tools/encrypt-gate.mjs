#!/usr/bin/env node
// Rotate or verify the TestFlight gate constants in gate.js:
//   node tools/encrypt-gate.mjs <access-code> <url>
//   node tools/encrypt-gate.mjs --verify [--file <path>] <access-code> [expected-url]
// Paste the generated SALT/IV/CIPHERTEXT constants into gate.js, then run --verify.

import { readFileSync } from 'node:fs';
import { createHash, timingSafeEqual } from 'node:crypto';
import { resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const PBKDF2_ITERATIONS = 310000;
const DEFAULT_GATE_PATH = fileURLToPath(new URL('../gate.js', import.meta.url));
const ARG_WARNING =
    'Warning: command-line arguments are visible in the local process list and shell history.';

function usage() {
    console.error('Usage:');
    console.error('  node tools/encrypt-gate.mjs [--] <access-code> <url>');
    console.error('  node tools/encrypt-gate.mjs --verify [--file <path>] [--] <access-code> [expected-url]');
}

function validateCode(code) {
    if (typeof code !== 'string' || code.trim().length === 0) {
        console.error('Error: access code must not be empty or whitespace-only.');
        process.exit(1);
    }
    if (code !== code.trim().toLowerCase()) {
        console.error(
            'Error: access code must already be trimmed and lowercase (trim().toLowerCase()-stable).');
        process.exit(1);
    }
}

function parseHttpsUrl(value) {
    if (
        typeof value !== 'string' ||
        /[\u0000-\u0020\u007f\s\\]/.test(value) ||
        !/^https:\/\/[^/?#@\\]+(?:[/?#]|$)/.test(value)
    ) {
        return null;
    }
    try {
        const parsed = new URL(value);
        if (parsed.protocol !== 'https:' || parsed.username || parsed.password || !parsed.hostname) {
            return null;
        }
        return parsed.href;
    } catch {
        return null;
    }
}

function decodeStrictBase64(b64, label) {
    if (typeof b64 !== 'string' || b64.length === 0 || b64.length % 4 !== 0 || !/^[A-Za-z0-9+/]+={0,2}$/.test(b64)) {
        throw new Error(`Invalid Base64 value for ${label}.`);
    }
    return new Uint8Array(Buffer.from(b64, 'base64'));
}

async function deriveAesKey(code, salt, iterations, usages) {
    const enc = new TextEncoder();
    const keyMaterial = await crypto.subtle.importKey(
        'raw', enc.encode(code), 'PBKDF2', false, ['deriveKey']);
    return crypto.subtle.deriveKey(
        { name: 'PBKDF2', salt, iterations, hash: 'SHA-256' },
        keyMaterial, { name: 'AES-GCM', length: 256 }, false, usages);
}

function extractSingleMatch(source, pattern, name) {
    const matches = [...source.matchAll(pattern)];
    if (matches.length !== 1) {
        throw new Error(`Expected exactly one ${name} declaration (found ${matches.length}).`);
    }
    return matches[0][1];
}

function readGateConstants(filePath) {
    const source = readFileSync(filePath, 'utf8');
    const saltB64 = extractSingleMatch(source, /^const\s+SALT\s*=\s*['"]([^'"]+)['"]\s*;/gm, 'SALT');
    const ivB64 = extractSingleMatch(source, /^const\s+IV\s*=\s*['"]([^'"]+)['"]\s*;/gm, 'IV');
    const ctB64 = extractSingleMatch(source, /^const\s+CIPHERTEXT\s*=\s*['"]([^'"]+)['"]\s*;/gm, 'CIPHERTEXT');
    const iterRaw = extractSingleMatch(source, /^const\s+PBKDF2_ITERATIONS\s*=\s*(\d+)\s*;/gm, 'PBKDF2_ITERATIONS');

    const salt = decodeStrictBase64(saltB64, 'SALT');
    const iv = decodeStrictBase64(ivB64, 'IV');
    const ciphertext = decodeStrictBase64(ctB64, 'CIPHERTEXT');
    const iterations = Number.parseInt(iterRaw, 10);

    if (salt.length !== 16) throw new Error(`Expected 16-byte SALT (got ${salt.length}).`);
    if (iv.length !== 12) throw new Error(`Expected 12-byte IV (got ${iv.length}).`);
    if (ciphertext.length < 17) throw new Error(`Expected CIPHERTEXT of at least 17 bytes (got ${ciphertext.length}).`);
    if (!Number.isSafeInteger(iterations) || iterations < 100000) {
        throw new Error(`Invalid PBKDF2_ITERATIONS value: ${iterRaw}.`);
    }
    return { salt, iv, ciphertext, iterations };
}

function equalSecretStrings(a, b) {
    const da = createHash('sha256').update(a, 'utf8').digest();
    const db = createHash('sha256').update(b, 'utf8').digest();
    return timingSafeEqual(da, db);
}

const rawArgs = process.argv.slice(2);
let verifyMode = false;
let fileExplicit = false;
let gateFile = DEFAULT_GATE_PATH;
let endOfOptions = false;
const positional = [];

for (let i = 0; i < rawArgs.length; i += 1) {
    const arg = rawArgs[i];
    if (endOfOptions) {
        positional.push(arg);
        continue;
    }
    if (arg === '--') {
        endOfOptions = true;
    } else if (arg === '--verify') {
        verifyMode = true;
    } else if (arg === '--file') {
        if (i + 1 >= rawArgs.length || !rawArgs[i + 1]) {
            console.error('Error: --file requires a path argument.');
            usage();
            process.exit(1);
        }
        gateFile = resolve(rawArgs[i + 1]);
        fileExplicit = true;
        i += 1;
    } else if (arg === '--help' || arg === '-h') {
        usage();
        process.exit(0);
    } else if (arg.startsWith('-')) {
        console.error('Error: unknown option (use -- before a positional argument starting with -).');
        usage();
        process.exit(1);
    } else {
        positional.push(arg);
    }
}

if (fileExplicit && !verifyMode) {
    console.error('Error: --file is only valid together with --verify.');
    usage();
    process.exit(1);
}

if (verifyMode) {
    if (positional.length < 1 || positional.length > 2) {
        usage();
        process.exit(1);
    }
    const [code, expectedUrl] = positional;
    console.error(ARG_WARNING);
    validateCode(code);
    if (expectedUrl !== undefined && !parseHttpsUrl(expectedUrl)) {
        console.error('Error: expected URL must be a valid https:// URL accepted by gate.js.');
        process.exit(1);
    }

    let constants;
    try {
        constants = readGateConstants(gateFile);
    } catch (err) {
        console.error(`Verify failed: ${err.message}`);
        process.exit(1);
    }

    let plaintext;
    try {
        const key = await deriveAesKey(code, constants.salt, constants.iterations, ['decrypt']);
        const buf = await crypto.subtle.decrypt(
            { name: 'AES-GCM', iv: constants.iv }, key, constants.ciphertext);
        plaintext = new TextDecoder('utf-8', { fatal: true }).decode(buf);
    } catch {
        console.error('Verify failed: constants did not decrypt with the provided access code.');
        process.exit(1);
    }

    const safeUrl = parseHttpsUrl(plaintext);
    if (!safeUrl) {
        console.error('Verify failed: decrypted payload is not a valid https:// URL accepted by gate.js.');
        process.exit(1);
    }

    if (expectedUrl !== undefined) {
        const expectedSafe = parseHttpsUrl(expectedUrl);
        if (!equalSecretStrings(safeUrl, expectedSafe)) {
            console.error('Verify failed: decrypted URL does not match the expected URL.');
            process.exit(1);
        }
        console.log('Verify passed: gate constants decrypt cleanly and match the expected https:// URL.');
    } else {
        console.log('Verify passed: gate constants decrypt cleanly to a valid https:// URL.');
    }
    process.exit(0);
}

if (positional.length !== 2) {
    usage();
    process.exit(1);
}

const [code, url] = positional;
console.error(ARG_WARNING);
validateCode(code);
if (!parseHttpsUrl(url)) {
    console.error('Error: URL must be a valid https:// URL accepted by gate.js.');
    process.exit(1);
}

const enc = new TextEncoder();
const salt = crypto.getRandomValues(new Uint8Array(16));
const iv = crypto.getRandomValues(new Uint8Array(12));
const key = await deriveAesKey(code, salt, PBKDF2_ITERATIONS, ['encrypt', 'decrypt']);
const ct = new Uint8Array(await crypto.subtle.encrypt({ name: 'AES-GCM', iv }, key, enc.encode(url)));

const roundTripBuf = await crypto.subtle.decrypt({ name: 'AES-GCM', iv }, key, ct);
const roundTrip = new TextDecoder('utf-8', { fatal: true }).decode(roundTripBuf);
if (!equalSecretStrings(roundTrip, url)) {
    console.error('Error: internal encryption round-trip check failed.');
    process.exit(1);
}

const b64 = (u8) => Buffer.from(u8).toString('base64');
console.log(`const SALT = '${b64(salt)}';`);
console.log(`const IV = '${b64(iv)}';`);
console.log(`const CIPHERTEXT = '${b64(ct)}';`);
