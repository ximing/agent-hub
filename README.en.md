<p align="center">
  <img src="assets/branding/agenthub-icon.png" alt="Agent Hub Icon" width="96" height="96" />
</p>

<h1 align="center">Agent Hub</h1>

<p align="center">
  Your personal multi-Mac AI agent asset hub: organize Commands, Skills, Prompts, and Rules in one place and sync them cleanly to the coding CLIs you use.
</p>

<p align="center">
  <a href="README.md">简体中文</a> | <strong>English</strong>
</p>

---

## Introduction

If you use Claude Code, Codex, Grok Build, or Antigravity across multiple Macs and projects, your favorite commands, skill bundles, prompts, and rules quickly scatter across different directories and formats—editing one means forgetting another, and setting up a second Mac means doing it all over again.

**Agent Hub** brings everything into one self-hosted personal hub. Organize and edit assets in a native **macOS app**, or let your AI agents manage them through the **`agent-hub` CLI & management Skill**, then bind assets globally or per project to the CLIs you use.

### What You Can Manage

| Asset Kind | What It Solves | How It Works |
| --- | --- | --- |
| **Command** | Turn repeatable workflows into slash commands you trigger on demand | Deployed as native CLI commands that only run when you explicitly invoke them—never triggered autonomously by the model |
| **Skill** | Keep multi-file skill bundles (`SKILL.md`, scripts, references, resources) intact | Preserves directory layout and executable permissions in each tool's native skill folder |
| **Prompt** | Save, search, and reuse prompt templates | Fill in `{{variable}}` fields and copy in one click inside the app; optionally bind to native template slots (like Codex `/presets`) |
| **Rule** | Share coding guidelines scoped to specific folders or file types | Activates automatically via each CLI's native path-based rule support without touching your global startup instructions |

### Supported Target CLIs

Version 1 focuses on four AI coding **CLIs**:

| Capability | Claude Code CLI | Codex CLI | Grok Build CLI | Antigravity (`agy`) CLI |
| --- | --- | --- | --- | --- |
| Custom `/name` Commands | Supported (`.claude/commands/*.md`) | Arbitrary named files unsupported | Supported (`.grok/commands/*.md`) | Standalone commands unverified |
| User-invoked Prompt Templates | Native command | Supported via `/presets` (slots `0–9`) | Native command | Unverified |
| Skills | Supported | Supported | Supported | Supported |
| Path-Triggered Rules | Supported (`paths` rules) | Unsupported | Unsupported | Documented `glob` (CLI unverified) |

See [Compatibility Matrix](docs/compatibility.md) for full details and exact directory paths.

---

## Philosophy

### 1. Write Once, Sync Cleanly — Never Force Fake Compatibility
Every CLI has different native capabilities. Agent Hub only deploys an asset where a tool genuinely supports it natively. It will never disguise a Skill as a Command, or stuff conditional Rules into `CLAUDE.md` / `AGENTS.md` / `GEMINI.md` as always-on prompts just to tick a checkbox. When a tool doesn't support something, Agent Hub tells you plainly instead of polluting your workspace with hacks.

### 2. Sync Across Macs, Keep Each Mac Light
Your assets and version history live in your own cloud hub, so signing in on another Mac gives you immediate access to everything. Your local machines don't carry a bloated offline library—only the files your CLIs actually read in the folders you choose. And if you go offline, everything already installed keeps working normally.

### 3. Hands Off What Isn't Managed
Your handwritten guidelines and manual tweaks always come first. Background updates never silently overwrite files you edited, and never hijack existing project instruction files. If something changed locally, an automatic update stops and lets you decide. Only `sources install --replace-selected`, or the macOS install sheet switch “覆盖选定目录中已有的 Skill”, overwrites that one selected real skill directory. When you unbind an asset, it cleans up only what it placed and restores your original setup.

### 4. Click When You Want, Delegate to Your Agent When You Prefer
Use the native macOS app whenever you want to browse, edit, fill prompt variables, or map projects visually. When you're already in a terminal or chat session, hand the built-in management Skill to your AI agent so it can search, create, and organize assets through the CLI—both share the exact same live data.

---

## How to Use

> [!NOTE]
> **Current Availability**:
> - Asset management, version history, Prompt variable filling/copying, project bindings, and deployment plan previews are ready to use.
> - The macOS app can install a runtime-verified native Skill onto a chosen agent, globally or in a project, and can update installations it owns while the app is running. Skill bytes live in `~/.agent-hub/skills/<stable-asset-key>/`; agent entries are directory symlinks to that entity. By default it does not take over an unowned file of the same name, and it does not overwrite a target you edited outside the app. The install sheet switch “覆盖选定目录中已有的 Skill” is off by default; turning it on replaces only that one real skill directory and is not used by automatic updates. The CLI equivalent is `sources install --replace-selected`.
> - The compiler gate stays closed for commands, prompts, and rules. `agent-hub deploy apply` has no verified payload and returns `PRECONDITION_FAILED` without writing agent directories.
> - Local macOS builds are currently **unnotarized**. On first launch, Control-click the app in Finder and select **Open**, or allow it in **System Settings → Privacy & Security → Open Anyway**.

### Step 1: Start Your Personal Server

Deploy with the prebuilt Docker image and [`docker-compose.prod.yml`](docker-compose.prod.yml), connected to your PostgreSQL database and private S3 storage:

```bash
cp .env.production.example .env
# Edit .env with your PostgreSQL and S3 settings
docker compose -f docker-compose.prod.yml pull
docker compose -f docker-compose.prod.yml up -d
```

Database migrations run automatically before the API and background worker start. Create your initial account on first setup—see [Running Guide](docs/running.md) for details.

### Step 2: Manage Assets in the macOS App

1. Download the App from [GitHub Releases](https://github.com/ximing/agent-hub/releases?q=app-v): choose `arm64` for Apple Silicon or `x86_64` for Intel (macOS 14+). Open the DMG and drag `AgentHub.app` into Applications. If first launch is blocked, use **System Settings → Privacy & Security → Open Anyway**. These packages use a persistent self-signed certificate; they have no Developer ID signature or notarization. To run from source, see the [Development Guide](docs/development.en.md).
2. Enter your server address in Settings and sign in—your device token is stored securely in the macOS Keychain.
3. Start organizing:
   - **Manage assets**: Create, search, favorite, and edit all four asset kinds, import multi-file Skill packages from disk or GitHub, and keep full version history on every save.
   - **Use Prompts quickly**: Pick any Prompt, fill in its variables, and copy with one click.
   - **Bind globally or per project**: Map local project folders, choose target CLIs and whether to pin a version or follow latest, and preview target paths and impact before applying.

### Step 3: Manage via CLI or Management Skill

**Install the CLI with one command** (macOS 14+, Apple Silicon and Intel; no Swift, Xcode, or Git required):

```bash
curl -fsSL https://github.com/ximing/agent-hub/releases/latest/download/install-cli.sh | bash
```

The installer selects your architecture, downloads a compiled GitHub Release binary, and verifies its SHA-256 and version before installation. Rerun the same command to update to the latest stable release; updates no longer follow `main` commits. The URL becomes available after the first `cli-v0.1.0` release is published.

Run `~/.local/bin/agent-hub --version` immediately after installation. To use `agent-hub` by name, run the PATH line below and add it to `~/.zshrc`:

```bash
export PATH="$HOME/.local/bin:$PATH"
agent-hub --version
agent-hub --help
```

Install a specific version (including an explicit rollback):

```bash
curl -fsSL https://github.com/ximing/agent-hub/releases/latest/download/install-cli.sh | bash -s -- --release 0.1.0
```

The executable is installed to `~/.local/bin/agent-hub`; version metadata and previous binaries are retained in `~/.local/share/agent-hub/cli`. To customize locations, export absolute `AGENT_HUB_CLI_BIN_DIR` and `AGENT_HUB_CLI_STATE_DIR` values before running the pipeline, and keep them consistent on later runs.

With a checkout or a complete management Skill installation, run the bundled script:

```bash
bash skills/agent-hub/scripts/install-cli.sh --check  # 0: current/newer; 10: missing/update needed; other: failure
bash skills/agent-hub/scripts/install-cli.sh --ensure # install/update; never automatically downgrade
```

Network, checksum, or startup failures preserve the previous CLI. Unmanaged executables are not overwritten. Installations from the previous source installer can migrate to releases while retaining their old binaries.

Install the entire `skills/agent-hub/` folder, including `scripts/`. Before each invocation, the management Skill installs or updates the CLI as needed.

**Windows is not currently supported.** The CLI/Core depends on Darwin, macOS Keychain, and macOS filesystem APIs. A Windows port needs platform implementations; WSL cannot run these macOS binaries either. This workflow only publishes macOS assets.

CLI releases use independent `cli-vX.Y.Z` tags. See the [CLI release guide](tools/cli-release/README.md) for the maintainer workflow.

Give [`skills/agent-hub/SKILL.md`](skills/agent-hub/SKILL.md) to your AI agent, or run `agent-hub` directly in your terminal:

```bash
# Provide your personal access token via environment variable (never commit tokens or put them in a Skill)
export AGENT_HUB_TOKEN="<your-pat>"

# View available commands
agent-hub --help

# Search assets (add --json for scripts or agents)
agent-hub assets search --kind skill --q review --json

# Create a new asset
agent-hub assets create --kind prompt --slug ah-review --title "Code Review" --json

# Bind and preview a deployment plan
agent-hub bindings add ... --generation 0 --json
agent-hub deploy plan ... --json > plan.json

# Apply a plan (this command has no verified payload and returns PRECONDITION_FAILED)
agent-hub deploy apply --plan-file plan.json --json
```

See [`skills/agent-hub/SKILL.md`](skills/agent-hub/SKILL.md) for full CLI conventions.

---

## Development & More Documentation

If you want to run from source, explore the architecture and repository structure, run tests, or build Docker / macOS releases, head over to the dedicated developer guide:

- **[Development Guide (`docs/development.en.md`)](docs/development.en.md)** — Architecture, repo layout, local dev setup, test suites, Docker builds, and macOS packaging/notarization

Additional documentation (primarily maintained in Chinese):

- [Product Requirements (PRD)](docs/prd.md)
- [CLI Compatibility Matrix](docs/compatibility.md)
- [Architecture Specification](docs/architecture.md)
- [Deployment Protocol](docs/deployment-protocol.md)
- [Running & Operations Guide](docs/running.md)
- [macOS Release Guide](tools/macos-release/README.md)
- [Documentation Index](docs/README.md)
