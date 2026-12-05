# AGENTS.md

Orientation for agents and developers working in this repository. Read this before
exploring source: it maps the architecture, the invariants that are easy to break,
and where to look for what.

## What this is

A cross-platform **desktop** Flutter app (`document_editor`) for viewing and editing
documents (`.txt`, `.md`, `.docx`) with an AI agent chat beside the editor. The agent
can read the live document, propose inline edits, and resolve the user's comments.
Everything is local; documents are never uploaded — only tool results and conversation
text go to the configured LLM provider.

There is no `android/` or `ios/` directory; only `windows/`, `macos/`, `linux/`
runner code exists, and those are excluded from static analysis.

## Commands

```bash
flutter pub get                 # first setup
flutter analyze                 # must stay clean (1 known info: tool/apicheck.dart avoid_print)
flutter test                    # full suite (31 files, ~325 tests, ~15s)
flutter test test/foo_test.dart # single file
flutter run -d macos            # run on desktop (macos|windows|linux)
```

`flutter_quill` and the `markdown` package do most of the heavy lifting; check their
APIs before reimplementing editor or parser behavior.

## Repository map

| Path | Contents |
| --- | --- |
| `lib/main.dart` | Entry point only. |
| `lib/src/app.dart` | **Composition root.** Constructs every controller and wires them together. Read this first to understand the object graph. |
| `lib/src/documents/` | Document model: `document_state.dart` (source of truth), `adapters/` (one per format), `document_text.dart` (agent text view), `edit_suggestions.dart`, `table.dart`, `markdown_tables.dart`. |
| `lib/src/comments/` | Comment model, offset-anchored `comment_controller.dart`, `comment_anchor.dart` (resolves anchors to readable context), `comment_store.dart` (JSON sidecar). |
| `lib/src/chat/` | `chat_controller.dart` (in-memory + persistence), `chat_history_store.dart` (JSON per document/session). |
| `lib/src/config/` | `agent_config.dart`, `agent_config_controller.dart`, `config_store.dart` (JSON), `credential_store.dart` (API keys), `llm_provider.dart` (provider types). |
| `lib/src/llm/` | `llm_client.dart` (provider clients + streaming protocol), `agent_service.dart` (tool loop), `system_prompt.dart` (prompt assembly). |
| `lib/src/tools/` | `tool_registry.dart` (contract + helpers), `document_tools.dart`, `comment_tools.dart`, `supporting_files.dart`. |
| `lib/src/ui/` | Widgets. `document_view_pane.dart` is the largest (toolbar, editor, scopes); `agent_chat_pane.dart` the chat; `main_layout.dart` the responsive shell; `settings/` the config UI. |
| `test/` | Unit tests for controllers/stores, widget tests for UI. Mirrors `lib/src/` names. |
| `PLANS/` | Numbered incremental plan documents (feature-by-feature specs). **Git-ignored** — local only, do not commit. |
| `PLAN.md` | Original product requirements. `PLANS/README.md` maps plans to features. |

## Architecture

Controllers are `ChangeNotifier`s owned by `DocumentEditorApp` and exposed to the
widget tree through `InheritedWidget`s (`DocumentScope`, `CommentScope`,
`EditSuggestionScope`, `AgentConfigScope`). These are deliberately plain
`InheritedWidget`s, **not** `InheritedNotifier`s, so keystrokes don't rebuild the
whole subtree — wrap live regions in `ListenableBuilder` instead.

Core flow for an agent turn:

```
ChatController.send
  → AgentService.respond            # never throws; reports via onError
      → buildAgentSystemPrompt      # rebuilt EVERY tool round
      → LlmClient.streamTurn        # sealed LlmEvent stream
      → ToolRegistry.execute        # read/write document, resolve comment, read file
      → loop until no tool calls or maxToolRounds (10)
  → EditSuggestionController / CommentController mutate DocumentState
  → DocumentViewPane re-renders live
```

Everything is dependency-injected at the composition root for testability:
`DocumentEditorApp(chatBaseDirectory:, configBaseDirectory:, credentialStore:)` and
`AgentService(clientFactory:, maxToolRounds:, maxDocumentChars:, ...)`. Use these
hooks rather than reaching for real paths, keychains, or the network in tests.

## Invariants — do not break these

These are the subtle behaviors that took real work to get right.

**The document is a Quill delta.** `DocumentState` wraps a `QuillController` and is
the single source of truth for content, file path, format, and dirty state. Quill
documents always end with `\n`; `save()` strips the trailing newline when the original
file lacked one so unchanged files round-trip byte-identically.

**Offset spaces differ.** `DocumentText` (`buildDocumentText`) produces the text the
agent sees, with table block embeds flattened to pipe-separated rows — because
Quill's own plain text renders tables as a single `\uFFFC` placeholder that is
meaningless to an LLM. These offsets do **not** match document plain-text offsets; map
through `DocumentText.docOffset()`. An edit that overlaps an embed or a flattened table
must be rejected (`coversEmbed`/`coversTable`), or accepting it destroys the table.

**Agent edits are content-anchored, not offset-anchored.** `TextEdit(oldText, newText)`
requires `oldText` to match exactly one place, located against the document *as it is
now*, so edits computed from a stale snapshot still land correctly after the user types.
A batch is atomic: if any edit fails, `DocumentEditException` (with a message written
*for the agent* explaining how to fix the call) and nothing changes. Empty `oldText`
appends. Each application is isolated in its own undo step (`history.lastRecorded = 0`).

**Suggestions live inside the delta.** AI proposals are marker attributes on delta ops
(`ai_delete`, `ai_insert`, plus `ai_id` to stop Quill merging adjacent suggestions) —
not a separate list. Ranges are found by scanning, so they always reflect current
document state. They are never saved to disk and don't survive closing the document.

**Tool errors are data, not exceptions.** `ToolRegistry.execute` never throws; every
failure becomes `ToolOutcome.error` whose `content` tells the model how to recover.
Same philosophy in `AgentService`: all failures surface through `onError` with
user-facing text. Preserve this — an exception here strands the UI.

**API keys never touch plain JSON.** They go to `CredentialStore` (OS keychain via
`flutter_secure_storage`); `agent_config.json` holds only non-secret config. Do not add
a key field to `LlmProvider` or its serialization.

**The agent's filesystem view is `SupportingFiles` only.** It may read just the files
the user explicitly attached. Do not widen this.

**Comments are offset-anchored with a JSON sidecar** (`<document>.comments.json` next to
the file), falling back to `~/Documents/DocumentEditor/comments` when the folder isn't
writable (macOS sandbox). Anchors shift best-effort on edit; never fail silently.
Resolved comments are deleted, not flagged — status must not be ambiguous.

**Format adapters are per-format and lossy by design** (`DocumentAdapter.forFormat`).
Each preserves what its format can express and reduces the rest to plain text so content
is never lost. Markdown serialization escapes deliberately so `md → delta → md` is
stable; GFM tables inserted by the agent become real table embeds in Markdown docs.

## Conventions

- **Doc comments are a feature here.** Nearly every public class and method carries a
  `///` block explaining *why* it exists and what edge cases it handles (offset mapping,
  round-trip guarantees, fallbacks). Write at this level for new public API.
- **Tests use `flutter_test`.** Unit tests for controllers/stores use
  `Directory.systemTemp.createTempSync` and dispose in `tearDown`. Widget tests pump the
  real widget tree with injected temp dirs / `InMemoryCredentialStore`. Match the
  naming style of existing tests (descriptive sentences).
- **Commits**: `[Add]: <what>` / `[Fix]: <what>`, imperative, scoped to one concern.
  Older history uses free-form messages; follow the prefix style.
- **No new dependencies** without strong reason — the current set is small and load-bearing.
- `tool/` holds scratch scripts (`apicheck.dart`), not shipped code.

## Working guidance

- To understand the agent's behavior, read `lib/src/llm/system_prompt.dart` and
  `lib/src/tools/*.dart` tool descriptions first — the tool `description` strings are
  effectively the agent's API contract and are tuned through testing.
- To understand editor/rendering behavior, read `lib/src/documents/document_state.dart`
  then `lib/src/ui/document_view_pane.dart`.
- When changing document content semantics, run the full suite: comment anchors, edit
  suggestions, and the format adapters all depend on the same offset assumptions.
- Feature specs for unfinished or planned work live in `PLANS/NN_*.md`; `PLAN.md` is the
  requirements source.