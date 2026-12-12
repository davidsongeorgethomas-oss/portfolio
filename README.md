# Davidson George Thomas: Portfolio

**Live site:** [davidsongeorgethomas.com](https://davidsongeorgethomas.com)

The personal portfolio of Davidson George Thomas, a service delivery analyst working across cybersecurity, IT automation and AI. The site is a hand-built static page (no framework, no build step) with motion design, live project demos, a small 3D mascot and a hardened security setup that scores **A+ (score 130, 12 of 12 tests passed) on the Mozilla HTTP Observatory**.

This repository also holds the source of the IT automations described on the site, in [`automation/geotab`](automation/geotab).

---

## Contents

1. [What the site does](#what-the-site-does)
2. [Sections, top to bottom](#sections-top-to-bottom)
3. [How it is built](#how-it-is-built)
4. [Project layout](#project-layout)
5. [Theme system](#theme-system)
6. [Animation system](#animation-system)
7. [Security](#security)
8. [Running it locally](#running-it-locally)
9. [Deploying](#deploying)
10. [Editing checklist](#editing-checklist)
11. [Accessibility and performance](#accessibility-and-performance)
12. [Automation source code](#automation-source-code)
13. [Credits and licences](#credits-and-licences)

---

## What the site does

A recruiter or hiring manager lands on one long page that answers three questions fast:

* **Who is this?** Name, role and a natural-colour photo in the first screen, with three quick stats.
* **What has he built?** Six projects, each with a live animated panel that shows how the thing works rather than describing it.
* **How do I reach him?** Email (with a copy button) and LinkedIn in the contact section, plus links to the live products.

Everything on the page is real experience. Numbers inside the demo panels are clearly labelled as *illustration* or *sample data*.

## Sections, top to bottom

| Section | What is in it | Notable behaviour |
|---|---|---|
| **Loader** | A short boot counter ("booting agents" → "agents online") | Counts real image-load progress, then wipes away. Capped at 3.5 s. |
| **Hero** | Name, role, intro, call-to-action buttons, and three plain facts (now, before, building) | Floating ember particles on a canvas, a glowing ring behind the photo, pointer-driven 3D tilt on the portrait, scroll parallax. |
| **AI agents** | Five labelled cursors (`phish-scan`, `onboard-bot`, `me-cli`, `resume-ai`, `sop-agent`) that patrol the hero | Each agent stands for a real project. Clicking one scrolls to that project and flashes it. They only live in the hero, and a pill at the bottom turns them off. |
| **About** | Background, current role, certifications | The headline lights up word by word as you read. The photo opens out from the centre with a clip-path reveal. |
| **Work** | Six projects (see below) | Each demo panel tilts in with 3D perspective as it scrolls into view, and loops only while it is on screen. |
| **Smaller builds** | A 3D ring of seven more builds | CSS 3D carousel that turns with scroll, drag (pointer events) or arrow buttons. |
| **How I got here** | Career timeline: India → Lambton College → Geotab → Give and Go → next | Pinned horizontal scroll on desktop; cards swing in with a 3D rotation. Stacks vertically on phones. |
| **Tools** | Four focused groups (AI engineering, Security, IT and endpoints, Code and cloud), each saying where the tools were used | Items rise in gently. |
| **Outside work** | Children's coloring book, threat hunting research | Parallax photo. |
| **Contact** | Email card (copy button), LinkedIn card, a "Connect on LinkedIn" button, an "Ask my AI twin" button, and plain links to Phish Checker and Resume Studio | Cards swing in and tilt in 3D. |
| **Byte** | A small 3D security robot in the corner (three.js) | Follows the cursor with its head, blinks, comments on each section, jumps and spins when clicked, opens my AI twin (Ask David) in a side panel, and recolours with the theme. |
| **Theme switcher** | Red and Green themes, bottom-left | Circular reveal from the click point using the View Transitions API. The choice is remembered per visitor. |

### The six projects

| # | Project | Where | Demo panel |
|---|---|---|---|
| 01 | **Ask David: my AI twin** ([ask.davidsongeorgethomas.com](https://ask.davidsongeorgethomas.com)) | Personal | A sample question and the twin's sourced answer. "Ask it here" opens the twin in a side panel. |
| 02 | **Phish Checker** ([phishchecker.org](https://phishchecker.org)) | Personal | A sample phishing email is scanned, red flags light up and a risk dial counts to 92. |
| 03 | **EUM AI agent** | Geotab | A question gets answered from a library of 70+ SOP cards. |
| 04 | **ManageEngine automation** | Geotab | A terminal types out a `me delete-by-email` session: dry run first, then `--execute`. Sample serials only. |
| 05 | **Onboarding and offboarding automation** | Geotab | A ticket travels a five-station pipeline. Tabs switch between the onboarding flow (Jira → SHI API order → Google Chat reminder → admin portal → ready) and the offboarding flow (Jira → MDM + ITAM discovery → wipe → Endpoint Central → ITAM). |
| 06 | **Resume Studio** ([getresumestudio.com](https://getresumestudio.com/)) | Personal | A resume sheet is tailored while ATS, keyword and bullet-strength meters fill. |

## How it is built

* **Plain HTML, CSS and JavaScript.** One `index.html`, one `js/main.js`. No framework and no bundler, so it can be hosted anywhere that serves files.
* **[GSAP 3.15.1](https://gsap.com)** with ScrollTrigger and SplitText for every timeline, scroll animation and text split.
* **[Lenis 1.3.30](https://github.com/darkroomengineering/lenis)** for smooth scrolling, driven from GSAP's ticker so the two stay in sync.
* **[three.js r128](https://threejs.org)** for Byte, the mascot (primitives only: spheres, cylinders, an extruded shield shape; no model files).
* **Canvas 2D** for the ember particles, paused when the hero is off screen.
* **Fonts:** Archivo (variable width 62–125, weights 400–900) for display and body, JetBrains Mono for labels. Self-hosted WOFF2, Latin and Latin Extended subsets only.
* **Hosting:** [Vercel](https://vercel.com), static output, custom domain with HTTPS.

All third-party code is vendored into `js/` and verified byte-for-byte against the official CDN copies (SHA-512 from the cdnjs API for three.js and GSAP, a direct comparison with jsDelivr for Lenis).

## Project layout

```
.
├── index.html               # The whole page: markup + CSS (styles live in <head>)
├── js/
│   ├── main.js              # All page logic (no inline scripts, see Security)
│   ├── gsap.min.js          # GSAP core          (vendored, hash-verified)
│   ├── ScrollTrigger.min.js # GSAP plugin        (vendored, hash-verified)
│   ├── SplitText.min.js     # GSAP plugin        (vendored, hash-verified)
│   ├── lenis.min.js         # Smooth scroll      (vendored, hash-verified)
│   └── three.min.js         # three.js r128      (vendored, hash-verified)
├── fonts/
│   ├── fonts.css            # @font-face rules pointing at the local files
│   └── *.woff2              # Archivo + JetBrains Mono, Latin subsets
├── img/
│   ├── hero-natural.webp    # Hero portrait, natural colour, alpha spotlight fade baked in
│   ├── suit-crop.jpg        # "Outside work" photo
│   └── snow.jpg             # About photo
├── .well-known/
│   └── security.txt         # RFC 9116 vulnerability-reporting contact
├── vercel.json              # Security headers, caching, clean URLs
├── .vercelignore            # Keeps docs, automation code and env files off the website
├── automation/geotab/       # Source of the Geotab automations (not deployed)
└── docs/
    └── SECURITY.md          # Full write-up of the hardening and how it was tested
```

### How `main.js` is organised

1. **Palette engine:** reads the saved theme, sets `data-pal` on `<html>`, swaps accent colours for the canvas and three.js.
2. **Content data:** arrays for the tool marquee, the 3D ring cards, the timeline stops and the toolkit groups, rendered with `map().join('')`.
3. **Static demo states:** every demo is rendered in its finished state first, so the page reads fully even with no animation.
4. **Reduced-motion branch:** if the visitor prefers reduced motion (or GSAP failed to load), the page stops here, fully readable.
5. **Animation branch:** Lenis, loader, hero intro, embers, agents, marquee, SplitText reveals, the five demo loops, the 3D ring, the pinned timeline, Byte, the cursor and magnetic buttons.

## Design notes (December 2026 refresh)

The refresh removed what read as an AI-generated template and kept what is personal:

* **One accent, used for meaning.** Red marks the current role, links, the primary button and the live states inside demos. No glows, halos or neon outlines.
* **Display type only for the name.** Section headings are plain sentence case ("Selected work", "How I got here", "Tools"), so the work carries the page, not a repeated two-line slogan.
* **No code costume.** No `//` labels, mono eyebrows or fake window dots. Monospace stays where it is real: the terminal, logs and sample data.
* **Facts over metrics.** The hero shows now / before / building instead of a big-number stats block.
* **Calm motion.** Short ease-out reveals, press feedback on buttons, no overshoot flips or pointer tilt on content. Reduced motion skips all of it.
* **Honest tools list.** Four groups of five to seven tools, each saying where they were used, all matching the master resume.

## Theme system

Every colour on the page is a CSS custom property, so a theme is just one block of variables:

```css
:root[data-pal=green]{--bg:#0a0c0b;--ink:#edf3ee;--red:#3cf08a;--ar:60,240,138;...}
```

* `--red` is the accent (it is green in the Green theme; the name is historical).
* `--ar` and `--ar2` are the accent as raw RGB, used inside `rgba(var(--ar),.4)` for glows.
* `--on` is the text colour that sits on top of an accent button.
* `--giant`, `--gg` and some others are kept for retired palettes and can be removed.

The ember canvas and the three.js materials cannot read CSS variables directly, so `applyPal()` in `main.js` reads the computed `--ar` value and pushes it into the canvas gradient and into `window.byteRecolor()`.

Adding a theme means adding a `:root[data-pal=name]{...}` block, an entry in `PALS` in `main.js`, and a button in the `#pal` group.

## Animation system

Principles the code follows:

* **Content first.** Nothing important waits for an animation to become readable. Demos show their final state before their loops start.
* **Only animate what is on screen.** Each demo timeline is created `paused` and toggled by a ScrollTrigger `onToggle`. The ember canvas stops drawing when the hero leaves the viewport.
* **One clock.** Lenis is driven by `gsap.ticker`, and ScrollTrigger updates on Lenis's scroll event, so scroll-linked effects never drift.
* **Respect the visitor.** `prefers-reduced-motion` skips the whole animation branch and hides the cursor, the agents and Byte's motion. Hover-only effects (cursor, tilt, magnetic buttons) are skipped on touch devices.
* **No layout thrash.** Movement uses transforms and opacity; the 3D ring is pure CSS 3D (`preserve-3d`, `backface-visibility`), rotated by one transform on the container.

## Security

The site is static, so the realistic threats are injected scripts, a compromised third-party CDN, clickjacking, protocol downgrade and leaked files. Each is handled:

| Risk | Control |
|---|---|
| Injected or third-party scripts (XSS, supply chain) | Strict Content-Security-Policy: `script-src 'self'`, `default-src 'none'`. All libraries and fonts are self-hosted and hash-verified. No inline scripts or inline event handlers. |
| Clickjacking | `frame-ancestors 'none'` and `X-Frame-Options: DENY`. The only frame the page may load is the AI twin (`frame-src https://ask.davidsongeorgethomas.com`) |
| Downgrade to HTTP | HSTS (2 years, includeSubDomains). TLS 1.0 and 1.1 are refused; `http://` 308-redirects to `https://`. |
| MIME sniffing, referrer leaks, unwanted browser features | `X-Content-Type-Options: nosniff`, `Referrer-Policy: strict-origin-when-cross-origin`, a `Permissions-Policy` denying camera, microphone, geolocation, payment, USB, serial, Bluetooth and Topics |
| Cross-origin attacks | `Cross-Origin-Opener-Policy: same-origin`, `Cross-Origin-Resource-Policy: same-origin` |
| Leaked files | `.vercelignore` excludes env files, `.vercel`, docs and automation code. Verified that `/.env.local`, `/.vercel/project.json` and `/vercel.json` return 404. |
| Vulnerability reports | `/.well-known/security.txt` with a contact and an expiry date |

The full write-up, including how each control was tested, is in [`docs/SECURITY.md`](docs/SECURITY.md).

**Important when editing:** because of the CSP, anything loaded from another domain (a script, font, image or API call) will be silently blocked. Either self-host it or add the host to the matching directive in `vercel.json`.

## Running it locally

There is no build step. Serve the folder with any static server:

```bash
# Python
python -m http.server 8000

# or Node
npx serve .
```

Then open <http://localhost:8000>. Opening `index.html` straight from disk mostly works, but some browsers restrict `file://` pages, so a local server is more reliable.

> The security headers in `vercel.json` only apply on Vercel. To test the CSP locally, run `npx vercel dev`.

## Deploying

The site is a Vercel project linked to this folder.

```bash
# Preview deployment (private URL) to test a change
npx vercel deploy --yes

# Production (davidsongeorgethomas.com)
npx vercel deploy --prod --yes
```

Domains on the project:

| Domain | Behaviour |
|---|---|
| `davidsongeorgethomas.com` | Production |
| `www.davidsongeorgethomas.com` | 308 redirect to the apex domain |
| `davidsongeorge.vercel.app` | Production (original address, still works) |

## Editing checklist

1. Change `index.html` or `js/main.js`.
2. Bump the cache-buster on the script tag: `js/main.js?v=YYYYMMDDHHMM` (and `fonts/fonts.css?v=...` if fonts changed). Static assets are served with `max-age=0, must-revalidate`, and the version string makes browsers fetch the new file immediately.
3. Run `node --check js/main.js` to catch syntax errors.
4. Deploy a preview, open it, and check the browser console for errors and CSP violations.
5. Deploy to production.
6. Optional: re-run the [Mozilla HTTP Observatory](https://developer.mozilla.org/en-US/observatory) scan.

## Accessibility and performance

* Semantic landmarks (`header`, `nav`, `section`, `article`, `footer`), alt text on every photo, `aria-label`s on icon-only controls and decorative layers marked `aria-hidden`.
* 44 px minimum touch targets, visible focus rings, keyboard-reachable ring and theme controls.
* `prefers-reduced-motion` fully respected (see above).
* Responsive from 360 px phones up: the hero stacks, the timeline becomes vertical and the demos stack under their text.
* Fonts are subset to Latin; photos are compressed JPEG/WebP; heavy loops pause off screen; the canvas pixel ratio is capped at 2.

## Automation source code

[`automation/geotab`](automation/geotab) contains the source of the automations built during the IT Support Specialist role at Geotab: the ManageEngine command-line toolkit, the peripheral and monitor ticket automations, their macOS schedules and the local action server. It has its own [detailed README](automation/geotab/README.md).

That folder is **documentation only**: it is excluded from the website deployment and it needs Geotab's internal systems and credentials to run. Colleagues' names, emails and Atlassian account IDs have been replaced with placeholders, and the log of real ticket decisions has been removed.

## Credits and licences

* **GSAP**, ScrollTrigger and SplitText: GreenSock "Standard no-charge" licence.
* **Lenis**: MIT. **three.js**: MIT.
* **Archivo** and **JetBrains Mono**: SIL Open Font License 1.1.
* Design inspiration came from public creative portfolios and motion-led sites (for example Bruno Simon's folio and the Awwwards portfolio category). No design or code was copied.

Site content, photos and copy © Davidson George Thomas. All rights reserved.
