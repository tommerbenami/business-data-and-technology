# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this folder is

Coursework folder for a second-year university course, "Business Data and Technology". It is not a git repository. There is no build system, package manager, tests or linters. The only code is one static HTML file (see below), and `node` is not installed.

## Current project: small business ↔ investor matching platform

- The product spec is a Hebrew Word document, kept outside this folder:
  `C:\Users\ASUS\Downloads\אפיון פלטפורמת חיבור בין בעלי עסקים קטנים למשקיעים _סופי_.docx`
  To read it, extract `word/document.xml` from the .docx (zip) and strip the tags.
- The model: private investors give a small Jerusalem business a fixed amount, typically 20,000–25,000 ₪. In return they get a fixed % of the business's annual *contractual profit* for up to 10 years, with no ownership. The spec covers dating-app-style swiping, matching on amount and % ranges, a negotiation window, a single contract template with required fields, money held by a payment provider or licensed trustee, a 0.8% fee paid by the business, annual reporting and a 1–10 profile-completeness score.
- Deliverable (built): a clickable MVP prototype, one self-contained Hebrew RTL HTML page with demo data and no backend. Source: `frontend/prototype/index.html`. Published (private) as a claude.ai Artifact at https://claude.ai/artifact/NdPUVTiYKMDWpLAm3XdwY1. To update it, edit the file and republish with the Artifact tool using that URL. Plans: `C:\Users\ASUS\.claude\plans\c-users-asus-downloads-graceful-fog.md` and `...floating-robin.md`. The script has not been syntax-checked or click-tested yet.
- The Artifact tool wraps the file in its own skeleton, so the file has no `<!doctype>`, `<html>` or `<body>` tags. Opening it directly in the built-in browser pane does not work (it refuses local files); test via the published artifact instead.

## Sign-up page (`frontend/index.html`)

- Real sign-up, email-code (OTP) verification and sign-in against Neon Auth (Better Auth REST API) on MiniVest project `small-sky-66058389`, branch `feature/signup-auth` (`br-orange-violet-bgrh7l59`). The base URL is the `AUTH` constant in the script.
- After sign-in the user picks a role (business owner or investor, one per account) and fills a profile, saved through the Neon Data API (`DATA` constant) with a JWT from `AUTH + '/token'`. RLS and column grants let a user read and edit only their own `businesses`/`investors` row and never set `verified`/`published`.
- Business owners then enter KYC (name, Israeli ID number) and upload three documents (ID card, business registration, latest invoice; PDF/JPG/PNG up to 4 MB, stored as `bytea` in `business_documents`), and send the business for review (`review_status` draft → pending → approved/rejected). All of this goes through RPC functions (`save_kyc`, `upload_document`, `submit_for_review`, `get_document`, `review_business`, `team_businesses`) that check permissions themselves.
- Investors go through the same KYC with one document (ID card, in `investor_documents`) and the same `review_status` flow on `investors`. Once they have sent it (pending) they can browse a feed of verified businesses inside their ranges (`investor_feed`) and skip; "interested" (`swipe` with `like`) needs approval and opens a deal with status `interested`. `reset_passes` brings skipped businesses back, and `my_interests` lists the investor's deals. Investors never read `businesses` directly. Drag right = interested, left = skip.
- Deal chat (branch `feature/deal-chat`, needs `backend/db/migrations/001_deal_chat.sql`, then a Data API schema cache refresh): the business owner sees interested investors (`business_interests`) and approves or declines (`respond_interest`). Approval moves the deal to `negotiating` and opens the chat, for both sides, until the deal ends (then read-only). `deal_chat` returns messages after an id and marks them read, `send_message` sets the sender from the account. The page calls them through `backend/` (`/api/deals/:id/answer`, `/chat`, `/messages`). It polls every 4 seconds and adds messages to `#chat-log` directly, so typing is not interrupted. Without the migration, the owner's list is hidden and the rest works.
- Negotiation and contract (branch `feature/contract`, `backend/db/migrations/002_contract.sql`, applied on the Neon branch above): while `negotiating`, either side proposes amount, % and term 1–10 (`propose_terms`; the investor's opening offer counts as the first proposal) and only the other side can accept the exact terms it saw (`accept_terms`, else `TERMS_CHANGED`). That moves the deal to `contract` and creates the template row with the business's purpose. Both sides edit purpose, report frequency and closure terms (`save_contract`) until the first signature locks it; `contracts.version` makes each side sign the text it saw (`CONTRACT_CHANGED`). `sign_contract` checks the required fields and, for the investor, the risk warning; both signatures → `signed`. `end_negotiation` ends it (→ `ended`) before that. `deal_contract` returns everything the screen needs. Each step leaves a system message in the chat. API: `GET/PUT /api/deals/:id/contract`, `POST .../propose|accept|sign|end`. Page: the `deal` view (buttons "תנאים"/"חוזה" in the deal list and a link from the chat). Deposit (`payments`) is the next step and not built yet.
- The team is any Neon Auth user with role `admin` (set with Neon's `update_auth_user_role`). They see a review screen (businesses and investors) instead of a profile and approve or send back with a note. After schema changes, refresh the Data API schema cache (Neon `update_data_api`): `notify pgrst` does not do it.
- `backend/db/schema.sql` mirrors the live database on that branch (the Data API, owner columns, RLS and triggers exist only there, not on production). `backend/db/seed.sql` is the demo data already in it.
- It cannot run as a claude.ai Artifact (artifacts block requests to other hosts). Serve it locally: ``node frontend/server.js` (or frontend/serve.ps1)`, then open http://localhost:5173 (Neon Auth allows localhost on this branch). `.claude/launch.json` has the same server as `auth`.

## Prototype architecture (`frontend/prototype/index.html`)

- One global state object `S`, persisted to localStorage under `mvp-demo-v1` (try/catch), and a single `render()` that rebuilds the phone and side panel from `S` as HTML strings. Inputs carry `data-b="path"` and a delegated `input` handler writes to `S` and re-renders. `render()` restores focus, selection and scroll, so every input needs a stable `id`. Buttons use `data-act` and are dispatched through the `ACT` map.
- The presenter switches between business-owner and investor roles with a toggle. Everything lives in `S.deals`: one deal per business/investor pair, with status `interested → negotiating → contract → signed → closed` (or `rejected`/`ended`). The "me" business has id `me` and the "me" investor has id `meInv`; other businesses (`BIZ`) and investors (`SEED_INV`) are seeded demo data. Actions by the counterparty are simulated with dashed "דמו:" buttons.
- Deal chat: `chatCard()` in the deal screen, from approval until the deal ends. Messages are in `d.chat`, the draft in `S.cf`, and a "דמו:" button simulates the other side's reply.
- Spec rules encoded as constants and checks: `FEE` 0.8%, `MAXTERM` 10 years, `AUDIT_GAP` 5%, `DROP` (profit drop that requires a written explanation), contractual profit = pre-tax profit plus adjustments (a)–(d), signing blocked on empty required fields or an unticked risk warning, empty platform stats shown as "אין נתונים", deal closed only when signed and deposited.

## Conventions

- All user-facing content is in Hebrew with right-to-left layout (`dir="rtl"`).
- Environment: Windows 11 with PowerShell 5.1, so `&&` is not available. Use `;` or `if ($?) { ... }` to chain commands.
- The Stitch MCP server (Google's UI design generator) is configured at user scope and can be used for UI mockups. Stitch project "פלטפורמת חיבור עסקים קטנים ומשקיעים" (id 6732068022794653908) exists, but its first screen generation timed out and it has no screens yet.

## Repo layout and workflow (Railway + Neon)

- `frontend/` (static site, `server.js`, `railway.json`) and `backend/` (Node API skeleton, `railway.json`, `db/` schema and seed) are two separate Railway services. Prototype lives at `frontend/prototype/`.
- Railway project `sweet-freedom`: environments `production` (branch `main`) and `dev` (branch `dev`), each with services `frontend` and `backend`. Set each service's Root Directory to its folder. Deploy with the Railway CLI; the database is Neon (Neon CLI / MCP). Add the Railway frontend domains to Neon Auth trusted domains.
- Branches: `main` and `dev`. Every new feature gets its own branch.
- After building a feature: run tests and end-to-end regression tests, run the built-in Security Review skill, and only when all three pass open a pull request on GitHub.
