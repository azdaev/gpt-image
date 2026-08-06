---
name: gpt-image
version: 1.0.0
description: "Generate images through the ChatGPT web UI driven by playwriter — no API key, uses the signed-in browser. For UI mockups, design directions, illustrations, reference frames."
allowed-tools:
  - Bash
  - Read
  - Write
triggers:
  - generate an image
  - сгенерируй картинку
  - make a mockup image
  - нарисуй вариант
  - design variants as images
  - картинки через гпт
---

# gpt-image

Drives ChatGPT's web UI in the user's signed-in Chrome and saves the generated
image to disk. No OpenAI API key, no per-image billing — it rides the existing
subscription.

Reach for this when a written spec or a CSS page will not land and the user
needs to *see* the thing: design directions, UI mockups, layout comparisons,
reference frames.

## Requires

`playwriter` on PATH and a Chrome running its extension, signed in to ChatGPT.
`gptimg` checks both and tells you which is missing:

```bash
npm i -g playwriter      # if the command is missing
playwriter browser start # if there is no extension browser
```

## Use it

```bash
# 1. write the prompt to a file (heredoc — never inline a long prompt in a flag)
cat > /tmp/p1.txt <<'EOF'
<prompt>
EOF

# 2. generate
~/.claude/skills/gpt-image/bin/gptimg gen /tmp/p1.txt /path/out.png
```

Then **Read the PNG** to check what actually came back before showing it to the
user, and `open` it so they see it too.

Variants are follow-ups in the same chat, so context carries:

```bash
cat > /tmp/p2.txt <<'EOF'
Same image, same palette, same layout. Change only <one thing>: <describe>.
Everything else identical. Same negatives.
EOF
~/.claude/skills/gpt-image/bin/gptimg gen /tmp/p2.txt /path/out-b.png
```

Other commands: `gptimg open` (fresh tab), `gptimg url` (find the chat in the
browser), `gptimg reset` (drop the cached session).

## Writing the prompt

For UI mockups this shape works; everything else is noise.

1. **Frame it as a screenshot.** "A photorealistic screenshot of …, 16:10, crisp
   retina rendering, straight-on, no perspective, no device frame." Without this
   you get an illustration of an app, not an app.
2. **Give exact hex values with roles.** Ground, surfaces, hairlines, each text
   tier, and *one* accent. Say "exactly ONE accent colour" — models add more.
3. **Describe the layout as regions**, in order, with widths. Name what each
   region contains in a clause, not a paragraph.
4. **Say what dominates.** One sentence starting "The key element, and it must
   dominate:" — otherwise the model spreads emphasis evenly and nothing reads.
5. **Negatives are load-bearing.** End with an explicit list. The ones that earn
   their place: `no faces, no eyes, no mascots, no characters, no gradients,
   no glow, no neon, no sparkles, no 3D, no illustration, no watermark`, plus
   every hue you do not want by name.
6. **One variable per variant.** Restate the whole scene, then "change ONE
   thing". Asking for two changes gets you two unrelated images.

Cyrillic renders badly — keep mockup copy in English even for a Russian product;
the layout is what is being judged.

## Gotchas (all of these cost time once already)

- The composer's effort picker must be on **Instant**; on `High`/`Pro` one image
  runs 20+ minutes instead of ~1. `gptimg` now flips it automatically — but only
  because a **real Playwright click** opens that Radix menu. A synthetic
  `el.click()` inside `evaluate()` silently does nothing and returns an empty
  menu, which reads exactly like "this cannot be automated". It can.
- `require("fs")` is **not** available inside `playwriter -e`. The script passes
  the prompt as a base64 literal instead.
- `-e` has a ~10s ceiling. Any wait loop must run in bash, not inside the eval.
- The first send sometimes errors with "Something went wrong". Retry opens a
  **new chat** with the prompt back in the composer, unsent — click send again,
  don't wait.
- **Never detect a new image by counting `img` nodes.** In a long chat older
  images lazy-load and re-render, so the count rises with nothing generated and
  "the last img in the DOM" is not the newest — that silently saved the *previous*
  variant to the next file and shifted a whole set by one. The script diffs the
  `file_…` ids instead and saves by id.
- The image arrives in tiles, so it sleeps a few seconds after the id appears
  before grabbing it.
- Only the **extension** browser is signed in. Headless has no session.
- Page handles go stale between runs (the user closes tabs), so `gptimg` re-binds
  to a live `chatgpt.com` tab on every call instead of trusting the cache.
- **The tab's connection wedges on its own** — the stream stalls with no error
  banner and no image. Reloading fixes it and keeps the conversation, so `gptimg`
  reloads before every retry and once when the wait goes idle. `gptimg reload`
  does it by hand. Caveat: a chat whose URL still contains `WEB:` has no
  server-side id yet, and reloading it drops back to a blank chat — harmless for
  a first prompt, but it loses the thread for follow-up variants.
- The timeout measures **idle** seconds, not total: while a stop button is on the
  page the model is still working and the budget is not spent. Hard ceiling 30 min.
- Don't trigger `alert`/`confirm` on the page — a modal freezes the extension.

## When it fails

Read the saved PNG or take a page screenshot and look. Usual causes: a refusal
(rephrase, drop anything that reads as a real brand or person), a rate limit, or
a logged-out tab (`gptimg reset`, then `gptimg open` and check the browser).
Two failed attempts is the limit — stop and tell the user what you saw rather
than looping.
