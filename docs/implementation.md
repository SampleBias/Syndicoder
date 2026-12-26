# Harness and edge implementation

Syndicoder bounds tool execution and records checks in each session. The
September 8 delivery introduced the harness features listed below. The follow-up
[build review](https://github.com/SampleBias/Syndicoder/blob/master/docs/build-review-2026-09-09.md) records fixes and validation; remaining
work includes hardware measurements, release publication, and broader coverage.

The [follow-up evaluation checkpoint](https://github.com/SampleBias/Syndicoder/blob/master/docs/evaluation-fixes-2026-09-09.md) records
additional tool/context fixes and the unfinished live-model investigation.
Automated checks pass, but live coding readiness is not yet established.

The [September 28 edge review and implementation](https://github.com/SampleBias/Syndicoder/blob/master/docs/edge-review-2026-09-28.md)
supersedes the older tool-outcome, compaction, and verification descriptions with
typed outcomes, immutable history, bounded evidence, batching, and live measurements.
These dated reports preserve the names, commands, and model identifiers used
at the time. For current commands and upgrade paths, use the [README](../README.md).

Hardware profiles are starting points for measurement, not performance guarantees.
No model training or external publication is performed by these changes.

## Shipped

- Shared subprocess execution with concurrent bounded capture, timeouts, and cancellation (`src/process.rs`). Unix only.
- File tools plus one bash tool (`execute_bash_command`). The Python diagnostics client is not part of the agent.
- Validated tool arguments, workspace-scoped paths, atomic writes, and stale-edit SHA-256 checks (`src/storage.rs`).
- Bounded file-read cache, lexical retrieval (`search_code`, `file_outline`, `index_directory`), task state, and durable session journals (`src/retrieval.rs`, `src/session.rs`).
- Cancellation-aware streaming, per-task token/time budgets, sampling (`SYN_CODER_TEMPERATURE`, `SYN_CODER_TOP_P`, `SYN_CODER_SEED`), and token accounting.
- Portable CLI: `chat`, headless `run`, `doctor`, `status`, `config`, `bench`, `runtime`, `model` (`src/runtime.rs`).
- Permission modes: `read-only`, `workspace` (file tools inside the workspace), `trusted` (`execute_bash_command`).
- Relocatable packaging (`scripts/package.sh`), hardware profiles (`profiles/`), CI checks (`.github/workflows/check.yml`), and a small public eval suite (`evals/`).
- Source launches check the release build for freshness; packaged launchers resolve their own bundled CLI. Sessions retain an absolute journal directory across navigation, and retrieval rejects symlinks outside its root or into protected files.

## What's next

1. **Measure the hardware profiles.** Run `syn-coder bench` and device RSS/VRAM notes on a CPU-only box (`profiles/cpu-small.env`) and a machine with an accelerator (`profiles/balanced.env`). Replace the current starting-point values only after those measurements.
2. **Record a live eval baseline.** `evals/run.py --list` is what CI runs. A quality baseline needs a running `llama-server` plus a downloaded GGUF: `python3 evals/run.py --binary target/release/syn-coder`. Keep any private held-out tasks outside this repo.
3. **Publish a relocatable 0.1 package.** `scripts/package.sh` already writes `dist/`. Cut a tagged GitHub release from the CI artifact (`syn-coder-linux-x86_64`) and verify `syn-coder runtime install` / `syn-coder model install` on a machine without a checkout.
4. **Interactive session resume.** `--resume SESSION_DIR` works for `run`. The REPL should list sessions and resume one without constructing the session directory by hand.
5. **Windows hardening.** Windows is supported, but session directories are not access-restricted as they are on Unix, and only NVIDIA GPU memory is detected for model selection.
6. **Eval coverage.** The four public tasks are a regression smoke set, not a coding benchmark. Deterministic integration tests now cover permission denials, stale-edit rejection, session navigation, and Git fallback symlinks. Add live stale-edit recovery and larger multi-file refactors before treating pass rate as a model-quality signal.
