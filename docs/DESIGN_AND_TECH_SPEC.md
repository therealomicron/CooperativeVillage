# VillageCoop — Design & Technical Specification

> **Status:** Foundation Architecture (v1.0)
> **Engine:** Godot 4.8 (`/home/omicron/Desktop/Godot_v4.8-stable_linux.x86_64`)
> **License / Model:** Open-source, map-agnostic Village Pack architecture

---

## 1. Vision & Core Principles

**VillageCoop** is an open-source, cooperative multiplayer village-life simulation built on Godot 4.8. Players explore a cozy shared village, converse with voiced NPCs, complete cooperative tasks, and advance daily village rhythms together across local or remote networks.

### 1.1 Non-Negotiable Architectural Pillars

1. **Map-Agnostic Village Pack Architecture:** The core engine, server, and client contain **zero hardcoded town layouts, NPCs, quests, or real-world town references**. All maps, characters, scripts, translations, and audio live inside pluggable Village Packs (starting with `packs/starter_village`, a purely fictional, generic village).
2. **Hexagonal Architecture (Ports & Adapters):** Pure simulation logic (`village-core`) is strictly decoupled from Godot scene trees, network peers, and filesystem/database persistence.
3. **Server-Authoritative Persistent World (24/7 System of Systems):** The headless server owns truth and runs an **always-on, 24/7 simulation** that keeps ticking even when `0` players are connected. Village subsystems (day/night & weather clock, autonomous NPC schedules, crafting/production timers, economy/inventory stocks, world events) interact as decoupled domain systems inside `village-core`, and clients run **client-side prediction** + **snapshot interpolation** over a **versioned message protocol**.
4. **English Engineering, French-First Content, Full i18n:** All source code, identifiers, comments, logs, and technical docs are in **English (`en`)**. In-game content defaults to **French (`fr`)**, backed by `TranslationServer` keys and locale-aware `dialogue_manifest.json` + `.ogg` voice files for real-time **karaoke word highlighting**.
5. **Target Hardware & Ergonomics:**
   - **Renderer:** Godot 4.8 **Mobile** renderer (`rendering/renderer/rendering_method="mobile"`).
   - **Performance Target:** Locked **60 FPS @ 1080p (1920×1080)** on **Raspberry Pi 5 (`arm64`)** and Linux `x86_64`.
   - **Server:** Headless Linux `x86_64` (and `arm64`-capable) dedicated server.
   - **UX:** **Controller-first UI** from boot to gameplay, with full keyboard/mouse parity.

---

## 2. Repository & Module Topology

The repository is structured into four primary workspaces so boundaries remain enforceable by directory and static/lint checks:

```text
VillageCoop/
├── docs/
│   └── DESIGN_AND_TECH_SPEC.md
├── village-core/                  # Pure domain & application logic (no UI, no direct I/O)
│   ├── domain/                    # Entities, value objects, deterministic rules
│   ├── simulation/                # Fixed-tick world & movement steppers
│   ├── protocol/                  # Versioned wire messages, codecs, schema validators
│   └── ports/                     # Abstract interfaces (inbound & outbound ports)
├── village-server/                # Headless authoritative server + adapters
│   ├── adapters/
│   │   ├── network/               # ENet/UDP transport adapter
│   │   ├── persistence/           # Atomic JSON/SQLite world & player save adapter
│   │   └── pack_loader/           # Server-side pack validation & data loader
│   ├── runtime/                   # Server loop, tick scheduler, RCON/CLI admin
│   └── project.godot              # Headless server entry project (or shared profile)
├── village-client/                # Godot 4.8 Mobile-renderer client + adapters
│   ├── adapters/
│   │   ├── network/               # Client transport, prediction & snapshot interpolator
│   │   ├── presentation/          # 3D/2D scene binder, NPC/player visualizers
│   │   ├── audio/                 # Karaoke dialogue player & latency compensator
│   │   └── input/                 # Controller-first input sampler & glyph mapper
│   ├── ui/                        # Focus-managed menus, HUD, karaoke dialogue box
│   └── project.godot              # Client entry project (Mobile renderer, 1080p)
├── packs/
│   └── starter_village/           # Open-source fictional starter pack (zero real-world refs)
│       ├── pack.json              # Pack manifest & compatibility metadata
│       ├── scenes/                # Village map scenes, collision, navmesh, spawn markers
│       ├── data/                  # NPCs, schedules, items, quests, world flags
│       ├── locales/
│       │   └── fr/                # fr.po / fr.csv + dialogue_manifest.json
│       └── audio/
│           └── fr/                # Ogg Vorbis (.ogg) voice lines keyed by line_id
├── tests/                         # Unit, determinism, protocol, and integration suites
├── GEMINI.md                      # AI/developer workflow & rules
├── deploy.sh                      # .env-driven build & SSH deployment script
└── .env.example                   # Template for SSH hosts, paths, and Godot binary
```

> **Note on Godot Project Sharing:** `village-core` and `packs/` can be mounted into `village-server` and `village-client` via symlinks, `res://` shared mount paths, or a unified root `project.godot` with feature-tag export presets (`server` vs `client`). Regardless of packaging, dependency direction **must strictly point inward** toward `village-core`.

---

## 3. Hexagonal Architecture (Ports & Adapters)

```text
                    +---------------------------------------+
                    |          Driving Adapters             |
                    |  Client Input / Server Net Recv / CLI |
                    +-------------------+-------------------+
                                        |
                                        v
+-------------------+     +---------------------------+     +---------------------+
|   Pack Loader     | --> |      Inbound Ports        |     |   Outbound Ports    |
|  (IPackDataSource)|     | ISimulationCommandHandler |     |  IWorldRepository   |
+-------------------+     |      ITickDriver          |     | ISnapshotBroadcast  |
                          +-------------+-------------+     |  IClock / IRng      |
                                        |                   +----------+----------+
                                        v                              |
                          +---------------------------+                v
                          |       village-core        |     +---------------------+
                          |  Pure Simulation & Rules  |     |   Driven Adapters   |
                          |  MovementCore, Quests,    |     | SQLite/JSON Storage |
                          |  DialogueState, Protocol  |     | ENet Peer, Audio    |
                          +---------------------------+     +---------------------+
```

### 3.1 Rules of the Core (`village-core`)
- **Zero Side Effects:** `village-core` classes never call `SceneTree`, `FileAccess`, `DirAccess`, `ENetMultiplayerPeer`, `OS`, or `TranslationServer` directly.
- **Deterministic Simulation:** Movement, timers, day/night cycles, and NPC state machines accept explicit `dt: float` (fixed tick step) and an injected `IRng` seed. Given the same initial snapshot and sequence of `ClientInputFrame`s, `village-core` produces bit-identical (or tolerance-identical) outputs on both `x86_64` and `arm64`.
- **Shared Kinematics:** Both client prediction and server authority call the exact same `MovementCore.step(player_state, input_frame, collision_port, dt)` function.

### 3.2 Core Ports
- **Inbound Ports:**
  - `ISimulationCommandHandler`: `submit_input(peer_id, input_frame)`, `request_interact(peer_id, target_id)`, `select_dialogue_choice(peer_id, choice_id)`, `apply_pack_action(action)`.
  - `ITickDriver`: `step_simulation(tick: int, fixed_dt: float) -> TickResult`.
- **Outbound Ports:**
  - `IPackDataSource`: Reads validated `PackManifest`, spawn points, navigation/collision descriptors, NPC schedules, quest graphs, and dialogue metadata.
  - `IWorldStateRepository`: Loads and atomically persists `WorldSaveSnapshot` (day/time, cooperative quest progress, village flags, player inventories/positions).
  - `INetworkTransport`: Sends reliable RPCs and unreliable sequenced packets without exposing ENet internals to the core.
  - `ICollisionQueryPort`: Abstracts raycasts/sweeps (`move_and_collide` adapter backed by Godot Physics or lightweight analytical shapes on the server).

---

## 4. Village Pack Architecture (`packs/starter_village`)

Packs make **VillageCoop** completely map-agnostic. Installing a new village requires dropping a valid pack folder (or `.pck`) into `packs/` and selecting `--pack <pack_id>` on the server.

### 4.1 Fictional & Generic Setting Policy
- **Zero real-world town references:** `packs/starter_village` represents a purely fictional, cozy pastoral village (e.g., generic identifiers such as `starter_village`, `place_du_marche`, `boulangerie`, `atelier`, `mairie`, `ferme`, `moulin`).
- Never reference real municipalities, landmarks, postal codes, or real people.

### 4.2 `pack.json` Manifest Schema (v1)

```json
{
  "schema_version": 1,
  "pack_id": "starter_village",
  "version": "0.1.0",
  "default_locale": "fr",
  "supported_locales": ["fr"],
  "min_protocol_version": 1,
  "entry_scene": "scenes/village_main.tscn",
  "navmesh_resource": "scenes/village_navmesh.tres",
  "spawn_points": {
    "default": { "position": [0.0, 0.0, 0.0], "yaw": 0.0 },
    "coop_slots": [
      { "position": [-1.5, 0.0, 2.0], "yaw": 0.0 },
      { "position": [1.5, 0.0, 2.0], "yaw": 0.0 },
      { "position": [-3.0, 0.0, 3.0], "yaw": 0.0 },
      { "position": [3.0, 0.0, 3.0], "yaw": 0.0 }
    ]
  },
  "registries": {
    "npcs": "data/npcs.json",
    "items": "data/items.json",
    "quests": "data/quests.json",
    "interactables": "data/interactables.json"
  },
  "locales": {
    "fr": {
      "strings": "locales/fr/strings.po",
      "dialogue_manifest": "locales/fr/dialogue_manifest.json",
      "audio_root": "audio/fr"
    }
  }
}
```

### 4.3 Content Hash Verification
At server startup, `PackLoader` computes a deterministic SHA-256 digest over `pack.json` and all `data/` + `locales/*/dialogue_manifest.json` + scene collision checksums. Clients receive `(pack_id, pack_version, pack_hash)` during handshake and reject connections with a translated error (`ERR_PACK_VERSION_MISMATCH`) if out of sync.

---

## 5. Multiplayer Simulation & Versioned Protocol

### 5.1 Simulation Rates & Budgets
| Parameter | Value | Rationale |
|---|---|---|
| Authoritative Server Tick (`SERVER_TICK_HZ`) | `30 Hz` (`33.33 ms`) | Low CPU overhead for headless server & Pi 5 clients while keeping movement crisp |
| Client Render & Input Sample Rate | `60 Hz` (`16.67 ms`) | Locked 60 FPS @ 1080p on Pi 5; inputs sampled per frame and batched or stamped |
| Snapshot Broadcast Rate | `20 Hz` or `30 Hz` | Configurable; `30 Hz` default on LAN, `20 Hz` WAN mode |
| Snapshot Interpolation Delay | `100 ms` (adaptive `66–150 ms`) | Buffers 2–3 snapshots to absorb Wi-Fi/WAN jitter |
| Max Extrapolation Window | `150 ms` | Prevents runaway ghosting on packet loss |
| Reconcile Soft Threshold | `0.02 m` | Smooth exponential visual correction (`error_offset`) |
| Reconcile Hard Snap Threshold | `1.50 m` | Immediate snap on major desync/teleport |

### 5.2 Transport Channels (ENet / UDP)
- **Channel 0 — Reliable Ordered:** Handshake, pack hash negotiation, player join/leave, dialogue state changes, quest/inventory transactions, time-sync control.
- **Channel 1 — Unreliable Sequenced:** `ClientInputFrame` (client -> server) and `WorldSnapshot` (server -> client). Stale out-of-order packets (`seq <= last_seq`) are dropped immediately.

### 5.3 Versioned Message Protocol

Every packet begins with a fixed header:

| Field | Type | Description |
|---|---|---|
| `protocol_version` | `uint16` | Current wire version (`1`). Mismatches trigger `REJECT` with `ERR_PROTOCOL_MISMATCH`. |
| `msg_type` | `uint8` | Enumerated message identifier (`0x01`–`0xFF`). |
| `sequence` | `uint32` | Monotonic per-channel sequence number. |
| `ack_sequence` | `uint32` | Latest sequence received from peer. |

#### Core Message Types (`PROTOCOL_VERSION = 1`)
- `0x01 CLIENT_HELLO`: `{ protocol_version, min_protocol_version, client_build, preferred_locale, pack_id, pack_hash, player_profile }`
- `0x02 SERVER_WELCOME`: `{ protocol_version, assigned_peer_id, server_tick, tick_hz, pack_id, pack_hash, initial_world_snapshot }`
- `0x03 SERVER_REJECT`: `{ reason_key, server_protocol_version, expected_pack_id, expected_pack_hash }`
- `0x04 TIME_SYNC_REQ` / `0x05 TIME_SYNC_RESP`: `{ client_send_ms, server_recv_ms, server_send_ms }` (RTT & clock offset estimation)
- `0x10 CLIENT_INPUT_FRAME`: `{ input_seq, client_tick, move_vec: Vector2, look_yaw: float, action_flags: uint16, dt: float }` (includes redundant last 2 input frames to mask single-packet loss)
- `0x11 WORLD_SNAPSHOT`: `{ server_tick, server_time_ms, ack_input_seqs: Map<peer_id, uint32>, players: Array<PlayerSnap>, npcs: Array<NpcSnap>, world_clock_sec: float }`
- `0x20 INTERACT_REQ` / `0x21 INTERACT_ACK`: Player-initiated interaction validated server-side for range, line-of-sight, and state lock.
- `0x22 DIALOGUE_EVENT`: `{ event_type (START/ADVANCE/CHOICE/END), conversation_id, node_id, line_id, speaker_id, choice_index }`
- `0x23 QUEST_STATE_SYNC`: Authoritative quest & inventory delta updates.

### 5.4 Client-Side Prediction & Reconciliation Loop
1. **Predict:** Client captures controller input (`move_vec`, `action_flags`), assigns `input_seq += 1`, records `{ input_seq, input_frame, predicted_state }` into a ring buffer (`PendingInputBuffer`, capacity 128), and calls `MovementCore.step()`.
2. **Send:** Client transmits `CLIENT_INPUT_FRAME` (with 2 redundant prior frames) on Channel 1.
3. **Authorize:** Server drains input queue, clamps `move_vec.length() <= 1.0` and `dt` within `[0.008, 0.05]`, steps `MovementCore`, and writes authoritative state + `last_processed_input_seq` into `WORLD_SNAPSHOT`.
4. **Reconcile:** Client receives snapshot for `ack_seq`. All entries with `input_seq <= ack_seq` are discarded. Client compares authoritative `pos/vel` with stored `predicted_state` at `ack_seq`:
   - If `distance <= 0.02 m`: no correction.
   - If `0.02 m < distance <= 1.50 m`: rewind to server state, replay remaining buffered inputs `> ack_seq`, and decay visual `render_error_offset` smoothly over `~100 ms`.
   - If `distance > 1.50 m`: hard snap and clear error offset.

### 5.5 Snapshot Interpolation (Remote Entities)
- Remote players and NPCs are **never predicted via input replay**; they are interpolated inside `SnapshotJitterBuffer`.
- Target render clock: `render_time_ms = estimated_server_time_ms - INTERP_DELAY_MS`.
- Find bracketing snapshots `S0.time <= render_time_ms <= S1.time`, compute `alpha = (render_time_ms - S0.time) / (S1.time - S0.time)`, and interpolate position (`lerp`), yaw (`lerp_angle`), and animation locomotion blend.

### 5.6 Always-On 24/7 Persistent World & System-of-Systems Loop
- **Continuous Ticking (`0` Players Allowed):** `village-server` never pauses the world simulation when the server is empty. `ITickDriver.step_simulation(tick, fixed_dt)` runs 24/7 so NPC schedules, resource/production cycles, weather/day-night progression, and emergent village events keep unfolding independently of player presence.
- **System-of-Systems Decoupling:** Each world mechanic (clock/weather, NPC needs & schedules, shops/crafting queues, quests/events) lives as an independent pure system in `village-core` communicating through shared `VillageWorldState` and domain events—never checking "is a player nearby/online" before updating world state.
- **Empty-Server Optimization & Persistence:** When `connected_peers == 0`, `village-server` skips `WORLD_SNAPSHOT` serialization/broadcasting and player kinematics while continuing world-system ticks and periodic atomic autosaves via `IWorldStateRepository` (plus graceful save on `SIGTERM`).

---

## 6. Localization (`fr` Default, Full i18n) & Karaoke Voice System

### 6.1 Code vs. Content Language Separation
- **Engineering Artifacts (100% English):** GDScript files, class/method/variable names, comments, commit messages, CLI flags, protocol fields, and docs.
- **In-Game Content (Default `fr`, Future Multi-Locale):**
  - UI strings use semantic `TranslationServer` keys (e.g., `UI_MAIN_PLAY`, `UI_CONNECTING`, `HUD_INTERACT_TALK`, `ERR_PACK_VERSION_MISMATCH`).
  - Default shipping translations live in `village-client/locales/fr.po` (engine UI) and `packs/<pack_id>/locales/fr/strings.po` (pack UI/items/quests/NPC names).
  - Switching locale via `TranslationServer.set_locale(code)` automatically switches both UI labels and active pack dialogue directory (`locales/<code>/dialogue_manifest.json` + `audio/<code>/`), falling back to `pack.default_locale` (`fr`) if a line lacks audio in a secondary locale.

### 6.2 `dialogue_manifest.json` & `.ogg` Karaoke Highlighting

Each locale in a pack provides `locales/<locale>/dialogue_manifest.json`:

```json
{
  "schema_version": 1,
  "pack_id": "starter_village",
  "locale": "fr",
  "lines": {
    "dlg_baker_morning_01": {
      "speaker_id": "npc_baker",
      "speaker_name_key": "NPC_BAKER_NAME",
      "text": "Bonjour voisin ! Le pain chaud sort tout juste du four.",
      "audio": "audio/fr/baker/dlg_baker_morning_01.ogg",
      "duration_ms": 3420,
      "cues": [
        { "start_ms": 0,    "end_ms": 420,  "char_start": 0,  "char_end": 7,  "word": "Bonjour" },
        { "start_ms": 430,  "end_ms": 880,  "char_start": 8,  "char_end": 14, "word": "voisin" },
        { "start_ms": 1100, "end_ms": 1240, "char_start": 17, "char_end": 19, "word": "Le" },
        { "start_ms": 1240, "end_ms": 1600, "char_start": 20, "char_end": 24, "word": "pain" },
        { "start_ms": 1600, "end_ms": 1980, "char_start": 25, "char_end": 30, "word": "chaud" },
        { "start_ms": 1980, "end_ms": 2320, "char_start": 31, "char_end": 35, "word": "sort" },
        { "start_ms": 2320, "end_ms": 2560, "char_start": 36, "char_end": 40, "word": "tout" },
        { "start_ms": 2560, "end_ms": 2880, "char_start": 41, "char_end": 46, "word": "juste" },
        { "start_ms": 2880, "end_ms": 3050, "char_start": 47, "char_end": 49, "word": "du" },
        { "start_ms": 3050, "end_ms": 3420, "char_start": 50, "char_end": 54, "word": "four" }
      ]
    }
  }
}
```

#### Karaoke Playback Timing Rules
1. `AudioStreamPlayer` loads the `.ogg` (Ogg Vorbis) file via `ResourceLoader` / `AudioStreamOggVorbis.load_from_file()` for external packs.
2. Each frame in `_process()`, the `KaraokeDialoguePresenter` computes audio clock:
   ```gdscript
   var playhead_ms: float = (
       audio_player.get_playback_position()
       + AudioServer.get_time_since_last_mix()
       - AudioServer.get_output_latency()
   ) * 1000.0
   ```
3. Binary search over `cues` finds the active word index `i` (`cues[i].start_ms <= playhead_ms <= cues[i].end_ms`).
4. A `RichTextLabel` (with `bbcode_enabled = true`) renders already-spoken characters in `spoken_color`, the active word (`char_start..char_end`) in high-contrast `highlight_color` (plus subtle scale/bold), and upcoming text in `unspoken_color`.
5. **Graceful Degradation:** If `.ogg` is missing or audio output is disabled/muted, a deterministic text-timer fallback advances cues at `~14 chars/sec` so dialogues never soft-lock.

---

## 7. Target Hardware, Performance & Controller-First UI

### 7.1 Godot 4.8 Configuration & Hardware Targets
- **Engine Binary:** `/home/omicron/Desktop/Godot_v4.8-stable_linux.x86_64`
- **Client Platforms:**
  - **Raspberry Pi 5 (`linuxbsd`, `arm64`)**: 60 FPS @ 1920×1080 (`Mobile` renderer, Vulkan/V3DV).
  - **Linux Desktop (`linuxbsd`, `x86_64`)**: 60+ FPS @ 1920×1080 (`Mobile` renderer).
- **Server Platform:**
  - **Linux (`linuxbsd`, `x86_64` headless)**: `--headless` mode with rendering/audio disabled (`Dummy` audio driver, zero GPU dependency).

### 7.2 Raspberry Pi 5 (60 FPS @ 1080p) Rendering Budget
- **Renderer:** `rendering/renderer/rendering_method="mobile"` (Forward Mobile pipeline; avoid `forward_plus` cluster overhead).
- **Frame Time Budget:** `<= 16.6 ms` total (`<= 8 ms` CPU simulation/scene + `<= 10 ms` GPU on VideoCore VII).
- **Hard Guardrails:**
  - Maximum **150–250 draw calls** per frame (use `MultiMeshInstance3D` for grass/fences/trees, texture atlases, and static mesh merging).
  - **Lighting:** 1 directional sun light with `directional_shadow/mode` set to `2 Splits` (or `Orthogonal`), shadow atlas `2048` max; no real-time shadow-casting point lights (use baked lightmaps / vertex lighting + decal blob shadows).
  - **Post-Processing:** No SSAO, no SSR, no SDFGI, no volumetric fog; optional lightweight ACES tonemapping and toggleable FSR 1.0 (`scaling_3d_mode=1`, `scaling_3d_scale=0.85`) as a safety valve for heavy community packs.
  - **Textures:** VRAM-compressed (`ETC2` / `BPTC` as appropriate for arm64/x86_64) capped at `1024×1024` for props and `2048×2048` for terrain atlases.

### 7.3 Controller-First UI Architecture
- **100% Gamepad Navigable:** Every interactive `Control` defines explicit `focus_neighbor_*` paths or sits inside `GridContainer`/`VBoxContainer` focus groups. Every screen assigns an initial focus target on `visibility_changed` / `enter_tree`.
- **Unified Input Map (`project.godot`):**
  - Gameplay: `move_left/right/up/down` (Left Stick + D-Pad + WASD), `camera_yaw/pitch` (Right Stick + Mouse optional), `interact` (`A` / Cross / `E`), `cancel_back` (`B` / Circle / `Escape`), `sprint` (`LB` / `Shift`), `open_inventory` (`Y` / Triangle / `Tab`), `open_pause` (`Start` / `Escape`).
  - UI: `ui_accept`, `ui_cancel`, `ui_tab_prev` (`LB`), `ui_tab_next` (`RB`).
- **Dynamic Prompt Glyphs:** `InputGlyphService` tracks the most recent input device (`joypad_xbox`, `joypad_ps`, `joypad_nintendo`, `keyboard`) and swaps inline action icons automatically.
- **10-Foot Readability:** Minimum body font size `24 px` at `1080p` (`canvas_items` stretch mode, `expand` aspect), high-contrast focus ring (`>= 3 px`) with animated pulse.

---

## 8. Deployment & Operations

Builds and deployments are automated via [`deploy.sh`](../deploy.sh), configured strictly through a local `.env` file (copied from [`.env.example`](../.env.example), never committed).

- **Export Presets (`export_presets.cfg`):**
  - `Linux_x86_64_Server` (headless / dedicated server flag, stripped client-only shaders/audio where safe)
  - `Linux_arm64_Pi5` (Raspberry Pi 5 client build)
  - `Linux_x86_64_Client` (Linux desktop client build)
- **SSH Deployment Flow:**
  - `deploy.sh` builds artifacts locally with `/home/omicron/Desktop/Godot_v4.8-stable_linux.x86_64 --headless --export-release ...`, syncs binaries and `packs/` via `rsync -avz` over SSH to configured targets, and restarts the server systemd unit.

---

## 9. Testing & Verification Strategy

1. **Pure Core Tests (`tests/core/`):** Run headless (`godot --headless -s ...`) without graphics; verify deterministic `MovementCore.step`, protocol encode/decode roundtrips, version mismatch rejection, and `pack.json` + `dialogue_manifest.json` schema validation.
2. **Multiplayer Loopback Tests (`tests/net/`):** Spawn headless server + 2 simulated clients in loopback; test client-side prediction reconciliation under artificial latency/packet loss (`100 ms`, `5%` drop) and remote snapshot interpolation smoothness.
3. **Content & i18n Validation (`tests/packs/`):** CI check verifying:
   - Zero untranslated hardcoded UI strings.
   - Every `line_id` in `dialogue_manifest.json` resolves to an existing `.ogg` file with monotonic non-overlapping `cues` within `duration_ms`.
   - Zero real-world town references in `packs/starter_village`.
4. **Pi 5 Benchmark Profile:** Automated camera flythrough in `starter_village` asserting `>= 60 FPS` (`frame_time_ms <= 16.6`) at `1920×1080` using the Mobile renderer.
