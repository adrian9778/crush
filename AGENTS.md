# Crush Development Guide

## Project Overview

Crush is a terminal-based AI coding assistant built in Go by
[Charm](https://charm.land). It connects to LLMs and gives them tools to read,
write, and execute code. It supports multiple providers (Anthropic, OpenAI,
Gemini, Bedrock, Copilot, Hyper, MiniMax, Vercel, and more), integrates with
LSPs for code intelligence, and supports extensibility via MCP servers and
agent skills.

The module path is `github.com/charmbracelet/crush`.

## Architecture

```
main.go                            CLI entry point (cobra via internal/cmd)
internal/
  app/app.go                       Top-level wiring: DB, config, agents, LSP, MCP, events
  cmd/                             CLI commands (root, run, server, login, logout, models,
                                   stats, session, projects, usage, plugin, update-providers)
  config/
    config.go                      Config struct, context file paths, agent definitions
    store.go                       ConfigStore: layered load, hot reload, overrides
    load.go                        crushrc and crush.json loading and validation
    provider.go                    Provider configuration and model resolution
    syncer.go                      Provider catalog fetch/merge/embedded fallback
  shellconfig/                      Bash-powered config format (crushrc builtins)
  agent/
    agent.go                       SessionAgent: runs LLM conversations per session
    coordinator.go                 Coordinator: manages named agents (coder, plan, task)
    agent_tool.go                  Delegation tool: dispatch/send/status/stop subagents
    hooked_tool.go                 Decorator that runs PreToolUse hooks before tool execution
    prompts.go                     Loads Go-template system prompts
    templates/                     System prompt templates (coder.md.tpl, plan.md.tpl, task.md.tpl)
    tools/                         All built-in tools (bash, edit, view, grep, glob, etc.)
      mcp/                         MCP client integration (servers, prompts, resources, channels)
  hooks/                           Hook engine: runs user shell commands on hook events
    hooks.go                       Decision types, aggregation logic, event constants
    runner.go                      Parallel hook execution, timeout, dedup
    input.go                       Stdin payload builder, env vars, stdout parsing (Crush + Claude Code compat)
  session/session.go               Session CRUD backed by SQLite
  message/                         Message model and content types
  db/                              SQLite via sqlc, with migrations
    sql/                           Raw SQL queries (consumed by sqlc)
    migrations/                    Schema migrations
  lsp/                             LSP client manager, auto-discovery, on-demand startup
  ui/                              Bubble Tea v2 TUI (see internal/ui/AGENTS.md)
  permission/                      Tool permission checking and allow-lists
  plugins/                         GitHub plugin installs, commit pinning, updates
  pinentry/                        GPG pinentry: terminal handover watcher, plus the integrated
                                   pinentry (native passphrase dialogs via loopback pinentry)
  sshaskpass/                      Integrated SSH askpass: OpenSSH credential prompts and security key
                                   touches rendered as native dialogs and warnings
  skills/                          Markdown skill discovery/loading/tracking with embedded builtins
  commands/                        User and project slash commands, skill-backed commands, MCP prompts
  compaction/                      Context-window budgeting, summarization policy, tool-output
                                   pruning, and transcript spill to disk
  ledger/                          Persisted per-session memory rows written by compaction
                                   (append, decay, undo-decay)
  redact/                          Secret hiding in shown output and restoration for tool input
  login/                           Interactive OAuth and API-key sign-in flows
  logout/                          Account logout prompts and removal
  oauth/                           Provider auth specs, token handling, and auth gateway config
  gateway/                         HTTP adapter that applies a provider's declared jq rewriting
  discover/                        Model discovery from local runtimes (Ollama, LM Studio, ...)
  usage/                           Remaining subscription quota reported by a provider
  update/                          GitHub release check for a newer Crush build
  server/                          Crush server: HTTP, TCP, and Unix socket endpoints
  backend/                         Transport-agnostic workspace, session, agent, and event ops
  client/                          HTTP SDK client for a running Crush server
  proto/                           JSON wire types shared by server, client, and backend
  workspace/                       Workspace interface with the local and client implementations
  apigen/                          Fluent endpoint definitions driving mux routes and OpenAPI docs
  herdr/                           Agent state reporting to a herdr multiplexer pane
  question/                        Blocking user questions published over pubsub
  terminal/                        Bridge between tool-spawned shells and the attached UI
  projects/                        Known working directories, ordered by recency
  event/                           Telemetry (PostHog)
  pubsub/                          Internal pub/sub for cross-component messaging
  filetracker/                     Tracks files read per session
  history/                         File content versions captured per session
  shell/                           Bash command execution with background job support
  log/                             slog setup with rotation, panic recovery, and HTTP logging
```

Supporting utility packages live beside the feature packages above: `dirid`
(directory identity across path spellings), `ansiext`, `stringext`, `filepathext`,
`fsext`, `format`, `diff`, `diffdetect`, `httpx`, `csync`, `home`, `env`,
`version`, `gitutil`, `mcpname`, `jq`, `clipboard`, `lock`, `dns`, and `log`
(see each package comment for its role).

### Key Dependency Roles

- **`charm.land/fantasy`**: LLM provider abstraction layer. Handles protocol
  differences between Anthropic, OpenAI, Gemini, etc. Used in `internal/app`
  and `internal/agent`.
- **`charm.land/bubbletea/v2`**: TUI framework powering the interactive UI.
- **`charm.land/lipgloss/v2`**: Terminal styling.
- **`charm.land/glamour/v2`**: Markdown rendering in the terminal.
- **`charm.land/catwalk/v3`**: The model and provider catalog. Crush prices
  models from the catalog it ships and fetches updates from the Catwalk
  service; `pkg/embedded` bundles the fallback catalog.
- **`github.com/charmbracelet/ultraviolet`**: Screen-buffer renderer the UI
  draws into (`uv.ScreenBuffer`, `uv.NewStyledString(...).Draw`).
- **`github.com/charmbracelet/x/exp/golden`**: Golden-file assertions for TUI
  and diff output.
- **`sqlc`**: Generates Go code from SQL queries in `internal/db/sql/`.

### Key Patterns

- **Config is a Service**: accessed via `config.ConfigStore` (created by
  `config.NewConfigStore`), not global state.
- **Tools are self-documenting**: each tool has a `.go` implementation and a
  `.md` description file in `internal/agent/tools/`.
- **System prompts are Go templates**: `internal/agent/templates/*.md.tpl`
  with runtime data injected.
- **Context files**: Crush reads AGENTS.md, CRUSH.md, CLAUDE.md, GEMINI.md
  (and `.local` variants) from the working directory for project-specific
  instructions.
- **Bash config format**: Crush's primary config format is `crushrc` — a
  Bash script using builtins (`provider`, `model`, `mcp`, `lsp`,
  `permissions`, `hook`, `options`) to define config. `crush.json` is still
  supported but is deprecated in favor of `crushrc` and may be removed in a
  future release. Shell config files are discovered alongside JSON configs
  and deep-merged through the same pipeline. Builtins are registered via
  `shell.RegisterBuiltin` and gated by a `ConfigBuilder` on the context —
  they are no-ops during normal bash tool execution. See
  `internal/shellconfig/`.
- **Provider plugins**: `*.sh` files in `~/.config/crush/plugins/` or
  `.crush/plugins/`, including the scripts one directory down, run at config
  load as crushrc and are trusted code with the user's shell privileges.
  `crush plugin install <author>/<repo>[@ref]` (`internal/plugins`,
  `internal/cmd/plugin.go`) fetches the `*.sh` files at a GitHub repository's
  root into `<plugins>/<author>__<repo>/` and records the resolved commit and
  per-file digests in a hidden `.plugin.json` beside them. That lock is what
  `crush plugin update` compares against and what makes an install of a
  project's `.crush/plugins` committable. There is no prompt, signature check,
  or load-time verification: trust is documented, not enforced.
- **Persistence**: SQLite + sqlc. All queries live in `internal/db/sql/`,
  generated code in `internal/db/`. Migrations in `internal/db/migrations/`.
- **Pub/sub**: `internal/pubsub` for decoupled communication between agent,
  UI, and services.
- **Hooks**: User-defined shell commands in `crushrc` (or `crush.json`)
  that fire before tool execution. The engine (`internal/hooks/`) is
  independent of fantasy and agent — it takes inputs, runs commands,
  returns decisions. The `hookedTool` decorator in
  `internal/agent/hooked_tool.go` wraps tools at the coordinator level.
  Hooks run before permission checks. See `docs/integrations/hooks/` for
  the user-facing protocol.
- **CGO disabled**: builds with `CGO_ENABLED=0` and
  `GOEXPERIMENT=greenteagc`.

## Build/Test/Lint Commands

- **Build**: `go build .` or `go run .`
- **Test**: `task test` or `go test ./...` (run single test:
  `go test ./internal/config -run TestCachePathFor`)
- **Update Golden Files**: `go test ./... -update` (regenerates `.golden`
  files when test output changes)
  - Update specific package:
    `go test ./internal/ui/diffview -update` (in this case,
    we're updating "diffview")
- **Lint**: `task lint:fix`
- **Format**: `task fmt` (`gofumpt -w .`)
- **Modernize**: `task modernize` (runs `modernize` which makes code
  simplifications)
- **Dev**: `task dev` (runs with profiling enabled)

## Code Style Guidelines

- **Imports**: Use `goimports` formatting, group stdlib, external, internal
  packages.
- **Formatting**: Use gofumpt (stricter than gofmt), enabled in
  golangci-lint.
- **Naming**: Standard Go conventions — PascalCase for exported, camelCase
  for unexported.
- **Types**: Prefer explicit types, use type aliases for clarity (e.g.,
  `type AgentName string`).
- **Error handling**: Return errors explicitly, use `fmt.Errorf` for
  wrapping.
- **Context**: Always pass `context.Context` as first parameter for
  operations.
- **Interfaces**: Define interfaces in consuming packages, keep them small
  and focused.
- **Structs**: Use struct embedding for composition, group related fields.
- **Constants**: Use typed constants with iota for enums, group in const
  blocks.
- **Testing**: Use testify's `require` package, parallel tests with
  `t.Parallel()`, `t.SetEnv()` to set environment variables. Always use
  `t.Tempdir()` when in need of a temporary directory. This directory does
  not need to be removed.
- **JSON tags**: Use snake_case for JSON field names.
- **File permissions**: Use octal notation (0o755, 0o644) for file
  permissions.
- **Log messages**: Log messages must start with a capital letter (e.g.,
  "Failed to save session" not "failed to save session").
  - This is enforced by `task lint:log` which runs as part of `task lint`.
- **Comments**: End comments in periods unless comments are at the end of the
  line.

## Testing with Provider Catalogs

Provider lists come from the Catwalk and Hyper syncers, which hit the
network unless told otherwise. Tests keep this deterministic by swapping the
syncers for mocks rather than flagging a global mock mode:

```go
func TestYourProviderLogic(t *testing.T) {
	resetProviderState()
	defer resetProviderState()

	tmpDir := t.TempDir()
	t.Setenv("XDG_DATA_HOME", tmpDir)

	// mockCatwalkClient lives in internal/config/catwalk_test.go.
	catwalkSyncer = newCatwalkSync()
	catwalkSyncer.Init(
		(&mockCatwalkClient{providers: []catwalk.Provider{
			{Name: "Provider1", ID: "p1"},
		}}).GetProviders,
		tmpDir+"/crush/providers.json",
		true,
	)
	// ... assert against Providers(cfg)
}
```

Outside `internal/config`, implement the small `GetProviders` / `Get`
function value the syncer accepts, or drive
`config.ConfigStore` with a temp `XDG_DATA_HOME`.

`resetProviderState` re-arms the sync-once and resets both syncers, so tests
never share catalog state. For provider resolution logic, build
`map[string]config.ProviderConfig` fixtures directly (see
`internal/app/provider_test.go`). Disabling auto-update for a run:
`CRUSH_DISABLE_PROVIDER_AUTO_UPDATE=1` or
`Options.DisableProviderAutoUpdate`.

## Formatting

- ALWAYS format any Go code you write.
  - First, try `gofumpt -w .`.
  - If `gofumpt` is not available, use `goimports`.
  - If `goimports` is not available, use `gofmt`.
  - You can also use `task fmt` to run `gofumpt -w .` on the entire project,
    as long as `gofumpt` is on the `PATH`.

## Comments

- Comments that live on their own lines should start with capital letters and
  end with periods. Wrap comments at 78 columns.

## Committing

- ALWAYS use semantic commits (`fix:`, `feat:`, `chore:`, `refactor:`,
  `docs:`, `sec:`, etc).
- Try to keep commits to one line, not including your attribution. Only use
  multi-line commits when additional context is truly necessary.

## Working on the TUI (UI)

Anytime you need to work on the TUI, read `internal/ui/AGENTS.md` before
starting work.

## Styling System

The styling system lives in `internal/ui/styles/` and is organized into
three layers:

- **`quickstyle.go`**: The stable base theme builder. `quickStyle(opts)`
  constructs a `Styles` struct from `quickStyleOpts` — a palette of
  design tokens (primary, secondary, fgBase, bgBase, success, error, etc.).
  `quickStyle` must be fully token-driven: never hardcode specific
  `tone.*` colors here (except Chroma syntax highlighting, which is
  pending tokenization). This lets any theme reuse the base without
  inheriting Charmtone-specific colors.
- **`themes.go`**: Defines concrete themes. Each theme function (e.g.
  `CharmtonePantera`) calls `quickStyle` with its palette, then applies
  theme-specific overrides as needed.
- **`styles.go`**: Defines the `Styles` struct and its documentation —
  the shape of what `quickStyle` produces.

**Adding theme-specific overrides**: When a style genuinely needs a
color that doesn't fit the token model (e.g. the bang prompt uses
Salt/Hazy/Larple), keep `quickStyle` on the closest semantic token and
override only the differing colors in the theme function:

```go
func CharmtonePantera() Styles {
	s := quickStyle(quickStyleOpts{ /* palette */ })

	// Override only the colors that differ from the token defaults.
	s.Editor.PromptBangIconFocused = s.Editor.PromptBangIconFocused.
		Foreground(tone.Salt).
		Background(tone.Hazy)

	return s
}
```

**Adding a new theme**: Add a function in `themes.go` that returns the
result of `quickStyle` with a `quickStyleOpts` palette (plus any needed
overrides), then wire it into `ThemeForProvider`.
