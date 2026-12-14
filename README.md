# maki-openspec

`/opsx:*` slash commands for Maki that drive OpenSpec-generated workflow files.

Registers one `/opsx:<id>` command per OpenSpec workflow found in the project,
plus `/opsx:expand` and a plan-mode "create change from this plan" row. Command
ids, descriptions and bodies come from the files OpenSpec wrote, so the set
tracks whatever `openspec update` installed (claude nested or opencode flat
layout) — no config to keep in sync.

## Install

```lua
-- init.lua
maki.pack.add({
  { src = "https://github.com/Truenya/maki-openspec", version = "main" },
})
```

Requires an OpenSpec-managed project. With none, the plugin loads quietly and
registers nothing.

## Source

This is an attribution-bearing fork of the original opsx.lua gist:

- Original source: <https://gist.github.com/jenggo/6ae330b67f252dfa143a512638e6eec6>
- Original author: jenggo

The core discovery, prompt building and deferred registration come from that
gist; this repo packages it as an installable Maki plugin and adds the
`init.lua` entry point.