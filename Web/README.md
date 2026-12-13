# Web – talareno.wltr.digital

Static files, no server code.

| File | Purpose |
|---|---|
| `eb/callback/index.html` | Redirect target after the bank login (Enable Banking). Normally intercepted by the app. If the bank finishes in a browser, the button hands the full URL (with `code` and `state`) back to the app via Universal Link. The only script is pinned by a CSP hash. |
| `privacy/index.html` | Privacy policy (German and English). URL for App Store Connect: `https://talareno.wltr.digital/privacy/`. Log retention (7 days) must match the host's configuration. |
| `.well-known/apple-app-site-association` | Associated Domains for `/eb/callback`. |

## Hosting requirements

- HTTPS; serve `apple-app-site-association` without redirects as `application/json`.
- Headers for all pages:
  - `Content-Security-Policy: default-src 'none'; script-src 'sha256-DotUmScGMVQ/baAHxY9PI3ieXCsaCDmuopECRFSCx7w='; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'`
  - `Referrer-Policy: no-referrer`
  - `Strict-Transport-Security: max-age=63072000; includeSubDomains`
  - `X-Content-Type-Options: nosniff`
- When the inline script changes, recompute the hash in the page and the header.
- Keep access logs short or log without query strings (the URL contains a one-time `code`).
