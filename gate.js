/* TestFlight link gate.
   The TestFlight URL is not in the page source — it's stored AES-GCM
   encrypted below, with the key derived from the access code (PBKDF2).
   To change the code or URL: node tools/encrypt-gate.mjs <code> <url>,
   then replace SALT/IV/CIPHERTEXT below. */

const SALT = 'VBUCL226+AYBlscQ9PrY2w==';
const IV = 'HwWmyGZ+hlACDehm';
const CIPHERTEXT = 'fQxqjA1htO0XDfbLAyEVxKwz5AzoVqlSXsRb5pgkM6EhTEUULBkIjTHhSSR29nS9HdfGjfOdrsR0Gg==';
const PBKDF2_ITERATIONS = 310000;

const b64ToBytes = (b64) => Uint8Array.from(atob(b64), (c) => c.charCodeAt(0));

async function decryptUrl(code) {
    const enc = new TextEncoder();
    const keyMaterial = await crypto.subtle.importKey(
        'raw', enc.encode(code), 'PBKDF2', false, ['deriveKey']);
    const key = await crypto.subtle.deriveKey(
        { name: 'PBKDF2', salt: b64ToBytes(SALT), iterations: PBKDF2_ITERATIONS, hash: 'SHA-256' },
        keyMaterial, { name: 'AES-GCM', length: 256 }, false, ['decrypt']);
    const plaintext = await crypto.subtle.decrypt(
        { name: 'AES-GCM', iv: b64ToBytes(IV) }, key, b64ToBytes(CIPHERTEXT));
    return new TextDecoder().decode(plaintext);
}

const CODE_ERROR_MSG = 'That code didn\u2019t work. Check it and try again.';
const INTEREST_ERROR_MSG = 'Something went wrong. Please try again in a minute.';
const INTEREST_THANKS_MSG = 'Thanks, we\u2019ll send you an access code when a spot opens up.';
const INTEREST_TIMEOUT_MS = 15000;

const liveSeq = new WeakMap();

function announce(el, message) {
    const seq = (liveSeq.get(el) || 0) + 1;
    liveSeq.set(el, seq);
    if (el.textContent === message && typeof requestAnimationFrame === 'function') {
        requestAnimationFrame(() => {
            if (liveSeq.get(el) !== seq) return;
            el.textContent = '';
            requestAnimationFrame(() => {
                if (liveSeq.get(el) === seq) el.textContent = message;
            });
        });
        return;
    }
    el.textContent = message;
}

function clearAnnouncement(el) {
    liveSeq.set(el, (liveSeq.get(el) || 0) + 1);
    el.textContent = '';
}

const storage = {
    get(key) {
        try {
            return sessionStorage.getItem(key);
        } catch {
            return null;
        }
    },
    set(key, value) {
        try {
            sessionStorage.setItem(key, value);
        } catch {}
    },
    remove(key) {
        try {
            sessionStorage.removeItem(key);
        } catch {}
    },
};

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

let codeAttemptSeq = 0;

function unlock(url, moveFocus = false) {
    const safeUrl = parseHttpsUrl(url);
    if (!safeUrl) return null;
    codeAttemptSeq += 1;
    const ctaLink = document.getElementById('cta-link');
    ctaLink.href = safeUrl;
    document.getElementById('gate-locked').hidden = true;
    document.getElementById('gate-unlocked').hidden = false;
    if (moveFocus) ctaLink.focus();
    return safeUrl;
}

const codeForm = document.getElementById('code-form');
const codeInput = codeForm.elements.code;
const codeError = document.getElementById('code-error');

function showCodeError() {
    announce(codeError, CODE_ERROR_MSG);
    codeInput.setAttribute('aria-invalid', 'true');
    codeInput.setAttribute('aria-describedby', 'code-error');
    const active = document.activeElement;
    if (!active || active === document.body || codeForm.contains(active)) {
        codeInput.focus();
        codeInput.select();
    }
}

function clearCodeError() {
    codeAttemptSeq += 1;
    clearAnnouncement(codeError);
    codeInput.removeAttribute('aria-invalid');
    codeInput.removeAttribute('aria-describedby');
}

codeForm.addEventListener('submit', async (e) => {
    e.preventDefault();
    const code = codeInput.value.trim().toLowerCase();
    if (!code) {
        codeAttemptSeq += 1;
        showCodeError();
        return;
    }
    clearCodeError();
    const attempt = codeAttemptSeq;
    try {
        const url = await decryptUrl(code);
        if (attempt !== codeAttemptSeq) return;
        const safeUrl = unlock(url, true);
        if (!safeUrl) throw new Error('Invalid URL');
        storage.set('gfm-url', safeUrl);
    } catch {
        if (attempt !== codeAttemptSeq) return;
        showCodeError();
    }
});

codeInput.addEventListener('input', clearCodeError);

const saved = storage.get('gfm-url');
if (saved && !unlock(saved)) storage.remove('gfm-url');

/* Interest form: post to Formspree via fetch for an inline thank-you.
   If fetch is unavailable or fails, the form falls back to a normal
   POST to Formspree's hosted page. */

const interestForm = document.getElementById('interest-form');
const emailInput = interestForm.elements.email;
const interestError = document.getElementById('interest-error');
const interestThanks = document.getElementById('interest-thanks');

emailInput.addEventListener('input', () => {
    clearAnnouncement(interestError);
});

interestForm.addEventListener('submit', async (e) => {
    e.preventDefault();
    const button = interestForm.querySelector('button');
    if (button.disabled) return;
    const formData = new FormData(interestForm);
    emailInput.readOnly = true;
    button.disabled = true;
    clearAnnouncement(interestError);
    const options = {
        method: 'POST',
        body: formData,
        headers: { Accept: 'application/json' },
    };
    if (typeof AbortSignal !== 'undefined' && typeof AbortSignal.timeout === 'function') {
        options.signal = AbortSignal.timeout(INTEREST_TIMEOUT_MS);
    }
    let res;
    try {
        res = await fetch(interestForm.action, options);
    } catch (err) {
        emailInput.readOnly = false;
        button.disabled = false;
        if (err && (err.name === 'TimeoutError' || err.name === 'AbortError')) {
            announce(interestError, INTEREST_ERROR_MSG);
            interestError.focus();
            return;
        }
        // Network failure — fall back to a normal POST to Formspree's page.
        interestForm.submit();
        return;
    }
    emailInput.readOnly = false;
    button.disabled = false;
    if (res.ok) {
        interestForm.hidden = true;
        announce(interestThanks, INTEREST_THANKS_MSG);
        interestThanks.focus();
    } else {
        announce(interestError, INTEREST_ERROR_MSG);
        interestError.focus();
    }
});
