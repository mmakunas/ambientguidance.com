# Access-code gate and site operations

## How the gate works

`gate.js` hides the TestFlight CTA behind a client-side AES-256-GCM ciphertext stored in three Base64 constants at the top of `gate.js`:

- `SALT` (16 random bytes)
- `IV` (12 random bytes)
- `CIPHERTEXT` (encrypted destination URL)

When a visitor submits `#code-form`, `gate.js` normalizes the input with `trim().toLowerCase()`, derives a 256-bit AES-GCM key using PBKDF2-HMAC-SHA256 (`PBKDF2_ITERATIONS = 310000`), and attempts to decrypt `CIPHERTEXT`. If decryption succeeds and the plaintext passes `parseHttpsUrl` (an `https://` URL with no credentials, whitespace, control characters, or backslashes), `gate.js` populates `#cta-link`, reveals `#gate-unlocked`, and caches the URL in `sessionStorage` under `gfm-url`. Storage access is wrapped in `try/catch`, so denied storage never blocks an unlock or breaks the interest form.

### JavaScript requirement

The gate requires JavaScript to decrypt and reveal the destination link. `#code-form` uses `method="post"` with no `action` attribute so that submitting with JavaScript disabled or blocked keeps the access code out of the URL, browser history, and `Referer` headers. Because GitHub Pages serves static files only and the page's Content Security Policy restricts `form-action`, a no-JavaScript submit dead-ends and does not unlock the gate.

## Rotating the access code or link

1. Pick a trimmed, lowercase access code. `tools/encrypt-gate.mjs` rejects empty or whitespace-only codes and any code that is not already `trim().toLowerCase()`-stable.
2. Generate replacement constants:

   ```bash
   node tools/encrypt-gate.mjs <access-code> <destination-url>
   ```

   Command-line arguments are briefly visible in the local process list and may be recorded in shell history. Avoid running this on a shared machine and clear shell history afterward (or prefix the command with a space if your shell ignores leading-space commands).
3. Replace `SALT`, `IV`, and `CIPHERTEXT` in `gate.js` with the three lines printed to stdout. Keep `PBKDF2_ITERATIONS` aligned between `gate.js` and `tools/encrypt-gate.mjs`.
4. Run the self-verifying round-trip check against `gate.js`:

   ```bash
   node tools/encrypt-gate.mjs --verify <access-code> <destination-url>
   ```

   `--verify` reads `SALT`, `IV`, `CIPHERTEXT`, and `PBKDF2_ITERATIONS` back out of `gate.js`, decrypts them with the supplied code, verifies that the plaintext is a valid `https://` URL accepted by `gate.js`, and confirms it matches `<destination-url>` without printing the code or URL. It exits non-zero if anything fails.
5. Run `bash scripts/check-site.sh` before committing.

## Security model and offline-guessing caveat

`SALT`, `IV`, `CIPHERTEXT`, and `PBKDF2_ITERATIONS` are public in `gate.js` and in git history. Anyone who downloads `gate.js` can brute-force or dictionary-attack the access code offline at PBKDF2-SHA256 (310,000 iterations) speed without touching any server. A short, common, or guessable access code can be recovered offline; choose a high-entropy code whenever confidentiality matters.

The hardening headers and attributes on `index.html`—`method="post"` on `#code-form`, `<meta name="referrer" content="strict-origin-when-cross-origin">`, and the `Content-Security-Policy` meta tag—reduce accidental leakage in URLs/referrers and block script injection, **not** offline guessing. They do not increase the cryptographic strength of the gate.

### Retired historical link

Two early commits in public git history (`c0f39cf` and `8a4eef0`) contained an earlier TestFlight link in plain text. Per owner decision, that link is retired in App Store Connect rather than rewriting public git history. `scripts/check-site.sh` scans both the working tree and full git history for the TestFlight host, prints only commit hashes and file paths (never matching lines or URLs), and fails on any match outside those two allowlisted commits.

## Interest form (Formspree)

- **Owner:** Michael Makunas (`mmakunas`) owns the Formspree account and the endpoint configured on `#interest-form` in `index.html`.
- **Plan and quota:** Formspree's Free plan provides **50 submissions per month** across the account (resetting monthly) and a rolling **30-day archive** in the dashboard (submissions older than 30 days are retained until deleted and become visible on upgrade). Formspree emails the owner at 50%, 75%, 90%, and 100% of the monthly allowance. If the monthly cap is exceeded, the form keeps accepting visitor submissions and Formspree stores overflow entries in an Over Limit folder without sending per-submission email notifications until the account is upgraded (Personal: 200/month, Professional: 2,000/month, Business: 20,000/month).
- **Client handling:** `gate.js` posts via `fetch` with `Accept: application/json`, a 15-second timeout (`AbortSignal.timeout(15000)`), and a `_gotcha` honeypot field, falling back to a standard `POST` on network failure.

## Share card review

Review `og-card.png` (1200x630) by eye before committing any update. Text scanners (`scripts/check-site.sh`, `git grep`) cannot inspect text or URLs rendered inside a PNG.

## Do not publish sensitive values

This repository is public and published from `main` `/` via GitHub Pages (which can render Markdown files in the tree), so never commit private operational details here. Never print the gate `CIPHERTEXT`, the Formspree form `action` or endpoint ID, the TestFlight link, or the access code in any issue, pull request description, review comment, commit message, or report. Keep `CNAME` (`ambientguidance.com`) and GitHub Pages settings unchanged unless explicitly requested.
