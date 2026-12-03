# vimpi

`pi`, the minimal coding agent, inside Vim — implemented in plain legacy
Vim script.

vimpi is a port of [pi](https://pi.dev) for people who want the agent in the
editor they already use, on the Vim version they already have. It is not a
wrapper around pi and does not need Node.js, Python, Lua or Vim9 script.
The same files run on Vim 7.4.2367 and later, Vim 8/9 and Neovim.

```
❯ refactor the config loader and run the tests
⏺ I'll start by reading the current implementation.
⚙ read autoload/vimpi/config.vim
│ 1  " Configuration loading ...
⏺ The loader has three entry points. Let me update them.
⚙ edit autoload/vimpi/config.vim
│ applied 2 edits to autoload/vimpi/config.vim
⏺ Done. All 67 checks pass.
```

## What it does

- **Chat REPL in a Vim buffer.** One scratch buffer, streamed assistant text,
  tool calls, results and errors inline. `<CR>` sends, `<C-j>` inserts a
  newline, `<C-c>` aborts.
- **Streaming HTTP.** OpenAI-compatible chat completions and Anthropic
  Messages, with SSE parsing and a non-streaming fallback. Requests are run by
  a background `curl`; no `+job` or Neovim job API is required.
- **The pi tool set.** `read`, `bash`, `edit`, `write`, `grep`, `find`, `ls`,
  with pi's truncation rules and exact-text edit semantics (unique,
  non-overlapping `oldText` matches).
- **A real tool loop.** Tool calls are executed, appended to the conversation
  and sent back to the model until it produces a final answer.
- **Approval.** Read-only tools run immediately. `bash`, `edit` and `write`
  ask once, with allow-once / deny / allow-all, unless configured otherwise.
- **Project sessions.** Canonical OpenAI-style message JSON stored per project
  under `~/.vimpi/sessions/`, resumed automatically, exportable as Markdown.
- **A sectioned system prompt.** Tool descriptions, rules, `AGENTS.md`,
  project instructions, skills and environment, following pi's structure.
- **Layered configuration.** Global JSON, project `.vimpi.json` and
  `.pi/vimpi.json`, with `${ENV_VAR}` expansion, plus 11 provider presets.

## Requirements

- Vim 7.4.2367 (the last 7.4 patch) or newer, Vim 9.x, or Neovim
- `curl` on `PATH`
- A POSIX `sh` (for curl and the `bash` tool)
- Optional: `rg` (ripgrep) for `.gitignore`-aware `grep` and `find`

Vim built with `+timers` streams without blocking. Without `+timers`, vimpi
falls back to a blocking request per turn.

Windows is not natively supported: HTTP and the `bash` tool invoke `sh`.
Use Git Bash, MSYS2 or WSL and make sure `sh` and `curl` are on `PATH`.

## Install

With Vim packages:

```sh
mkdir -p ~/.vim/pack/plugins/start
git clone <this-repo> ~/.vim/pack/plugins/start/vimpi
```

With vim-plug:

```vim
Plug 'you/vimpi'
```

With lazy.nvim:

```lua
{ 'you/vimpi' }
```

No setup call is needed.

## Quick start

1. Create the config and open it:

   ```vim
   :PiInit
   :PiConfig
   ```

2. Set a provider and key:

   ```json
   {
     "provider": "openai",
     "model": "gpt-4o-mini",
     "api_key": "${OPENAI_API_KEY}"
   }
   ```

3. Open the chat and ask something:

   ```vim
   :Pi explain the session loader
   ```

   `:Pi` alone opens the chat, `:Pi!` starts a new session, `:PiAsk {text}`
   sends without typing.

## Commands

| Command | Purpose |
| --- | --- |
| `:Pi [text]` | Toggle the chat; with text, send it |
| `:Pi!` | New session |
| `:PiAsk {text}` | Open and send |
| `:PiNew` | New session without opening the UI |
| `:PiSessions` | Pick a session for the current directory |
| `:PiModel [name]` | Show or set the model |
| `:PiProvider [name]` | Show or switch provider |
| `:PiTools` | Show configuration summary |
| `:PiConfig` / `:PiInit` | Edit / create the global config |
| `:PiExport [path]` | Export the transcript as Markdown |
| `:PiAbort` / `:PiRetry` | Stop a request / retry the last message |
| `:PiYolo` | Toggle approval for all tools |
| `:PiCd [dir]` | Change directory and start a session there |
| `:PiReload` | Reload configuration |
| `:PiToolOutput` | Open the last full tool output |
| `:PiVersion` | Print the version |

Slash commands work inside the chat buffer: `/help`, `/new`, `/sessions`,
`/model`, `/provider`, `/config`, `/init`, `/tools`, `/yolo`, `/abort`,
`/retry`, `/export`, `/cd`, `/quit`.

Default mappings in the chat buffer: `<CR>` submit (normal mode returns to the
input line), `<C-j>` newline, `<C-c>` abort, `<C-p>`/`<C-n>` history.

## Configuration

Later files override earlier ones:

1. built-in defaults
2. `$VIMPI_CONFIG`, or `~/.vimpi/config.json`
3. `./.vimpi.json`
4. `./.pi/vimpi.json`

Frequently used keys:

```json
{
  "provider": "anthropic",
  "model": "claude-sonnet-4-5",
  "api_key": "${ANTHROPIC_API_KEY}",
  "temperature": 0.2,
  "max_tokens": 4096,
  "timeout": 300,
  "max_tool_rounds": 50,
  "auto_approve": ["read", "ls", "grep", "find"],
  "auto_approve_all": 0,
  "tools": ["read", "bash", "edit", "write", "grep", "find", "ls"],
  "context_files": ["AGENTS.md", ".pi/AGENTS.md"],
  "skills_dirs": [".pi/skills", "~/.vimpi/skills"],
  "resume": 1,
  "show_tool_output_lines": 16,
  "history_limit": 200
}
```

`system_prompt` appends extra instructions; `system_prompt_override` replaces
the whole prompt. `headers` adds HTTP headers. `max_tokens_param` selects the
request field (`max_tokens` or `max_completion_tokens`).

Data lives in `~/.vimpi`; set `VIMPI_HOME` to relocate it. The full key list is
in `:help vimpi-config`.

## Providers

Built-in presets: `openai`, `anthropic`, `openrouter`, `deepseek`, `google`,
`groq`, `mistral`, `xai`, `ollama`, `lmstudio`, `custom`.

Any OpenAI-compatible endpoint works by setting `base_url` (and usually
`api_key`). For an Anthropic-compatible gateway, also set `"api":
"anthropic"`. Local servers such as Ollama and LM Studio need no key.

## Tools

| Tool | Notes |
| --- | --- |
| `read` | `offset`/`limit`, 2000 lines / 50KB cap, continuation hint |
| `bash` | stderr and exit code captured; full output saved when truncated |
| `edit` | multiple exact replacements; each `oldText` unique and non-overlapping |
| `write` | create/overwrite, creates parent directories |
| `grep` | glob, case, literal, context; 100 matches, 500 chars per line |
| `find` | glob search, 1000 results, ripgrep when available |
| `ls` | alphabetical, dotfiles, `/` suffix for directories, 500 entries |

Read-only tools never ask. Mutating tools show an `inputlist()` prompt; choosing
"Allow all" enables `auto_approve_all` for the session. Tools run
synchronously, so a long `bash` command blocks the editor until it returns or
times out.

## Sessions

```
~/.vimpi/sessions/<sanitized-cwd>-<checksum>/<id>.json
```

Each session stores the canonical message array, including assistant
`tool_calls` and `tool` results, so it can be exported or processed elsewhere.
Writes are atomic (temp file + rename). `:PiExport` writes Markdown.

## Compatibility

- Legacy Vim script only: no Lua, no Vim9 script, no `:def`, no lambdas, no
  method chaining.
- JSON uses `json_decode()`/`json_encode()` when present, with a built-in
  recursive parser/encoder (including `\uXXXX` and surrogate pairs) otherwise.
- HTTP uses background `curl` plus timer polling. Without `+timers`, it blocks.
- Buffer APIs added after 7.4 (`appendbufline()`, `setbufline()`,
  `deletebufline()`, `getbufinfo()`) are feature-detected; 7.4 emulates them
  by briefly switching windows.
- `strchars()`/`strcharpart()` are feature-detected and fall back to byte
  slicing.
- Unicode glyphs fall back to ASCII when `&encoding` is not UTF-8.

The test suite is exercised against Vim 7.4.2367, Vim 9.1 and Neovim 0.11.0:

```sh
./test/run.sh
VIMPI_TEST_VIM=/path/to/vim-7.4 ./test/run.sh
VIMPI_TEST_VIM=nvim ./test/run.sh
```

All three run the same unit suite and the two-turn mock-server end-to-end test.
Very early 7.4 builds (before patch 7.4.2367) are not a target: they lack
`glob2regpat()`, timer support and several Vim script type fixes.

Known differences from pi: no image attachments, extensions, sub-agents, plan
mode, themes or automatic context compaction. Approval is an `inputlist()`
prompt, not a TUI selector. See `:help vimpi-compat`.

## Development

```sh
./test/run.sh              # 67 headless unit checks
./test/e2e.sh              # mock server, real curl, two-turn tool loop
./test/e2e.sh --approve    # also exercises the approval prompt
VIMPI_TEST_VIM=nvim ./test/run.sh
```

Layout:

```
plugin/vimpi.vim        commands, highlights
autoload/vimpi.vim      stable entry points (version, statusline, ...)
autoload/vimpi/*.vim    config, json, http, providers, agent, tools, ui, ...
syntax/vimpi.vim        transcript highlighting
doc/vimpi.txt           help, :helptags doc
test/                   unit tests, mock server, end-to-end scripts
```

The end-to-end test writes a temporary `VIMPI_HOME`, points `base_url` at
`test/mock_server.py`, and asserts that the streamed answer, the `bash` tool
call and the final answer all appear in the transcript.

## Security

vimpi is not a sandbox. Tools run with the permissions of the Vim process: the
model can read any file you can read and run any command you can run, once you
approve it (or automatically with `auto_approve_all`).

- Keep `auto_approve_all` off in untrusted repositories.
- Prefer `${ENV_VAR}` over literal keys, and keep secrets out of project files
  that may be committed.
- Request bodies and headers (including the API key) are written to a private
  temp directory for curl and deleted when the request ends. If Vim is killed
  mid-request, a `*-vimpi` temp directory can remain.
- `AGENTS.md` and skills are untrusted repository input and can contain prompt
  injection. Review them like code.

## License

MIT. See [LICENSE](LICENSE).
