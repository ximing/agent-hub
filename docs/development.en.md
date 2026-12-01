# Development Guide

[简体中文](development.md) | **English** · [Back to README](../README.en.md)

This guide covers Agent Hub's architecture, repository layout, prerequisites, local development workflow, test suites, container builds, and macOS packaging/release tooling.

---

## Architecture

```mermaid
flowchart LR
    UI["SwiftUI macOS App"] --> API["Fastify 5 API"]
    AG["Target AI Agents"] --> SK["agent-hub Management Skill"]
    SK --> CLI["agent-hub Swift CLI"]
    CLI --> API
    API --> DB[("PostgreSQL 16")]
    API -->|"Transactional enqueue"| JOBS[("PG Jobs Queue")]
    JOBS --> WORKER["Standalone Node Worker"]
    WORKER --> CP["@agent-hub/compiler"]
    CP --> S3[("Private S3 Bucket")]
    UI --> CORE["AgentHubCore / FileBackend"]
    CLI --> CORE
    CORE -->|"Plan verification & receipts"| API
    CORE -->|"Short-lived presigned URL"| S3
    CORE --> FILES["Native CLI Directories"]
    CORE --> STATE["Minimal Manifest / Baselines / Journal"]
```

---

## Repository Structure

```text
agent-hub/
├── apps/
│   ├── macos/                  # Native SwiftUI macOS app (SwiftPM + Xcode project)
│   └── server/                 # Node 22 + Fastify 5 + Drizzle/PG + S3 API server & worker
├── packages/
│   ├── dto/                    # @agent-hub/dto: Zod schemas & shared TypeScript types
│   └── compiler/               # @agent-hub/compiler: capability gate & deterministic compiler
├── swift/
│   ├── AgentHubContract/       # Swift Codable contract models (shared fixtures with TS DTO)
│   ├── FileBackend/            # Anchored fd, atomic preservation, hashing & recovery primitives
│   ├── AgentHubCore/           # API client, Keychain credentials, Skill parser, deployment core
│   └── AgentHubCLI/            # `agent-hub` CLI executable (swift-argument-parser)
├── skills/
│   └── agent-hub/SKILL.md      # Management Skill enabling agents to operate `agent-hub` CLI
├── tools/
│   └── macos-release/          # Xcode archive, signing, export, notarization & verification CLI
├── tests/fixtures/             # Cross-language TS/Swift contract fixtures & CLI probe templates
├── assets/branding/            # App icon & branding assets
├── docs/                       # PRD, architecture, compatibility, protocol & validation docs
└── docker-compose.prod.yml     # Production Compose stack (migrate / server / worker)
```

---

## Prerequisites

| Component | Requirement |
| --- | --- |
| **Node.js** | `22.22.1` (see [`.node-version`](../.node-version), engines `>=22 <23`) |
| **pnpm** | `10.30.3` |
| **Database & Storage** | PostgreSQL 16+ and an S3-compatible private object store |
| **macOS App & Swift Packages** | macOS 14.0+, Swift 6 / Xcode `26.1.1` (see [`.xcode-version`](../.xcode-version)) |
| **Release Tooling (Optional)** | Python 3.9+ (standard library only) |

---

## Local Development

### 1. Run the Local Server

The local API reads `apps/server/.env` (under `NODE_ENV=development` it checks `apps/server/.env.development` first; it never reads the repo-root `.env`). Do not point development/test environments at production databases or buckets.

```bash
# Install dependencies (ensure Node 22.22.1 is active, e.g. via fnm / nvm)
pnpm install --frozen-lockfile

# Copy and fill local environment variables
cp apps/server/.env.example apps/server/.env

# Build workspace packages imported by the server
pnpm --filter @agent-hub/dto build
pnpm --filter @agent-hub/compiler build

# Run database migrations
pnpm --filter @agent-hub/server migrate

# Initialize the personal account (set INIT_ACCOUNT_DISPLAY_NAME and >=8-char INIT_ACCOUNT_PASSWORD in .env)
pnpm --filter @agent-hub/server init-account

# Start the API server (listens on 127.0.0.1:3040 by default)
pnpm --filter @agent-hub/server dev
```

In a separate terminal, run the background worker:

```bash
pnpm --filter @agent-hub/server worker
```

### 2. Run the macOS App

```bash
# Connects to http://127.0.0.1:3040 by default; override with AGENT_HUB_BASE_URL
AGENT_HUB_BASE_URL=http://127.0.0.1:3040 swift run --package-path apps/macos
```

You can also open `apps/macos/AgentHub.xcodeproj` in Xcode and build/run the `AgentHubMac` scheme (Debug identity: `com.ximing.agenthub.dev` / `AgentHubDev.app`; Release identity: `com.ximing.agenthub` / `AgentHub.app`).

### 3. Run the Swift CLI

```bash
swift run --package-path swift/AgentHubCLI agent-hub --help
```

Command compatibility and exit codes are in [CLI](cli.md).

---

## Testing

### TypeScript (DTO / Compiler / Server)

```bash
# DTO & Compiler
pnpm --filter @agent-hub/dto typecheck && pnpm --filter @agent-hub/dto test
pnpm --filter @agent-hub/compiler typecheck && pnpm --filter @agent-hub/compiler test

# Server (reads apps/server/.env.test under NODE_ENV=test; requires reachable PostgreSQL)
pnpm --filter @agent-hub/dto build && pnpm --filter @agent-hub/compiler build
pnpm --filter @agent-hub/server typecheck
pnpm --filter @agent-hub/server test
```

> [!NOTE]
> `apps/server/src/test/upload.integration.test.ts` contacts the `agent-hub-test` S3 bucket. Exclude this file when running without test S3 credentials (see [`.github/workflows/ci.yml`](../.github/workflows/ci.yml)).

### Swift Packages & macOS App

```bash
swift test --package-path swift/AgentHubContract
swift test --package-path swift/FileBackend
swift test --package-path swift/AgentHubCore
swift test --package-path swift/AgentHubCLI
swift test --package-path apps/macos
```

### macOS Release Script Tests

```bash
python3 -m unittest discover -s tools/macos-release -p 'test_*.py' -v
```

---

## Container Builds & Production Release

Pushes to `main` or `v*.*.*` tags trigger [`.github/workflows/docker-build.yml`](../.github/workflows/docker-build.yml), which builds a `linux/amd64` image and pushes it to `ghcr.io/ximing/agent-hub-server` (tagged `stable` on `main`).

Verify the Dockerfile locally:

```bash
docker build -f apps/server/Dockerfile -t agent-hub-server:local .
```

Production Compose ([`docker-compose.prod.yml`](../docker-compose.prod.yml)) connects to external PostgreSQL and S3 storage and runs three services from the same image tag/digest:

| Service | Command | Description |
| --- | --- | --- |
| `agent-hub-migrate` | `node dist/db/migrate.js` | Runs SQL migrations and exits before API/worker start |
| `agent-hub-server` | `node dist/index.js` | Container port `3040`, host port `13013:3040` |
| `agent-hub-worker` | `node dist/worker.js` | Standalone PostgreSQL job worker |

See [Running Guide](running.md) for full operational details.

---

## macOS Packaging, Signing & Notarization

Use [`tools/macos-release/release.py`](../tools/macos-release/release.py) for preflight checks, unsigned universal archives, Developer ID signed exports, and notarization verification (every `--output` must be a non-existent absolute path outside the repository):

```bash
# 1. Preflight checks
tools/macos-release/release.py preflight --output /tmp/agenthub-preflight-001

# 2. Unsigned universal archive (arm64 + x86_64; status USER_TRUST_READY)
tools/macos-release/release.py archive --unsigned --version 0.1.0 --build 1 \
  --architectures universal --output /tmp/agenthub-archive-001

# 3. Local verification
tools/macos-release/release.py verify --stage local \
  --app /tmp/agenthub-archive-001/AgentHub.xcarchive/Products/Applications/AgentHub.app \
  --output /tmp/agenthub-inspect-001
```

For Developer ID signing, export, Apple notarization (`notary-submit` / `staple`), and `distribution` verification, see [macOS Release Guide](../tools/macos-release/README.md).

---

## Related Technical Docs

Most deep design and validation docs are written in Chinese:

| Document | Topic |
| --- | --- |
| [architecture.md](architecture.md) | Overall architecture, data model, S3 flow & API design |
| [deployment-protocol.md](deployment-protocol.md) | Shared target aggregation, plan validation, baselines & concurrency |
| [compatibility.md](compatibility.md) | Native capability audit across the four CLIs |
| [Archive: implementation ledger](archive/plans/implementation-status.md) | Historical vocabulary and T00–T12 ledger, not a current restriction |
| [Archive: macOS reuse delivery](archive/implementation/macos-reuse-result.md) | Component-reuse delivery record |
| [Archive: acceptance plan](archive/plans/acceptance.md) | 2026-11-22 case definitions |
| [running.md](running.md) | Local API, production Compose & macOS runtime notes |
