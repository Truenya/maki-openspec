# maki-openspec

**OpenSpec plugin for Maki** — `/opsx:*` slash commands that drive OpenSpec
workflows from inside the Maki terminal coding agent.

Maki specializes in token savings at the TUI/context level; OpenSpec saves
tokens at the architecture level with delta specs. This plugin bridges the two,
so a spec-driven workflow costs less end to end.

## What it does

Registers one `/opsx:<id>` command per OpenSpec workflow found in the project,
plus `/opsx:expand` and a plan-mode "create change from this plan" row.
Command ids, descriptions and bodies come from the files OpenSpec wrote, so the
set tracks whatever `openspec update` installed (claude nested or opencode flat
layout) — no config to keep in sync.

No OpenSpec files in the project → the plugin loads quietly and registers
nothing.

## Install

Add to your Maki `~/.config/maki/init.lua`:

```lua
maki.pack.add({
  { src = "https://github.com/Truenya/maki-openspec", version = "main" },
})
```

Then run `/reload` in Maki. The plugin requires an OpenSpec-managed project
(`openspec init`); with none it registers no commands.

## Why use OpenSpec without Claude Code / Cursor

OpenSpec is not tied to any specific coding agent. Claude Code ship their own
adapter, but Maki reads the very same OpenSpec workflow files (`.claude/` and
`.opencode/` layouts) directly — so you can move off Claude Pro/Max or Cursor
subscription limits without giving up speculative delta specs, `as-requested`
scope and per-change validation.

## Source

Attribution-bearing fork of the original opsx.lua gist:

- Original source: <https://gist.github.com/jenggo/6ae330b67f252dfa143a512638e6eec6>
- Original author: jenggo

The core discovery, prompt building and deferred registration come from that
gist; this repo packages it as an installable Maki Lua plugin and adds the
`plugin/opsx.lua` entry point.