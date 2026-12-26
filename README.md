# Syndicoder

Syndicoder is a local agent for writing code and for everyday work on this computer. A small open model runs on the machine, reads files with tools, and changes them when you ask. The whole session stays on your machine.

## Start

You need Rust (`cargo`), `curl`, `tar`, and `sha256sum` or `shasum`. Linux, macOS, and Windows all work. On Windows, use [Git Bash](https://gitforwindows.org/) and [Rust](https://rustup.rs/).

```bash
git clone https://github.com/SampleBias/Syndicoder.git
cd Syndicoder
chmod +x start-syn-coder.sh
./start-syn-coder.sh
```

The script installs `llama-server` on the first run, downloads the model you pick, checks its SHA-256, and opens the chat. A model is about 1.1 to 5.3 GB.

## Pick a model

Startup shows six Cognitive Core models and recommends one for this machine. Press Enter to keep that recommendation, or type `1` through `6`.

![Startup model menu. The script recommends CogniCore Qwen and lists six Q4_K_M models.](docs/assets/model-menu.png)

| # | Name | Size | Pick it when |
| --- | --- | ---: | --- |
| 1 | qwen, Qwen3.5 4B | 2.7 GB | Best agent in this list. Recommended on a 4 GB GPU or a 16 GB machine. |
| 2 | gemma, Gemma 4 E4B | 5.3 GB | Strong agent. Needs more memory than a 4 GB GPU. |
| 3 | phi, Phi-4-mini 3.8B | 2.5 GB | |
| 4 | lucy, Lucy 1.7B | 1.1 GB | Fastest. Recommended when the machine cannot hold Qwen. |
| 5 | llama, Llama 3.2 3B | 2.0 GB | |
| 6 | falcon, Falcon 7B | 4.9 GB | Context stays at 4,096 tokens. |

The recommendation is Qwen when GPU memory is at least 3,500 MiB or system RAM is at least 8 GB. Otherwise it is Lucy. GPU memory is read from `nvidia-smi`. On Apple Silicon, two thirds of system RAM counts as GPU memory.

A script, or `SYN_CODER_MODEL_MENU=off`, skips the question and keeps the recommendation. To choose before startup:

```bash
SYN_CODER_MODEL_PRESET=lucy ./start-syn-coder.sh
```

Presets are `auto`, `qwen`, `gemma`, `phi`, `lucy`, `llama`, and `falcon`.

## The session

After the model loads, the chat lists the tools and the commands. This example is Lucy. The same screen follows any of the six models.

![Session welcome. Tools, filesystem commands, file operations, and the prompt.](docs/assets/session-welcome.png)

Type the task in plain language. The agent reads what is on disk, then edits. It makes one tool call, waits for the result, and continues.

```text
You [SYN-Coder]> /cd ~/notes
You [notes]> Read TODO.txt and add milk
You [notes]> exit
```

`You [name]>` is the current folder.

### Commands

| You type | What happens |
| --- | --- |
| `/pwd` | Show the working directory |
| `/cd path` | Change directory |
| `!` | Open a bash shell |
| `!cd path` | Change directory, one shot |
| `!ls -la` | Run one bash command |
| `Tab` | Complete a path |
| `/add path/to/file` | Include one file |
| `/add path/to/folder` | Include a source tree |
| `Ctrl+I` or `Ctrl+C` | Stop the agent and tell it what to do next |
| `exit` or `quit` | End the session |

File tools do the same work. Bash is for what they cannot do. The `!` line is you typing. The model runs a command only in trusted mode, through `execute_bash_command`.

### Tools

| Tool | What it does |
| --- | --- |
| `read_file` | Read a file before you change it |
| `list_directory` | See what is on disk |
| `search_code` | Find text in the workspace |
| `edit_file` | Change a file it already read |
| `execute_bash_command` | Trusted mode only, when the file tools cannot do the job |

It can also create a new file. `create_file` leaves an existing file alone. `edit_file` needs the exact current text, so the agent reads first.

### While it is working

Press **Ctrl+I** to stop a reply or a tool and steer the same task. **Ctrl+C** and **Tab** do the same thing while the agent is busy, because many terminals send Tab as Ctrl+I. Type the correction and press Enter. An empty line means continue. Press Ctrl+C again at that prompt to quit.

Files it already wrote stay written. A long bash command is stopped.

```text
You [SYN-Coder]> Write a short note in notes/today.md
^I
── Interrupted ──
Enter guidance for the agent. Empty line = continue without notes.
Guide [SYN-Coder]> Keep it to three lines
Guidance recorded — resuming.
```

## What it is allowed to do

| Mode | Files | Bash from the model |
| --- | --- | --- |
| `read-only` | Read | Off |
| `workspace` | Read and write inside the project | Off |
| `trusted` (default) | Any path | On |

Trusted mode runs with your user account, including paths outside the project. To keep writes inside the project:

```bash
SYN_CODER_PERMISSION=workspace ./start-syn-coder.sh
```

These modes choose which tools the agent is offered. They are not a system sandbox.

A file change is recorded as unverified. Syndicoder keeps the journal of what ran. It does not run a separate test for you. The reply should say what changed and what it actually ran.

## One task, no chat

After the launcher has built the program:

```bash
./target/release/syn-coder run --workspace ~/notes --prompt "Add a line to TODO.txt"
```

That prints one JSON result. `completed_unverified` means files changed and no separate check was recorded. `syn-coder doctor`, `status`, and `bench` inspect the setup.

## Settings

Copy `.env.example` to `.env` for settings you want every time. A variable in the environment wins over the file.

| Variable | Default | Meaning |
| --- | --- | --- |
| `SYN_CODER_MODEL_PRESET` | `auto` | `qwen`, `gemma`, `phi`, `lucy`, `llama`, `falcon`, or `auto` |
| `SYN_CODER_MODEL_MENU` | on | `off` skips the model list |
| `SYN_CODER_PERMISSION` | `trusted` | `read-only`, `workspace`, or `trusted` |
| `SYN_CODER_CTX` | `8192` | Context length. `16384` when GPU memory is at least 16 GB. Falcon stays at `4096`. |
| `SYN_CODER_GPU_LAYERS` | `auto` | `0` keeps the model on the CPU |
| `SYN_CODER_THINKING` | `off` | `on` lets the model think. That text is never run as a tool. |

CPU-only:

```bash
SYN_CODER_GPU_LAYERS=0 SYN_CODER_CTX=8192 ./start-syn-coder.sh
```

`profiles/cpu-small.env` and `profiles/balanced.env` are starting points. Measure them on the machine before you rely on them. Every other variable is in [`.env.example`](.env.example).

A `.env` file the program finds inside a project cannot turn trusted mode on by itself. Set permission in the shell, or pass a file you chose:

```bash
SYN_CODER_CONFIG=/path/to/settings.env ./start-syn-coder.sh
```

## Where things are

| Path | What it is |
| --- | --- |
| `models/` | Downloaded weights |
| `.vendor/llama.cpp/` | `llama-server`, installed on first launch |
| `~/.local/state/syn-coder/sessions/` | Saved chats |
| `http://127.0.0.1:8080/v1` | The local server |

If `llama-server` is already on your `PATH`, that binary is used.

### An older NemoCode install

Rename `NEMO_` settings to `SYN_CODER_` when you can. A `NEMO_` value already exported in the environment still wins over `SYN_CODER_` in `.env`. New chats are stored under `~/.local/state/syn-coder/sessions/`. To continue an old chat, leave its folder where it is and run `syn-coder run --workspace ORIGINAL_WORKSPACE --resume ORIGINAL_PATH`. If a model or `llama-server` is missing from the new cache, the launcher uses the old `nemocode` copy in place.

## Models and license

Each model is a Q4_K_M GGUF from S4MPL3BI4S. The download is checked against the publisher's SHA-256. The repositories are public.

- [CogniCore Qwen3.5 4B](https://huggingface.co/S4MPL3BI4S/CogniCore-Qwen3.5-4B-GGUF) — Apache-2.0
- [CogniCore Gemma 4 E4B](https://huggingface.co/S4MPL3BI4S/CogniCore-Gemma-4-E4B-GGUF) — Apache-2.0
- [CogniCore Phi-4-mini 3.8B](https://huggingface.co/S4MPL3BI4S/CogniCore-Phi-4-Mini-3.8B-GGUF) — MIT
- [CogniCore Lucy 1.7B](https://huggingface.co/S4MPL3BI4S/CogniCore-Lucy-1.7B-GGUF) — Apache-2.0
- [CogniCore Llama 3.2 3B](https://huggingface.co/S4MPL3BI4S/CogniCore-Llama-3.2-3B-GGUF) — Llama 3.2
- [CogniCore Falcon 7B](https://huggingface.co/S4MPL3BI4S/CogniCore-Falcon-7B-GGUF) — Apache-2.0

The harness is MIT. See [LICENSE](LICENSE). Engineering notes are in [docs/implementation.md](docs/implementation.md).
