# Syndicoder

Python-first local coding agent.

Syndicoder is a Rust CLI harness optimized for Python development: streaming chat,
pytest/ruff helpers, diagnostics via basedpyright/pyright (with local fallbacks),
bash/filesystem navigation, and Tab path autocomplete. Other languages still work
through file tools and bash. The launcher picks an open-weight model sized for
the machine it runs on. Startup offers the six Cognitive Core GGUFs and
recommends CogniCore Qwen3.5 4B when the machine can hold it. See [Model](#model).

```
▗▄▄▖▗▖  ▗▖▗▖  ▗▖▗▄▄▄ ▗▄▄▄▖ ▗▄▄▖ ▗▄▖ ▗▄▄▄ ▗▄▄▄▖▗▄▄▖
▐▌    ▝▚▞▘ ▐▛▚▖▐▌▐▌  █  █  ▐▌   ▐▌ ▐▌▐▌  █▐▌   ▐▌ ▐▌
 ▝▀▚▖  ▐▌  ▐▌ ▝▜▌▐▌  █  █  ▐▌   ▐▌ ▐▌▐▌  █▐▛▀▀▘▐▛▀▚▖
▗▄▄▞▘  ▐▌  ▐▌  ▐▌▐▙▄▄▀▗▄█▄▖▝▚▄▄▖▝▚▄▞▘▐▙▄▄▀▐▙▄▄▖▐▌ ▐▌
```

## What it does

- Local-only inference through an OpenAI-compatible `llama-server`
- Python-first system prompt and `PYTHON PROJECT` context when a Python tree is detected
- First-class tools: `python_diagnostics`, `run_pytest`, `run_unittest`, `run_python`, `ruff_check`
- Lexical retrieval: `search_code`, `file_outline`, `index_directory`, ranged `read_file`
- Diagnostics-only LSP via `basedpyright-langserver` / `pyright-langserver` when installed
  (falls back to `ruff check` or Python AST syntax checks; no network needed once installed)
- Loading and thinking indicators with elapsed time while you wait
- Multi-step tool loop for files, directories, and bash (other languages via bash/files)
- Workspace permission modes: `read-only`, `workspace`, `trusted`
- Headless `syn-coder run`, durable sessions, and management commands (`doctor`, `status`, `bench`)
- Vybrid-style filesystem navigation (`/cd`, `/pwd`, `!`, `!cd`, `!command`)
- Tab autocomplete for filesystem paths
- **Ctrl+I** to interrupt the agent mid-task and steer it without restarting the session

No cloud API keys and no hosted providers. Everything runs on your machine.

## Requirements

- Linux, macOS, or Windows (see [Windows](#windows))
- Rust toolchain (`cargo`)
- `curl` and `tar`
- `sha256sum` or `shasum` to verify downloads
- 1.1 to 5.3 GB of disk for the selected Cognitive Core model, plus RAM/VRAM
  for inference
- Optional for best Python diagnostics: `basedpyright` or `pyright` on `PATH`
- Optional: `pytest`, `ruff`

`llama-server` is installed automatically on first launch from the official
[llama.cpp](https://github.com/ggml-org/llama.cpp) GitHub releases into
`.vendor/llama.cpp/`. If `llama-server` is already on your `PATH`, that binary
is used instead.

The normal launcher requires `curl` for runtime downloads and server health
checks, even though the model downloader also supports `wget`.

## Quick start

```bash
git clone https://github.com/SampleBias/Syndicoder.git
cd Syndicoder
chmod +x start-syn-coder.sh
./start-syn-coder.sh
```

The startup script will:

1. Read literal `SYN_CODER_*` settings from `.env` (the environment takes precedence)
2. Print the Syndicoder banner and, on an interactive terminal, ask which Cognitive Core model to use
3. Install `llama-server` automatically if it is not already available
4. Download the selected GGUF into `models/` if missing (resumable, and
   checked against the publisher's SHA-256)
5. Start `llama-server` with `--jinja` (required for tool calling)
6. Build and launch the Syndicoder CLI against `http://127.0.0.1:8080/v1`

The launcher checks available disk space before a model download, resumes an
interrupted download, and moves a file with a failed checksum aside. It also
stops if another server responds to the health check on its configured port. A
source checkout is rebuilt before launch so an older CLI binary is not used by
accident.

The automatic choice is CogniCore Qwen3.5 4B Q4 when the machine has at least
8 GB of RAM or about 3.5 GB of GPU memory, and CogniCore Lucy 1.7B otherwise.
An interactive terminal can pick any of the other Cognitive Core models before
the download starts. Non-interactive runs keep the recommendation.

## Windows

Syndicoder runs natively on Windows 10 and 11. It needs
[Git for Windows](https://gitforwindows.org/), because the launcher and the
agent's shell tool both use its bash, and [Rust](https://rustup.rs/) to build
the CLI. From **Git Bash**:

```bash
git clone https://github.com/SampleBias/Syndicoder.git
cd Syndicoder
./start-syn-coder.sh
```

- The launcher selects the Vulkan build of `llama-server` when Vulkan is
  detected, and otherwise selects the CPU build. To select a backend yourself,
  use `SYN_CODER_LLAMA_BACKEND=vulkan`, `cuda`, or `cpu`. The CUDA build also
  downloads its runtime libraries.
- GPU memory for the model preset is read from `nvidia-smi`. With another GPU
  brand, choose `SYN_CODER_MODEL_PRESET` yourself if the automatic choice does not fit.
- Shell commands run through Git's bash, not `cmd` or PowerShell. If bash is
  installed somewhere unusual, point `SYN_CODER_BASH` at `bash.exe`.
- Python tools look for a virtualenv's `Scripts\python.exe`, then `python`,
  `py`, and finally `python3`.
- Session directories do not have the Unix `0700` access restrictions on
  Windows. Limit access to them using Windows permissions if needed.

## Launch rule

From a source checkout, `./start-syn-coder.sh` is the supported way to install the
runtime, download the GGUF, start `llama-server`, and launch the CLI.

The CLI can target any workspace. The commands below assume `syn-coder` is on
your `PATH`; from a source checkout, use `./target/release/syn-coder` after the
launcher has built it:

```bash
syn-coder --workspace ~/my_flask_app
syn-coder run --workspace ~/my_flask_app --prompt "Add a /health endpoint"
```

Packaged installs store new models and `llama-server` under
`$XDG_DATA_HOME/syn-coder` (default: `~/.local/share/syn-coder`). Source
checkouts keep using their own `models/` and `.vendor/llama.cpp/`.

### Upgrading an existing installation

- **Configuration:** Rename the `NEMO_` prefix to `SYN_CODER_` when convenient.
  CLI flags override the process environment, which overrides the selected
  `.env` file, which overrides defaults. Within the environment or within
  the file, the `SYN_CODER_` spelling wins. For example, an exported
  `NEMO_PERMISSION=read-only` still beats `SYN_CODER_PERMISSION=workspace` in
  `.env`. Both spellings have the same trust restrictions.
- **Sessions:** New journals go under `$XDG_STATE_HOME/syn-coder/sessions/`
  (default: `~/.local/state/syn-coder/sessions/`). To continue an old session,
  pass `syn-coder run --workspace ORIGINAL_WORKSPACE --resume ORIGINAL_PATH`,
  replacing `ORIGINAL_PATH` with the old session directory itself, for example
  `~/.local/state/nemocode/sessions/<id>`. Leave the directory in place.
- **Packaged models and runtime:** When a model or runtime is missing from
  the new cache, the launcher looks for it in the old `nemocode` data root
  and uses it in place. Explicit model or runtime locations take precedence.
  You do not need to move, copy, or delete the old installation.

## Usage

At the REPL, navigate to your project and ask for a change. These are example
inputs; `You […]>` shows the name of the current directory:

```text
You [Syndicoder]> /cd ~/my_flask_app
You [my_flask_app]> Add a /health endpoint and a pytest for it
You [my_flask_app]> /add app/
You [my_flask_app]> Refactor the routes module and keep tests green
You [my_flask_app]> exit
```

Other languages still work via file tools and bash when you ask; Python gets first-class tools and prompts.

### Commands

| Input | Effect |
| --- | --- |
| `/pwd` | Show the current working directory |
| `/cd path` | Change the process working directory |
| `!` | Enter interactive bash shell mode |
| `!cd path` | Change directory without entering shell mode |
| `!command` | Run one bash command in the current directory |
| `Tab` | Autocomplete filesystem paths |
| `/add path/to/file` | Add one file to conversation context |
| `/add path/to/folder` | Add a source tree (skips junk/binary/large files) |
| `Ctrl+I` or `Ctrl+C` | Interrupt the agent mid-task and send guidance (see below) |
| `exit` or `quit` | End the session |

### Interrupting the agent (Ctrl+I)

While the agent is generating a reply or running tools, press **Ctrl+I** to stop it
and steer the current task without ending the session. **Tab** and **Ctrl+C** do
the same: most terminals send Ctrl+I as Tab, and Ctrl+C cannot kill the process
while the agent is reading keys. Press Ctrl+C again at the guidance prompt to quit.

What happens:

1. Streaming stops immediately (including in-progress tool rounds).
2. Incomplete generated calls are discarded. Already committed file changes are
   retained and journaled; interruption is not a filesystem rollback.
3. You get a short prompt to enter guidance. Press **Enter** on an empty line to
   resume with no extra notes, or type a correction and press **Enter**.
4. The agent continues the same user turn with your guidance treated as higher
   priority than its previous plan.

You can use Ctrl+I during model output, while tools are running, or while a bash
command is executing. Long-running bash commands are killed when interrupted.

Example:

```text
You [Syndicoder]> Build a small Flask app in test_app/
^I
── Interrupted ──
Enter guidance for the agent. Empty line = continue without notes.
Guide [Syndicoder]> Use plain HTML templates, no Jinja macros
Guidance recorded — resuming.
```

### Tab autocomplete

Press `Tab` to complete paths:

- `/cd te` → `test/` (directories preferred for `/cd` and `!cd`)
- `/add sr` → files and folders under the current path
- `!cd`, `!ls`, and other `!` commands also complete path arguments
- Inside `!` shell mode, Tab completes filesystem paths anywhere on the line

### Filesystem navigation

Relative file-tool paths resolve against the live working directory. A
`SESSION LOCATION` block (cwd + project root) is injected on user turns. When the
workspace looks like a Python project (`pyproject.toml`, `requirements.txt`,
top-level `.py` files, etc.), a short `PYTHON PROJECT` block is added too.
Model navigation changes cwd, not the authorized workspace root. Both survive
session resume. User-directed `/cd` explicitly selects a new workspace root.

The model can navigate and retrieve via tools:

- `list_directory` / `index_directory`
- `search_code` / `file_outline`
- `change_directory`
- `execute_bash_command` (requires `--permission trusted`)

Plus file tools:

- `read_file` / `read_multiple_files` (numbered lines + SHA-256 revision; batched per-file ranges)
- `read_tool_output` (retrieve saved evidence omitted from the prompt)
- `create_file` / `create_multiple_files` (does not overwrite existing files)
- `edit_file` (one or several non-overlapping unique replacements, committed atomically against one revision)

Permission modes (`SYN_CODER_PERMISSION` / `--permission`):

| Mode | Native file tools | Project checkers (`pytest`, `unittest`, `ruff`, diagnostics) | `execute_bash_command` / `run_python` |
| --- | --- | --- | --- |
| `read-only` | reads, search, outline, index | no | no |
| `workspace` | workspace-scoped reads and writes | yes | no |
| `trusted` (default) | any path | yes | yes |

In trusted mode, the agent can run shell commands and Python with your user
account's permissions, including outside the workspace. To restrict native file
operations and disable agent shell commands for a launch, use
`SYN_CODER_PERMISSION=workspace ./start-syn-coder.sh`; use `read-only` to restrict it
further. Project checkers in workspace mode still execute project code.

### Python tooling

Prefer these over free-form bash for Python work:

| Tool | Effect |
| --- | --- |
| `python_diagnostics` | LSP diagnostics when available; else `ruff` / Python AST syntax checks |
| `run_pytest` | Run pytest (optional target / extra args) |
| `run_unittest` | Discover standard-library unittest tests (optional `start_directory`, `pattern`); empty/all-skipped suites do not pass |
| `run_python` | Run a script, `-m` module, or `-c` snippet (uses `.venv` Python when present; requires trusted permission) |
| `ruff_check` | Run `ruff check` when ruff is installed |

Install a language server locally if you want LSP diagnostics (example):

```bash
pip install basedpyright
# provides basedpyright-langserver
```

Set `SYN_CODER_PYTHON_LSP=off` to skip LSP entirely, or override the command with
`SYN_CODER_PYTHON_LSP_COMMAND`. The LSP protocol itself is local-only; internet is only
needed to install the server or fetch Python packages.

## Performance

Syndicoder includes bounded resource controls and inference-efficiency mechanisms.
These are not a guarantee of faster or more accurate coding; see the
[edge validation report](https://github.com/SampleBias/Syndicoder/blob/master/docs/edge-review-2026-09-28.md) for measured results and limits.

| Feature | What it does |
| --- | --- |
| Default `max_tokens` 4096 | Smaller completion budget for faster tool turns |
| Sticky history budget | Keeps a stable prompt prefix; default ~12k tokens (`SYN_CODER_CONTEXT_BUDGET`) |
| Measured context compaction | Uses the server's rendered token count before trimming older history; preserves the latest tool result |
| Experimental non-thinking coding turns | Disables the model template's thinking prefix and stops at one complete XML tool call; live coding reliability remains under investigation |
| Tool-result compaction | Context-scaled aggregate JSON limit; preserve complete source lines and retrieve omitted evidence from session artifacts |
| Loading and thinking indicators | Show elapsed time and the last response's speed in Tp/s when available (`~` means approximate) |
| Tool-call stream feedback | Single-line args spinner (name × count · size) while tool JSON streams |
| Tool-call stream guards | Rejects incomplete/runaway calls; bounded protocol recovery and accounting for interrupted generation |
| SSE idle timeout | Aborts if no SSE chunk for 5 minutes (`SYN_CODER_SSE_IDLE_TIMEOUT_SECS`; `0` = forever) |
| Bash / parallel progress | Elapsed spinner for bash; spinner + done line for parallel reads |
| SESSION LOCATION + PYTHON PROJECT | Injects cwd/root (and Python markers when detected) on user turns |
| Parallel read-only tools | Runs multiple reads/lists in one round concurrently |
| No-progress guard | Normalizes paths and outcomes across all tools; prompts recovery after 3 repeats and bounds stalled retries |
| Immutable tool history | Appends state updates once, preserving prior message bytes until deliberate compaction |
| Batched operations | Per-file read ranges and atomic multi-replacement edits reduce required model round trips |
| Bounded search | Literal search over protected-path-filtered files; uses ripgrep when available and a bounded fallback otherwise |
| File-read cache | Caches by path + mtime + size; cleared on edit / `cd` / bash |

## Configuration

Copy `.env.example` to `.env` if you want persistent overrides.

| Variable | Default | Meaning |
| --- | --- | --- |
| `SYN_CODER_BASE_URL` | `http://127.0.0.1:8080/v1` | Local OpenAI-compatible base URL |
| `SYN_CODER_MODEL` | the GGUF file name, e.g. `CogniCore-Qwen3.5-4B-Q4_K_M` | Model id sent to the server |
| `SYN_CODER_API_KEY` | `local` | Optional; unused unless the server enforces auth |
| `SYN_CODER_MAX_TOKENS` | `4096` | Max completion tokens per model request |
| `SYN_CODER_MAX_CONTINUATIONS` | `2` | Auto-resume when output hits the token limit |
| `SYN_CODER_TOOL_ROUNDS` | `32` | Max tool-call rounds per user turn |
| `SYN_CODER_TASK_TOKENS` | `16384` | Max generated tokens for one user task |
| `SYN_CODER_TASK_TIMEOUT_SECS` | `900` | Wall-clock budget for one user task |
| `SYN_CODER_PERMISSION` | `trusted` | `read-only` / `workspace` / `trusted` |
| `SYN_CODER_TEMPERATURE` | `0.6` | Sampling temperature |
| `SYN_CODER_TOP_P` | `0.95` | Nucleus sampling |
| `SYN_CODER_TOP_K` | `20` | Top-k sampling |
| `SYN_CODER_SEED` | `-1` | Server seed (`-1` leaves sampling unseeded) |
| `SYN_CODER_THINKING` | `off` | Set `on` to opt into template thinking; reasoning text never executes tools |
| `SYN_CODER_CONTEXT_BUDGET` | `SYN_CODER_CTX - SYN_CODER_MAX_TOKENS - 512` | Max prompt tokens (messages + tool schemas); auto-compacts/retries on overflow |
| `SYN_CODER_SSE_IDLE_TIMEOUT_SECS` | `300` (5 min) | Abort if the SSE stream stalls; `0` waits forever |
| `SYN_CODER_PYTHON_LSP` | `auto` | `auto` / `off` / path-or-command for the Python language server |
| `SYN_CODER_PYTHON_LSP_COMMAND` | unset | Optional full command (for example `basedpyright-langserver --stdio`) |
| `SYN_CODER_WORKSPACE` | current directory | Workspace root; also `--workspace PATH` |
| `SYN_CODER_SESSION_DIR` | `~/.local/state/syn-coder/sessions/<id>` | Durable journal + checkpoint directory |
| `SYN_CODER_CONFIG` | `$SYN_CODER_WORKSPACE/.env` | Literal `SYN_CODER_*` key=value file (not shell) |
| `SYN_CODER_LEGACY_TEXT_TOOLS` | on | Run a complete native tool call the server left in the reply text; `0` disables |

An implicitly discovered workspace `.env` cannot grant trusted permission or
choose an executable. For example, the CLI ignores `SYN_CODER_PERMISSION=trusted`
and `SYN_CODER_PYTHON_LSP_COMMAND` in such a file and prints a warning. Set
these in the shell, or select a trusted file explicitly:

```bash
syn-coder --config /path/to/settings.env            # CLI settings
SYN_CODER_CONFIG=/path/to/settings.env ./start-syn-coder.sh  # launcher settings
```

The source launcher also trusts its own checkout's `.env` when launched there.

Launcher overrides for `./start-syn-coder.sh`:

| Variable | Default | Meaning |
| --- | --- | --- |
| `SYN_CODER_MODEL_PRESET` | `auto` | `qwen`, `gemma`, `phi`, `lucy`, `llama`, or `falcon`; `auto` recommends from RAM and GPU memory |
| `SYN_CODER_MODEL_MENU` | on | `off` skips the interactive model list and keeps the recommendation |
| `SYN_CODER_MODEL_REPO` / `SYN_CODER_MODEL_FILE` | from the preset | Set only to point at a file you already chose; the menu lists Cognitive Core models |
| `SYN_CODER_MODEL_PATH` | `models/<preset file>` | Local GGUF path |
| `SYN_CODER_MODEL_REVISION` | pinned per preset | Repository revision; `main` follows upstream without the pinned checksum |
| `SYN_CODER_MODEL_SHA256` | pinned per preset | Expected SHA-256 of the GGUF |
| `SYN_CODER_SERVER_START_TIMEOUT` | `300` | Seconds to wait for the model to load |
| `SYN_CODER_HOST` / `SYN_CODER_PORT` | `127.0.0.1` / `8080` | Server bind address |
| `SYN_CODER_CTX` | `8192` (`16384` when GPU memory is at least 16 GB; `4096` for Falcon) | Context size |
| `SYN_CODER_GPU_LAYERS` | `auto` | GPU offload layers (`0` for CPU; `auto` / `fit` for low-VRAM) |
| `SYN_CODER_THREADS` | unset | Optional CPU thread count |
| `SYN_CODER_PARALLEL` | `1` | Server slots (1 = full context for single-agent use) |
| `SYN_CODER_FLASH_ATTN` | `on` | Flash Attention (`on` / `off` / `auto`) |
| `SYN_CODER_BATCH` | `2048` | Logical batch size for prefill |
| `SYN_CODER_UBATCH` | `512` | Physical micro-batch size |
| `SYN_CODER_CACHE_TYPE_K` / `SYN_CODER_CACHE_TYPE_V` | `q8_0` | KV cache element types |
| `SYN_CODER_MLOCK` | unset | Set `1` to pin the model in RAM (`--mlock`) |
| `SYN_CODER_LLAMA_SERVER` | auto-detect / auto-install | Path to `llama-server` |
| `SYN_CODER_LLAMA_BACKEND` | auto | Force `cpu`, `vulkan`, `cuda`, or `rocm` for auto-install |
| `SYN_CODER_LLAMA_RELEASE` | latest | Pin a llama.cpp release tag (for example `b10043`) |
| `SYN_CODER_VENDOR_DIR` | `.vendor/llama.cpp` | Where auto-installed binaries are stored |

Example CPU-only launch:

```bash
SYN_CODER_GPU_LAYERS=0 SYN_CODER_CTX=8192 ./start-syn-coder.sh
```

Starting-point hardware profiles (measure on the target device before relying on them):

```bash
set -a && source profiles/cpu-small.env && set +a && ./start-syn-coder.sh
set -a && source profiles/balanced.env && set +a && ./start-syn-coder.sh
```

## CLI

After `llama-server` is up (or after `./start-syn-coder.sh`):

```text
syn-coder [chat] --workspace PATH
syn-coder run --workspace PATH --prompt TEXT [--permission read-only|workspace|trusted]
syn-coder --resume SESSION_DIR [--prompt TEXT] run
syn-coder doctor | status | config | bench
syn-coder runtime install|start|update
syn-coder model install|verify
```

Headless `run` prints one JSON object to stdout and writes a durable journal.
`ok` / `execution_ok` describe controller completion, not proven code correctness.
Use `task_outcome` (`completed`, `completed_unverified`, `incomplete`) and
`verification_status` (`passed`, `diagnostics_only`, `unverified`, `failed`,
`incomplete`) to distinguish successful behavior checks from syntax-only or
missing verification. Failed/stale checks cannot silently become a verified pass.
Project tests are evidence, not a proof that all requested behavior is correct;
the evaluation runner also uses independent assertions outside the agent workspace.

```bash
cargo run --release -- run --workspace ~/my_flask_app --prompt "Add a /health endpoint"
```

## Manual run

If the server is already running:

```bash
export SYN_CODER_BASE_URL=http://127.0.0.1:8080/v1
export SYN_CODER_MODEL=CogniCore-Qwen3.5-4B-Q4_K_M
cargo run --release -- --workspace "$PWD"
```

Example `llama-server` command:

```bash
llama-server \
  --model models/CogniCore-Qwen3.5-4B-Q4_K_M.gguf \
  --host 127.0.0.1 \
  --port 8080 \
  --ctx-size 8192 \
  --n-gpu-layers 99 \
  --parallel 1 \
  --flash-attn on \
  --batch-size 2048 \
  --ubatch-size 512 \
  --cache-type-k q8_0 \
  --cache-type-v q8_0 \
  --jinja
```

## Model

`./start-syn-coder.sh` recommends one Cognitive Core Q4_K_M model and, on an
interactive terminal, lets you download any of the others. Set
`SYN_CODER_MODEL_PRESET` to skip the menu.

| Preset | Model | Download | Tool-call text | License |
| --- | --- | ---: | --- | --- |
| `qwen` | [CogniCore Qwen3.5 4B](https://huggingface.co/S4MPL3BI4S/CogniCore-Qwen3.5-4B-GGUF) | 2.7 GB | `<tool_call><function=…>` | Apache-2.0 |
| `gemma` | [CogniCore Gemma 4 E4B](https://huggingface.co/S4MPL3BI4S/CogniCore-Gemma-4-E4B-GGUF) | 5.3 GB | `<|tool_call>call:name{…}<tool_call|>` | Apache-2.0 |
| `phi` | [CogniCore Phi-4-mini 3.8B](https://huggingface.co/S4MPL3BI4S/CogniCore-Phi-4-Mini-3.8B-GGUF) | 2.5 GB | `<|tool_call|>[…json…]<|/tool_call|>` | MIT |
| `lucy` | [CogniCore Lucy 1.7B](https://huggingface.co/S4MPL3BI4S/CogniCore-Lucy-1.7B-GGUF) | 1.1 GB | `<tool_call>{name, arguments}` | Apache-2.0 |
| `llama` | [CogniCore Llama 3.2 3B](https://huggingface.co/S4MPL3BI4S/CogniCore-Llama-3.2-3B-GGUF) | 2.0 GB | `<|python_tag|>{name, parameters}` | Llama 3.2 |
| `falcon` | [CogniCore Falcon 7B](https://huggingface.co/S4MPL3BI4S/CogniCore-Falcon-7B-GGUF) | 4.9 GB | `<tool_call>{name, arguments}` | Apache-2.0 |

How the choice is made:

- `auto` recommends `qwen` when GPU memory is at least 3,500 MiB or system RAM
  is at least 8 GB. Otherwise it recommends `lucy`.
- GPU memory comes from `nvidia-smi`. On Apple Silicon two thirds of system RAM
  counts as GPU memory. AMD and Intel GPU memory is not detected, so those
  machines follow the RAM rule unless you set the preset yourself.
- A terminal shows all six models and waits for a number. Enter keeps the
  recommendation. `SYN_CODER_MODEL_MENU=off` or a non-interactive run skips the
  question.
- Qwen stays the recommendation on a large GPU. It is the strongest agent in
  this catalog, not the largest file. Gemma needs more memory than a 4 GB GPU.
  Falcon's context is capped at 4,096 tokens.
- The harness reads the server's chat template and parses only that family's
  tool-call syntax. Structured `tool_calls` from `llama-server` are still used
  when the server provides them. Thinking stays off unless `SYN_CODER_THINKING=on`.
- None of the repositories is gated, so no Hugging Face account is needed.
- Each preset pins a repository revision and that file's SHA-256, so a download
  is verified against the publisher's own checksum.
- Context defaults to 8,192 tokens (16,384 when GPU memory is at least 16 GB).
  These models were evaluated at 4,096; the runtime compacts longer histories.

`SYN_CODER_MODEL_PATH` still points at a GGUF you already have. The startup
list itself only offers the Cognitive Core models above.

Model weights are governed by their own licenses, linked above. The Syndicoder
harness itself is MIT-licensed.

## Project layout

```text
Syndicoder/
  Cargo.toml
  LICENSE
  README.md
  start-syn-coder.sh
  .env.example
  src/main.rs           # REPL, streaming, tool loop
  src/process.rs        # bounded subprocess capture
  src/runtime.rs        # CLI, doctor/status/bench, config
  src/session.rs        # task state, journals, checkpoints
  src/storage.rs        # atomic writes, SHA-256 revisions
  src/retrieval.rs      # lexical search / outline / index
  src/python_project.rs # Python tree detection / PYTHON PROJECT block
  src/python_tools.rs   # pytest / run_python / ruff / AST fallback
  src/lsp/              # diagnostics-only Python LSP client
  profiles/             # starting-point hardware env files
  evals/                # public regression fixtures
  scripts/package.sh    # relocatable native tarball
  docs/implementation.md
  docs/assets/          # documentation screenshots
  models/               # downloaded GGUF (gitignored)
  .vendor/llama.cpp/    # auto-installed llama-server (gitignored)
```

## What's next

See [docs/implementation.md](docs/implementation.md) for the engineering list. Short version:

1. Measure `profiles/cpu-small.env` and `profiles/balanced.env` on real devices; treat current values as starting points.
2. Run `python3 evals/run.py` against each model preset with a live server and record a baseline. Keep private held-out tasks out of git.
3. Tag a relocatable 0.1 tarball from `scripts/package.sh` / the CI artifact.
4. Add REPL session list/resume; `--resume` already works for headless `run`.
5. Windows: session directories are not access-restricted the way they are on Unix (mode 0700), and non-NVIDIA GPU memory is not detected.
6. Grow evals past the four-task smoke set, including stale-edit recovery and larger multi-file refactors.

Run the additional public smoke set with
`python3 evals/run.py --tasks evals/extended_tasks.json` against a running server;
add `--list` to list its tasks. Reports include configuration and artifact hashes,
seeds, and independent validator results. Keep held-out tasks separate. A
successful syntax check does not establish behavioral correctness. Workspace
mode restricts native file paths, but project checkers execute project code and
are not a system sandbox. The [November evaluation](https://github.com/SampleBias/Syndicoder/blob/master/docs/validation/2026-11-02-harness-evaluation.md)
records results for an earlier harness revision, before the current main branch's
edge improvements.

See the [September 9 build review](https://github.com/SampleBias/Syndicoder/blob/master/docs/build-review-2026-09-09.md) for completed
fixes, release checks, and live validation results.
The [follow-up checkpoint](https://github.com/SampleBias/Syndicoder/blob/master/docs/evaluation-fixes-2026-09-09.md) records the
unfinished live-model investigation and the next experiment to run.

## License

MIT. See [LICENSE](LICENSE).
