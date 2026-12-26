# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this folder is

Coursework folder for a second-year university course, "Business Data and Technology". It is a git repository (remote `origin` on GitHub). There is no build system, package manager, tests or linters. The only code is one static HTML file (see below). `node` is installed and can be used to syntax-check the script.

## Current project: small business ↔ investor matching platform

- The product spec is a Hebrew Word document, kept outside this folder:
  `C:\Users\ASUS\Downloads\אפיון פלטפורמת חיבור בין בעלי עסקים קטנים למשקיעים _סופי_.docx`
  To read it, extract `word/document.xml` from the .docx (zip) and strip the tags.
- The model: private investors give a small Jerusalem business a fixed amount, typically 20,000–25,000 ₪. In return they get a fixed % of the business's annual *contractual profit* for up to 10 years, with no ownership. The spec covers dating-app-style swiping, matching on amount and % ranges, a negotiation window, a single contract template with required fields, money held by a payment provider or licensed trustee, a 0.8% fee paid by the business, annual reporting and a 1–10 profile-completeness score.
- Deliverable (built): a clickable MVP prototype, one self-contained Hebrew RTL HTML page with demo data and no backend. Source: `mvp-prototype/index.html`. Published (private) as a claude.ai Artifact at https://claude.ai/artifact/NdPUVTiYKMDWpLAm3XdwY1. To update it, edit the file and republish with the Artifact tool using that URL. Plans: `C:\Users\ASUS\.claude\plans\c-users-asus-downloads-graceful-fog.md` and `...floating-robin.md`.
- The Artifact tool wraps the file in its own skeleton, so the file has no `<!doctype>`, `<html>` or `<body>` tags. Opening it directly in the built-in browser pane does not work (it refuses local files); test via the published artifact instead.

## Prototype architecture (`mvp-prototype/index.html`)

- One global state object `S`, persisted to localStorage under `mvp-demo-v1` (try/catch), and a single `render()` that rebuilds the phone and side panel from `S` as HTML strings. Inputs carry `data-b="path"` and a delegated `input` handler writes to `S` and re-renders. `render()` restores focus, selection and scroll, so every input needs a stable `id`. Buttons use `data-act` and are dispatched through the `ACT` map.
- The presenter switches between business-owner and investor roles with a toggle. Everything lives in `S.deals`: one deal per business/investor pair, with status `interested → negotiating → contract → signed → closed` (or `rejected`/`ended`). The "me" business has id `me` and the "me" investor has id `meInv`; other businesses (`BIZ`) and investors (`SEED_INV`) are seeded demo data. Actions by the counterparty are simulated with dashed "דמו:" buttons.
- Spec rules encoded as constants and checks: `FEE` 0.8%, `MAXTERM` 10 years, `AUDIT_GAP` 5%, `DROP` (profit drop that requires a written explanation), contractual profit = pre-tax profit plus adjustments (a)–(d), signing blocked on empty required fields or an unticked risk warning, empty platform stats shown as "אין נתונים", deal closed only when signed and deposited.
- Accessibility (Israeli law: IS 5568 / WCAG 2.0 AA). A floating menu button (`#a11yFab`, also Alt+A) opens `#a11yPanel`: text zoom (CSS `zoom` on `.wrap`), high contrast, grayscale, highlighted links, readable font, spacing, stop animations, big cursor, strong focus. These are applied as `a11y-*` classes on `<html>`. The accessibility statement is `#a11yStatement`, with the accessibility coordinator's contact details at its end. All of this lives outside `#phone`/`#side` and keeps its own state `A11Y` in localStorage under `mvp-a11y-v1`, so "איפוס הדמו" does not clear it. Screen-reader messages go through `announce()` into `#live`. `render()` moves focus to the screen title `#phTitle` when the view changes (`viewKey()`), and otherwise restores focus to the same `data-act` button. Use `fileBtn()` for file pickers (a visually hidden input that the keyboard can still reach). Plan: `plans/accessibility.md`. Extras (branch `feature/accessibility-extras`): inverted colors and a reading guide (`#a11yGuide`, follows pointer and focus) are two more `A11Y_OPTS` entries, and the swipe card (`.swc`, `tabindex="0"`) takes ArrowRight/ArrowLeft as like/pass, with `render()` re-focusing the next card.
- Voice assistant ("נועם", `#vaFab` bottom-left, Alt+V; branch `feature/voice-assistant`): a non-modal chat panel `#vaPanel` outside `#phone`/`#side`. `vaLocal()` handles navigation, "what next" (`vaNext()`), FAQ and accessibility requests by Hebrew keywords; other questions go to `claude.use("sample")`. Voice out uses `tts`, microphone `dictation`, both with browser Speech API fallbacks. Document checks: technical checks on the in-memory `VA_FILES` (not persisted), and an opt-in content check that sends page images to Claude (PDF rendered with pdf.js from cdnjs). Spoken text is revealed in step with the voice: each message is one TTS line in the fixed voice `buttery` (splitting by sentence made the voice sound like two people; `vaSpoken` strips symbols and file names) (`vaAppend`/`vaSpeakSegments`), and `onLine`/`onPosition` fade in its words. It never signs, pays, publishes or approves. The artifact declares `tts`, `dictation` and `sample` (images).

## Conventions

- All user-facing content is in Hebrew with right-to-left layout (`dir="rtl"`).
- Environment: Windows 11 with PowerShell 5.1, so `&&` is not available. Use `;` or `if ($?) { ... }` to chain commands.
- The Stitch MCP server (Google's UI design generator) is configured at user scope and can be used for UI mockups. Stitch project "פלטפורמת חיבור עסקים קטנים ומשקיעים" (id 6732068022794653908) exists, but its first screen generation timed out and it has no screens yet.
