# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Overview

A single-file SourceMod plugin (`addons/sourcemod/scripting/l4d_boomer_titan.sp`, laid out like the server's `addons/` tree) for Left 4 Dead. It runs on our L4D2 dedicated server, but it only uses the boomer, commons and engine features L4D1 also has, so it carries the `l4d_` prefix (not yet tested on L4D1). Boomers (bot or player) kill common infected with right-click; each kill is a stack, and when the boomer dies he releases one common per stack where he died. Only needs `sdktools` and `sdkhooks` (no left4dhooks).

## Build

```sh
./build.sh --no-push   # compile only, into addons/sourcemod/plugins/ (*.smx is gitignored)
./build.sh --no-reload # compile and install into the server's plugins/
./build.sh             # compile, install and reload on the live server
```

`build.sh` uses the SourceMod compiler and includes from the local L4D2 server at `~/left4dead2/left4dead2/addons/sourcemod`. It chooses `spcomp` or `spcomp64` to match `srcds_linux` (the server is currently 32-bit). A plain `./build.sh` installs into the live server and sends `sm plugins reload l4d_boomer_titan` to its `left4dead2` screen session, so use `--no-push` just to check that it compiles.

Because the name has no `l4d2_` prefix, `build.sh` pushes to and reloads on **both** the L4D2 server
(`left4dead2`) and the L4D server (`left4dead`). It always compiles with the L4D2 server's compiler and
includes. `SERVER_SM=/path/to/addons/sourcemod` pushes to that one server only; `SERVER_SCREEN=name`
names its screen session.

Reload only works once the server has loaded the plugin; the first time it needs `sm plugins load l4d_boomer_titan` or a map change.

There is no test suite. Testing happens in-game after `sm plugins reload l4d_boomer_titan`: set `boomer_titan_debug 1` to log each kill, stack count and release to the server console.

## How it works

- **Swing detection** (`OnPlayerRunCmd`): when a live, non-ghost boomer holds `IN_ATTACK2`, a kill swing happens only on the tick the claw actually swings. `OnPlayerRunCmd` runs before the weapon thinks, so if the active weapon's `m_flNextSecondaryAttack` has passed, the claw swings this tick. `boomer_titan_cooldown` (tracked in `g_fNextSwing`) is an extra minimum on top. Not yet confirmed in game that the boomer claw uses `m_flNextSecondaryAttack`; if it doesn't, the cooldown alone governs the rate.
- **Hit selection** (`SwingAtCommons`): every living `infected` entity within `boomer_titan_range` of the eyes and inside the `boomer_titan_cone` half-angle, with a clear line of sight (`CanSee`: world/props block, players/commons/witches don't), is sorted by distance; the closest `boomer_titan_kills_per_swing` are killed.
- **Killing** (`KillCommon`): lethal `SDKHooks_TakeDamage` with the boomer as attacker; if the common survives (the game may ignore infected-on-infected damage), it retries from the world (attacker 0). A kill counts only if `m_iHealth <= 0` or the entity is gone afterward.
- **Healing**: `SwingAtCommons` also returns (by reference) the total health the killed commons had just before dying; the boomer gains `boomer_titan_health_percent` of it via `SetEntityHealth`, uncapped (can exceed max health). Don't write `m_iMaxHealth` — in the sibling `l4d2_boomer_birth` plugin that caused huge health.
- **Stacks** live in `g_iStacks[client]` and are reset by `ResetClient` on death (after reading them), disconnect (bot slots are reused), round start and map start.
- **Release** (`player_death` → 0.2s `DataTimer` → `Timer_Release`): spawns `min(stacks, boomer_titan_max_spawn)` commons via `CreateEntityByName("infected")` in rings (8, 16, 24… per ring, 35 units apart, starting at 40), each spot pulled back 16 units from any wall by `ClampToOpenSpace`. The release is announced in chat with `CHAT_TAG`, the same colour codes as the sibling `l4d2_boomer_birth` / `l4d2_kf_perks` plugins.

## Conventions

- File and config names carry the game prefix (`l4d_boomer_titan`: `l4d_` because nothing it uses is L4D2-only; keep it that way or rename to `l4d2_`); ConVars do not (`boomer_titan_*`).
- Bump `version` in `myinfo` with each change.
- When adding or changing a ConVar, update the header comment in the `.sp` file. `AutoExecConfig` writes `cfg/sourcemod/l4d_boomer_titan.cfg` only on first load, so an existing server config won't pick up new defaults.
