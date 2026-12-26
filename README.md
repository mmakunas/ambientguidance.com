# Ambient Guidance

Static site for Ambient Guidance, currently serving the gated TestFlight landing page for GFM (pre-Alpha) and an unlinked demo page for Rosie. There is no build step, framework, or server runtime.

## Pages

- `/` (`index.html`): landing page with the client-side access-code gate (`gate.js`) and the Formspree interest form.
- `/rosie-demo/` (`rosie-demo/index.html`): unlinked, `noindex, nofollow` demo page shared by direct link only.

## Deploy path

GitHub Pages publishes the repository root from the `main` branch (`/`) using its legacy Pages build, with HTTPS enforced and the custom domain declared in `CNAME`. Merges to `main` publish automatically without a custom build workflow. Because the repository does not configure Jekyll exclusions (`_config.yml` / `.nojekyll`), legacy Pages may also render Markdown files such as `docs/gate.md` alongside `/` and `/rosie-demo/`—keep all repository docs free of secrets or private operational details.

## Checks

Run the site check locally with the same command CI runs:

```bash
bash scripts/check-site.sh
```

The `site` GitHub Actions workflow (`.github/workflows/site.yml`) runs `bash scripts/check-site.sh` on every pull request and push to `main`. It checks:

- HTML validity (`html-validate` 9.5.0 with `.htmlvalidate.json`)
- JavaScript syntax (`gate.js` and `tools/encrypt-gate.mjs`)
- `CNAME` contents
- Local `href`, `src`, and CSS `url(...)` asset resolution (including exact filename casing and in-page fragments)
- CSS syntax parsing, custom-property references, and WCAG contrast ratios (>= 5.0 with integer-rounded channels) for placeholder text, footer links, and inline links
- Page metadata, Content Security Policy, referrer policy, form method, live regions, and domain agreement across `index.html`, `rosie-demo/index.html`, `robots.txt`, `sitemap.xml`, and `CNAME`
- A Node harness over `gate.js` (wrong code, right code, denied storage, cached URL handling) and `tools/encrypt-gate.mjs` round-trip verification
- A plaintext TestFlight host scan across the working tree and full git history, allowing only the two retired historical commits

## Gate and operations

See [docs/gate.md](docs/gate.md) for how the access-code gate works, how to rotate the code or destination link with a self-verifying round-trip, the offline-guessing caveat, Formspree ownership and quota, share-card review, and what must stay out of issues and reports.

## Machine setup

See [docs/machine-setup.md](docs/machine-setup.md) for what `.capy/setup.json` installs on the machines that work on this repository, what its "could not confirm" error means, and how to check the installed version.
