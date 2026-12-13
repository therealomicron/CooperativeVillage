# GEMINI.md — VillageCoop Project Guide

This document defines the working rules, architecture boundaries, toolchain commands, and quality guardrails for **VillageCoop** in `/home/omicron/Desktop/VillageCoop`.

For full architectural details, read [docs/DESIGN_AND_TECH_SPEC.md](docs/DESIGN_AND_TECH_SPEC.md).

---

## 1. Project Identity & Layout

- **Engine:** Godot 4.8 (`/home/omicron/Desktop/Godot_v4.8-stable_linux.x86_64`)
- **Modules:**
  - `village-core/` — Pure simulation, domain rules, versioned protocol, and hexagonal ports.
  - `village-server/` — Headless server runtime, ENet transport adapter, persistence adapter, pack loader.
  - `village-client/` — Mobile-renderer client (`1080p @ 60 FPS` on Raspberry Pi 5 `arm64` & Linux `x86_64`), prediction/interpolation adapters, controller-first UI, karaoke dialogue presenter.
  - `packs/starter_village/` — Open-source fictional starter Village Pack.
  - `tests/` — Headless unit, protocol, determinism, and pack validation tests.
  - `deploy.sh` & `.env.example` — `.env`-driven build & SSH deployment automation.

---

## 2. Non-Negotiable Architectural Rules

1. **Strict Hexagonal Boundaries:**
   - `village-core/` MUST remain pure and side-effect-free. Never import or call `SceneTree`, `FileAccess`, `DirAccess`, `ENetMultiplayerPeer`, `AudioServer`, `TranslationServer`, or `OS` inside `village-core/`.
   - All external dependencies (clock, RNG, storage, network, collision queries, pack reading) enter `village-core/` exclusively through ports in `village-core/ports/`.
   - Dependencies flow **inward only**: `village-server` -> `village-core` and `village-client` -> `village-core`. Never couple `village-server` and `village-client` to each other.

2. **Map-Agnostic Village Packs & Fictionality:**
   - Never hardcode village names, NPC IDs, quest IDs, dialogue text, or map coordinates inside `village-core/`, `village-server/`, or `village-client/`.
   - `packs/starter_village/` and all core/docs MUST have **zero real-world town references** (only fictional/generic village archetypes).
   - Every pack change affecting gameplay data must keep `pack.json` valid and compatible with server-client SHA-256 pack hash negotiation.

3. **Server Authority, 24/7 World & Netcode Discipline:**
   - The headless server (`village-server`) is the sole authority over world state, player transforms, inventory, quests, and dialogue progression.
   - **Always-On 24/7 Simulation:** The world simulation ticks continuously even when `0` players are connected (`system-of-systems` mechanics: clock, NPC routines, production/economy, events must never depend on player presence to advance).
   - Local player responsiveness uses **client-side prediction + server reconciliation** calling the exact same `village-core` stepper used by the server.
   - Remote players and NPCs use **snapshot interpolation** (`SnapshotJitterBuffer`).
   - All wire packets use the **versioned message protocol** (`protocol_version` header + channel separation: Channel 0 reliable ordered, Channel 1 unreliable sequenced). Never break wire compatibility without bumping/documenting `protocol_version`.

---

## 3. Language, Localization & Karaoke Voice Rules

1. **Code & Documentation Language (`en`):**
   - All GDScript code, class/function/variable names, comments, log messages, CLI flags, tests, and documentation MUST be in **English**.
2. **In-Game Content (`fr` default, full i18n):**
   - Never hardcode user-visible strings (French or English) in `.gd` or `.tscn` files. Always use semantic `TranslationServer` keys (e.g., `UI_MENU_PLAY`, `HUD_PROMPT_INTERACT`).
   - Default shipping locale is **French (`fr`)** in `locales/fr` (`*.po` / `*.csv`) and `packs/<pack_id>/locales/fr/`.
   - Voiced dialogues MUST use locale-aware `packs/<pack_id>/locales/<locale>/dialogue_manifest.json` paired with `.ogg` Vorbis audio in `packs/<pack_id>/audio/<locale>/` and word-level timing cues (`start_ms`, `end_ms`, `char_start`, `char_end`) for real-time **karaoke highlighting** compensated by `AudioServer.get_output_latency()`.
   - Always support graceful fallback to timer-driven text reveal if `.ogg` audio is missing or muted.

---

## 4. Target Hardware, Rendering & Controller-First UI

1. **Renderer & Performance Target:**
   - Use Godot 4.8 **Mobile** renderer (`rendering/renderer/rendering_method="mobile"`).
   - Target **60 FPS @ 1080p (1920×1080)** on **Raspberry Pi 5 (`arm64`, VideoCore VII)** and Linux `x86_64`.
   - Avoid expensive `forward_plus`-only effects (SSAO, SSR, SDFGI, volumetric fog, multi-light shadow maps). Prefer `MultiMeshInstance3D`, texture atlases, baked lighting, and <= 250 draw calls/frame.
2. **Controller-First UI:**
   - Every menu, dialog, inventory grid, and HUD modal MUST be 100% operable with a standard gamepad (`ui_up/down/left/right`, `ui_accept`, `ui_cancel`, `LB/RB`).
   - Explicitly wire `focus_neighbor_*` and call `grab_focus()` when screens open or become visible.
   - Keep text legible at 10-foot TV distance (`>= 24 px` body size at `1080p`) and bind button prompts through `InputGlyphService` rather than hardcoded keyboard hints.

---

## 5. Toolchain & Common Commands

Set `GODOT_BIN=/home/omicron/Desktop/Godot_v4.8-stable_linux.x86_64` (or configure in `.env`).

```bash
# Run headless server locally (once project.godot exists)
/home/omicron/Desktop/Godot_v4.8-stable_linux.x86_64 --headless --path village-server -- --pack starter_village --port 7777

# Run client locally (Mobile renderer)
/home/omicron/Desktop/Godot_v4.8-stable_linux.x86_64 --path village-client -- --connect 127.0.0.1:7777

# Run headless tests
/home/omicron/Desktop/Godot_v4.8-stable_linux.x86_64 --headless --path tests -s run_tests.gd

# Check deployment configuration & SSH targets
./deploy.sh check

# Build and deploy via .env SSH targets
./deploy.sh server
./deploy.sh pi5
./deploy.sh all
```

---

## 6. Deployment & Secrets Hygiene

- Never commit `.env`, SSH private keys, IP addresses, or host credentials.
- Copy `.env.example` to `.env` locally and populate `SERVER_SSH_*`, `PI5_SSH_*`, and optional `LINUX_CLIENT_SSH_*` variables before running `./deploy.sh`.
- `deploy.sh` must remain non-interactive/scriptable and idempotent (`rsync` + `systemd` restart).
