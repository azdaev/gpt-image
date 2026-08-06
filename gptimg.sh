#!/usr/bin/env bash
# Generate images by driving the ChatGPT web UI through playwriter.
# Uses the user's signed-in Chrome, so there is no API key and no per-image billing.
#
#   gptimg gen <prompt-file> <out.png> [timeout-seconds]
#   gptimg open                 # open a fresh ChatGPT tab, print the session id
#   gptimg url                  # print the current chat URL (to find it in the browser)
#   gptimg shot <out.png>       # screenshot the tab — use this when something goes wrong
#   gptimg reload               # reload the tab; the connection wedges sometimes
#   gptimg reset                # forget the cached session
#
# The session id is cached in ~/.cache/gptimg/session so repeated calls reuse the
# same tab and the same conversation. Follow-up prompts keep context, which is how
# you ask for variants: "same image, change only X".
set -euo pipefail

STATE_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/gptimg"
STATE="$STATE_DIR/session"
mkdir -p "$STATE_DIR"

die() { echo "gptimg: $*" >&2; exit 1; }
pw()  { playwriter -s "$SID" -e "$1"; }

# Everything the page tells us comes back on a "[return value]" line. Extract it in
# one place: a caller that greps the whole output greps its own JS source too, so
# a probe returning "yes"/"no" would match "yes" no matter what the page said.
pwval() { { pw "$1" 2>/dev/null || true; } | sed -n 's/.*\[return value\] //p' | tr -d "'\""; }

require_playwriter() {
  command -v playwriter >/dev/null || die "playwriter is not installed — run: npm i -g playwriter"
}

# Only the extension browser is signed in; headless has no session.
browser_key() { playwriter browser list 2>/dev/null | awk '$2=="extension" {print $1; exit}'; }

new_session() {
  local key sid
  require_playwriter
  key=$(browser_key)
  [ -n "$key" ] || die "no extension browser — run: playwriter browser start, then sign in to chatgpt.com"
  sid=$(playwriter session new --browser "$key" 2>&1 | grep -oE '[0-9]+' | tail -1)
  [ -n "$sid" ] || die "could not create a playwriter session"
  echo "$sid" > "$STATE"
  echo "$sid"
}

# Reuse the cached session if it still answers, otherwise make one.
resolve_session() {
  require_playwriter
  if [ -f "$STATE" ]; then
    local sid; sid=$(cat "$STATE")
    if playwriter -s "$sid" -e 'return 1;' >/dev/null 2>&1; then echo "$sid"; return; fi
  fi
  new_session
}

# Bind state.g to a live chatgpt.com tab. Page handles go stale between runs
# (the user closes tabs), so this re-binds every time instead of trusting the cache.
attach() {
  pw '
    let p = state.g && !state.g.isClosed() && state.g.url().startsWith("https://chatgpt.com/") ? state.g : null;
    if (!p) p = context.pages().find(x => !x.isClosed() && x.url().startsWith("https://chatgpt.com/"));
    if (!p) {
      p = await context.newPage();
      await p.goto("https://chatgpt.com/", {waitUntil: "domcontentloaded"});
      await p.waitForTimeout(4000);
    }
    state.g = p;
    return p.url();
  ' >/dev/null || die "could not open chatgpt.com"
}

MODES='Instant|Medium|High|Extra High|Pro|Thinking|Light|Standard'

read_mode() {
  pwval "return await state.g.evaluate(() => {
          const b = [...document.querySelectorAll('button,[role=button]')]
            .map(x => (x.innerText||'').trim())
            .find(t => /^($MODES)\$/i.test(t));
          return b || '?';
        });"
}

# The effort picker is a Radix menu: a synthetic el.click() inside evaluate() does
# nothing, a real Playwright click opens it. That difference cost 20 minutes once.
set_instant() {
  pw "const p = state.g;
      await p.locator('button', {hasText: /^($MODES)\$/}).first().click();
      await p.waitForTimeout(1200);
      await p.locator('[role=menuitem],[role=option],[role=menuitemradio],[data-radix-collection-item]')
        .filter({hasText: 'Instant'}).first().click();
      await p.waitForTimeout(1200);
      return 'ok';" >/dev/null 2>&1 || true
}

# The tab's connection to ChatGPT goes bad on its own — a stuck stream, a socket
# that never delivers. Reloading fixes it and keeps the conversation, because the
# chat lives at /c/<id>, not in page state.
reload_tab() {
  pw 'await state.g.reload({waitUntil: "domcontentloaded"});
      await state.g.waitForTimeout(4000);
      return state.g.url();' >/dev/null 2>&1 || true
}

# File ids of the large images on the page, one per line. Counting them is NOT
# enough: in a long chat older images lazy-load and re-render, so the count rises
# without anything new being generated and "the last img in the DOM" is not the
# newest. Identity is the only reliable signal.
img_ids() {
  pwval 'return await state.g.evaluate(() =>
           Array.from(document.querySelectorAll("img"))
             .filter(i => i.naturalWidth > 400)
             .map(i => (i.src.match(/file[-_][A-Za-z0-9]+/) || [i.src])[0])
             .join(","));' \
    | tr ',' '\n' | sed '/^$/d' | sort -u
}

# The error banner stays in the transcript, and this script keeps one chat for the
# whole set — so its presence is not news. Count them and compare with the count
# from before this prompt went out; anything else reads as broken forever.
error_count() {
  local n
  n=$(pwval 'return await state.g.evaluate(() =>
               (document.body.innerText.match(/Something went wrong|Произошла ошибка/g) || []).length);')
  [[ "$n" =~ ^[0-9]+$ ]] || n=0
  echo "$n"
}

# A stop button means it is still working. Under a thinking model an image can
# take many minutes, so the timeout below measures IDLE time, not total time.
is_generating() {
  [ "$(pwval 'return (await state.g.locator("button[data-testid=stop-button]").count()) > 0 ? "yes" : "no";')" = yes ]
}

# The prompt is inlined as base64: require("fs") is NOT available inside -e.
send_prompt() {
  pw "
    const p = state.g;
    const txt = Buffer.from('$1', 'base64').toString('utf8');
    await p.locator('#prompt-textarea').click();
    await p.evaluate((t) => {
      const el = document.querySelector('#prompt-textarea');
      el.focus();
      document.execCommand('insertText', false, t);
    }, txt);
    await p.waitForTimeout(800);
    await p.locator('button[data-testid=\"send-button\"], #composer-submit-button').first().click();
    await p.waitForTimeout(3000);
    return 'sent';
  " >/dev/null || die "could not send the prompt — run 'gptimg shot /tmp/s.png' and look"
}

# Save the image with this file id. Fetching it would need fs; opening the URL in
# a tab and screenshotting keeps the cookies and needs nothing extra.
save_id() {
  pw "
    const want = '$1';
    const hit = await state.g.evaluate((w) => {
      const i = Array.from(document.querySelectorAll('img'))
        .filter(x => x.naturalWidth > 400)
        .find(x => x.src.includes(w));
      return i ? {src: i.src, w: i.naturalWidth, h: i.naturalHeight} : null;
    }, want);
    if (!hit) return 'gone';
    const ip = await context.newPage();
    await ip.setViewportSize({width: hit.w, height: hit.h});
    await ip.goto(hit.src, {waitUntil: 'load'});
    await ip.waitForTimeout(1500);
    await ip.screenshot({path: '$2'});
    await ip.close();
    return hit.w + 'x' + hit.h;
  " 2>/dev/null | grep -oE '[0-9]+x[0-9]+' | tail -1
}

cmd_gen() {
  local prompt_file="$1" out="$2" timeout="${3:-120}"   # idle seconds, not total
  [ -f "$prompt_file" ] || die "no such prompt file: $prompt_file"
  # The screenshot path is resolved by the playwriter server, not by this shell, so a
  # relative path silently writes into someone else's cwd. Make it absolute here.
  [ -d "$(dirname "$out")" ] || die "no such directory: $(dirname "$out")"
  out="$(cd "$(dirname "$out")" && pwd)/$(basename "$out")"
  SID=$(resolve_session)
  attach

  local b64 fresh waited total dims mode errs0
  b64=$(base64 < "$prompt_file" | tr -d '\n')

  # A thinking model turns a 60-second image into a 20-minute one, so force Instant.
  # Picking Instant when it is already Instant is a no-op, so just do it rather than
  # branching on a label read that can come back '?' and silently leave us on High.
  set_instant
  mode=$(read_mode)
  [ "$mode" = Instant ] || echo "gptimg: composer reads '$mode', not Instant — expect minutes, not seconds" >&2

  # ChatGPT drops a "Something went wrong" banner often enough that one send is
  # not a real attempt. Re-send in place rather than clicking Retry, which opens
  # a new chat with the prompt back in the composer, unsent.
  seen=$(mktemp)
  trap 'rm -f "$seen"' EXIT

  for attempt in 1 2 3; do
    # A failed attempt usually means the tab's connection is wedged, not that the
    # prompt was bad — reload before trying again.
    [ "$attempt" -gt 1 ] && { echo "gptimg: reloading the tab" >&2; reload_tab; }
    img_ids > "$seen" || true
    errs0=$(error_count)
    send_prompt "$b64"

    fresh=""; waited=0; total=0
    while [ "$waited" -lt "$timeout" ] && [ "$total" -lt 1800 ]; do
      sleep 8; total=$((total + 8))
      fresh=$(img_ids | grep -vxF -f "$seen" || true)
      [ -n "$fresh" ] && break
      if [ "$(error_count)" -gt "$errs0" ]; then
        echo "gptimg: generation errored, resending (attempt $attempt)" >&2
        break
      fi
      # Still thinking? Then nothing is wrong — don't spend the idle budget.
      if is_generating; then waited=0; else waited=$((waited + 8)); fi
    done

    # Idle with nothing new and no error banner: the stream is wedged. Reload and
    # check whether the image actually landed server-side before resending.
    if [ -z "$fresh" ] && [ "$waited" -ge "$timeout" ]; then
      echo "gptimg: stream looks wedged, reloading to check" >&2
      reload_tab
      fresh=$(img_ids | grep -vxF -f "$seen" || true)
    fi

    if [ -n "$fresh" ]; then
      sleep 6                       # the image arrives in tiles; let the last one land
      fresh=$(img_ids | grep -vxF -f "$seen" | tail -1)
      dims=$(save_id "$fresh" "$out")
      [ -s "$out" ] || die "image appeared but could not be saved"
      echo "$out ${dims:-}"
      return 0
    fi
    [ "$total" -ge 1800 ] && die "still generating after 30 min — 'gptimg shot /tmp/s.png' and look at the tab"
  done
  die "three attempts, no image — ChatGPT is refusing or rate-limiting; look at the tab"
}

case "${1:-}" in
  gen)   shift; [ $# -ge 2 ] || die "usage: gptimg gen <prompt-file> <out.png> [timeout]"; cmd_gen "$@" ;;
  open)  SID=$(new_session); attach; echo "$SID" ;;
  url)   SID=$(resolve_session); attach; pw 'return state.g.url();' ;;
  shot)  [ $# -ge 2 ] || die "usage: gptimg shot <out.png>"; SID=$(resolve_session); attach
         pw "await state.g.screenshot({path: '$2'}); return 'ok';" >/dev/null; echo "$2" ;;
  reload) SID=$(resolve_session); attach; reload_tab; echo "reloaded" ;;
  reset) rm -f "$STATE"; echo "forgotten" ;;
  *)     sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//' ;;
esac
