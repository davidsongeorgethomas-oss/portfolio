# Security hardening

This document records how davidsongeorgethomas.com is protected, why each control exists, and how it was verified. Reporting a vulnerability: see [`/.well-known/security.txt`](https://davidsongeorgethomas.com/.well-known/security.txt).

## Threat model

The site is static: no backend, no database, no login, no forms, no user input. That removes most of the OWASP Top 10 (injection into a server, broken authentication, insecure deserialisation and so on). What remains for a static site:

| Threat | Why it applies here |
|---|---|
| **Supply-chain compromise** | If a CDN that serves a script is compromised, the attacker's code runs on this page. |
| **Cross-site scripting (XSS)** | Any way of getting script into the page (a malicious dependency, a future edit that renders untrusted text) would run with the page's privileges. |
| **Clickjacking** | Another site could load this page in an invisible frame and trick clicks. |
| **Protocol downgrade / interception** | A visitor on a hostile network could be served the page over plain HTTP. |
| **Information leakage** | Deployment metadata or env files accidentally published; referrer headers leaking URLs. |
| **Denial of service** | Traffic floods. |

## Controls

### 1. No third-party code at runtime

Every script and font is served from the site's own origin:

| File | Source | Verification |
|---|---|---|
| `js/three.min.js` (r128) | cdnjs | SHA-512 matches the value published by the cdnjs API |
| `js/gsap.min.js` (3.15.1) | cdnjs | SHA-512 match |
| `js/ScrollTrigger.min.js` | cdnjs | SHA-512 match |
| `js/SplitText.min.js` | cdnjs | SHA-512 match |
| `js/lenis.min.js` (1.3.30) | jsDelivr | Byte-for-byte match with the npm build |
| `fonts/*.woff2` | Google Fonts | Downloaded once, checked for the WOFF2 signature, subset to Latin + Latin Extended |

Self-hosting the fonts also means visitors' IP addresses are no longer sent to Google.

### 2. Content-Security-Policy

```
default-src 'none';
script-src 'self';
style-src 'self' 'unsafe-inline';
img-src 'self' data:;
font-src 'self';
connect-src 'self';
manifest-src 'self';
base-uri 'none';
form-action 'none';
frame-ancestors 'none';
object-src 'none';
upgrade-insecure-requests
```

* `default-src 'none'` denies everything not explicitly allowed.
* `script-src 'self'` with **no** `'unsafe-inline'` and **no** `'unsafe-eval'`. All page code was moved out of the HTML into `js/main.js` to make this possible, so even if markup were injected, an inline `<script>` would not run.
* `style-src` allows inline styles because the markup uses `style=""` attributes for small layout values. Inline styles cannot execute code in modern browsers, so this is a low-risk trade-off.
* `form-action 'none'` and `base-uri 'none'` block form hijacking and `<base>` tag tricks.
* `frame-ancestors 'none'` blocks framing (clickjacking).

### 3. Transport security

* `Strict-Transport-Security: max-age=63072000; includeSubDomains` (2 years). Not submitted to the HSTS preload list yet, because preloading is hard to undo.
* Vercel's edge refuses TLS 1.0 and 1.1. Verified with `curl --tlsv1.1 --tls-max 1.1` (connection refused) and `--tlsv1.2` (200 OK).
* `http://` requests are redirected with a 308 to `https://`.
* `upgrade-insecure-requests` in the CSP as a second layer.

### 4. Other response headers

| Header | Value | Purpose |
|---|---|---|
| `X-Frame-Options` | `DENY` | Clickjacking protection for older browsers |
| `X-Content-Type-Options` | `nosniff` | Stops MIME-type sniffing |
| `Referrer-Policy` | `strict-origin-when-cross-origin` | Other sites only see the origin, never full URLs |
| `Permissions-Policy` | `camera=(), microphone=(), geolocation=(), payment=(), usb=(), serial=(), bluetooth=(), browsing-topics=()` | Disables powerful browser features the site never needs |
| `Cross-Origin-Opener-Policy` | `same-origin` | Isolates the browsing context from pop-ups and openers |
| `Cross-Origin-Resource-Policy` | `same-origin` | Other sites cannot embed this site's files |
| `X-Permitted-Cross-Domain-Policies` | `none` | Blocks legacy Flash/PDF cross-domain policy files |

External links use `rel="noopener"` so opened pages cannot control this tab.

### 5. Nothing private is deployed

`.vercelignore` excludes `.env*`, `.vercel`, `.gitignore`, `README.md`, `docs/` and `automation/`. Verified after deployment that these return **404**:

* `/.env.local`
* `/.vercel/project.json`
* `/vercel.json`
* `/.vercelignore`

`.gitignore` keeps env files and Vercel metadata out of this repository too.

### 6. Denial of service

Vercel's edge network provides automatic DDoS mitigation for all projects. If the site were ever targeted, Vercel's *Attack Challenge Mode* can be switched on from the project's Firewall settings.

## Verification results (December 2026)

| Check | Tool | Result |
|---|---|---|
| Security headers | [Mozilla HTTP Observatory](https://developer.mozilla.org/en-US/observatory) | **A+**, score 130, 12/12 tests passed |
| TLS protocols | `curl` protocol pinning | TLS 1.0 and 1.1 refused; TLS 1.2+ accepted |
| HTTPS redirect | `curl` | `http://` → 308 → `https://` |
| CSP compatibility | Chrome DevTools console on a preview deployment | No CSP violations, no errors |
| Library integrity | SHA-512 against cdnjs API; byte comparison with jsDelivr | All 5 files match |
| Private files | `curl` | All return 404 |

## Why some tools were not used

A list of open-source security tools was reviewed. Some do not apply to a static site on Vercel:

| Tool | Reason not used |
|---|---|
| CrowdSec, Coraza, OWASP CRS, ModSecurity, SafeLine, BunkerWeb, fail2ban | These need your own server or reverse proxy. The site is on Vercel, whose edge provides DDoS mitigation and a configurable firewall. |
| OWASP ZAP, Nuclei, Nikto | Dynamic scanners mainly test inputs, logins and server software. This site has none of those; the headers, TLS and file-exposure checks above cover its real attack surface. |
| Semgrep, Trivy, OSV-Scanner, Renovate, retire.js | There is no server code and no package manifest. The five vendored libraries were checked by hand against their official releases. |
| Gitleaks, TruffleHog | The site files were checked by hand for credentials before the first commit. These remain good options to add as a GitHub Action. |
| DOMPurify, better-auth | The site renders no user input and has no accounts. |

## Account-level protections (outside the code)

* Two-factor authentication on the Vercel and GitHub accounts.
* Domain transfer lock left on at the registrar (Vercel).
* `security.txt` expires on 2027-12-05 and must be renewed before then.
