# gpt-image

An agent skill that generates images through the ChatGPT web UI in your own
signed-in Chrome. No OpenAI API key, no per-image billing — it rides your
existing subscription.

For UI mockups, design directions, illustrations, reference frames.

Two files, nothing compiled: [`SKILL.md`](SKILL.md) is what the agent reads,
[`gptimg.sh`](gptimg.sh) is ~240 lines of bash driving the browser. Read both
before you install them — that is the whole thing.

## Install

Paste into Claude Code or Codex:

```
Install the gpt-image skill:
git clone https://github.com/azdaev/gpt-image ~/.claude/skills/gpt-image
mkdir -p ~/.codex/skills && ln -sfn ~/.claude/skills/gpt-image ~/.codex/skills/gpt-image
Then check `playwriter` is on PATH (`npm i -g playwriter` if not) and tell me the result.
```

Or run it yourself — same three lines.

## Requires

- [playwriter](https://github.com/remorses/playwriter) — `npm i -g playwriter`
- Chrome with the playwriter extension — `playwriter browser start`, signed in to chatgpt.com

## Use

The agent picks the skill up on its own ("сгенерируй картинку", "make a mockup").
By hand:

```bash
cat > /tmp/p.txt <<'EOF'
A photorealistic screenshot of a dashboard, 16:10, straight-on, no device frame.
...
EOF
~/.claude/skills/gpt-image/gptimg.sh gen /tmp/p.txt ./out.png
```

Follow-up prompts stay in the same chat, so variants keep context: restate the
scene, change one thing.

`gptimg open | url | shot <png> | reload | reset` for when something goes wrong.

Prompt-writing rules and the failure modes that cost time are in
[SKILL.md](SKILL.md).
