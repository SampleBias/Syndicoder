import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time
import unittest


ROOT = Path(__file__).resolve().parents[1]
# Resolve bash through PATH. On Windows a bare "bash" is looked up in System32
# first, which finds the WSL launcher instead of Git Bash.
BASH = shutil.which("bash") or "bash"
LAUNCHER = ROOT / "start-syn-coder.sh"


class LauncherTests(unittest.TestCase):
    def run_shell(self, code, directory, *, launcher=LAUNCHER, **extra):
        env = {k: v for k, v in os.environ.items() if not k.startswith(("SYN_CODER_", "NEMO_"))}
        env.update(extra)
        if not {"NEMO_WORKSPACE", "SYN_CODER_WORKSPACE"}.intersection(extra):
            env["SYN_CODER_WORKSPACE"] = str(directory)
        return subprocess.run([BASH, "-c", 'source "$1"; ' + code, "test", launcher.as_posix()],
                              env=env, encoding="utf-8", capture_output=True, timeout=5)

    def packaged_launcher(self, root):
        launcher = root / "libexec/syn-coder/start-syn-coder.sh"
        launcher.parent.mkdir(parents=True)
        shutil.copy2(LAUNCHER, launcher)
        return launcher

    def test_literal_config_and_environment_precedence(self):
        with tempfile.TemporaryDirectory() as directory:
            marker = Path(directory) / "must-not-exist"
            (Path(directory) / ".env").write_text(
                f'SYN_CODER_THREADS=3\nSYN_CODER_CTX=8192\nSYN_CODER_MODEL="$(touch {marker})"\nUNRELATED_APP_KEY=value\n'
            )
            result = self.run_shell('printf "%s|%s|%s" "$THREADS" "$CTX" "$SYN_CODER_MODEL"', directory, SYN_CODER_THREADS="7")
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertTrue(result.stdout.startswith("7|8192|$(touch"), result.stdout)
            self.assertFalse(marker.exists())

    def test_legacy_config_and_env_precedence(self):
        with tempfile.TemporaryDirectory() as directory:
            config = Path(directory) / "settings.env"
            text = ("NEMO_THREADS=1\nSYN_CODER_THREADS=2\nSYN_CODER_THREADS=3\n"
                    "SYN_CODER_BATCH=4\nNEMO_BATCH=5\nNEMO_PARALLEL=6\nNEMO_PARALLEL=7\n"
                    "SYN_CODER_CTX=1024\nSYN_CODER_API_KEY=file\nNEMO_MAX_TOKENS=100\n")
            config.write_text(text)
            result = self.run_shell(
                'printf "%s|%s|%s|%s|%s|%s" "$THREADS" "$BATCH" "$PARALLEL" "$CTX" '
                '"$SYN_CODER_API_KEY" "$SYN_CODER_MAX_TOKENS"', directory,
                NEMO_WORKSPACE=directory, NEMO_CONFIG=str(config), NEMO_CTX="2048",
                SYN_CODER_API_KEY="", NEMO_API_KEY="legacy", SYN_CODER_MAX_TOKENS="200",
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stdout, "2|4|6|2048||200")
            self.assertEqual(config.read_text(), text)

    def test_config_selection_prefers_canonical_environment(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            legacy, current = root / "old.env", root / "new.env"
            legacy.write_text("NEMO_THREADS=1\n")
            current.write_text("NEMO_THREADS=2\n")
            result = self.run_shell('printf "%s" "$THREADS"', root, NEMO_CONFIG=str(legacy),
                                    SYN_CODER_CONFIG=str(current))
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stdout, "2")

    def test_release_pin_cannot_escape_vendor_directory(self):
        with tempfile.TemporaryDirectory() as directory:
            result = self.run_shell("true", directory, SYN_CODER_LLAMA_RELEASE="../../elsewhere")
            self.assertNotEqual(result.returncode, 0)

    def test_model_checksum_mismatch_is_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "test.gguf"
            path.write_bytes(b"test artifact")
            result = self.run_shell("verify_model", directory, SYN_CODER_MODEL_PATH=str(path), SYN_CODER_MODEL_SHA256="0" * 64)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("checksum mismatch", result.stderr)

    def test_model_presets_pin_revision_and_checksum(self):
        with tempfile.TemporaryDirectory() as directory:
            show = 'printf "%s|%s|%s|%s|%s|%s" "$MODEL_PRESET" "$MODEL_FILE" "$MODEL_SHA256" "$MODEL_REVISION" "$HF_URL" "$CTX"'
            expected = {
                "qwen": ("S4MPL3BI4S/CogniCore-Qwen3.5-4B-GGUF", "CogniCore-Qwen3.5-4B-Q4_K_M.gguf",
                         "3725c54014d5312ca88f8b6651e0bd809f006e6378b257a5d9e9115912321ea8",
                         "0523840ad1754650d3b42f9aa305897501ccf44f", "8192"),
                "gemma": ("S4MPL3BI4S/CogniCore-Gemma-4-E4B-GGUF", "CogniCore-Gemma-4-E4B-Q4_K_M.gguf",
                          "59aa1b48abb44079764a733f79b5ced7b1ad503c82b61837e04d9d3b05fa5a17",
                          "a6cd20aa17f8d2bbd9b36fb826a93516a91b9cca", "8192"),
                "phi": ("S4MPL3BI4S/CogniCore-Phi-4-Mini-3.8B-GGUF", "CogniCore-Phi-4-Mini-3.8B-Q4_K_M.gguf",
                        "df3d95895549eebaf5cdea0ee778679886a91acce35ad4a9fa98434e0420bfd6",
                        "bf51fb434b70faf2ba201ed44f775abf5f37de60", "8192"),
                "lucy": ("S4MPL3BI4S/CogniCore-Lucy-1.7B-GGUF", "CogniCore-Lucy-1.7B-Q4_K_M.gguf",
                         "4bf71dcbe51825b0c72e3b6ba5a2f0c340221e4501b8aef2312390c9577c0a57",
                         "168e754a04fde865e59e52c652c478a3482a28c2", "8192"),
                "llama": ("S4MPL3BI4S/CogniCore-Llama-3.2-3B-GGUF", "CogniCore-Llama-3.2-3B-Q4_K_M.gguf",
                          "8a013cb4b14d5e10f699508e8e8c106160f5d290c50596b84dfee7130784d8cb",
                          "d4ebcf507a20bf833b08b850102d864003e99d0f", "8192"),
                "falcon": ("S4MPL3BI4S/CogniCore-Falcon-7B-GGUF", "CogniCore-Falcon-7B-Q4_K_M.gguf",
                           "13b49186475b9af09c82b3c831473de697564fdba09ec99074b558481f2d53dd",
                           "8eefa58d5c4851037a7b74ce89c8563959822cc2", "4096"),
            }
            for preset, (repo, file, sha, revision, ctx) in expected.items():
                result = self.run_shell(show, directory, SYN_CODER_MODEL_PRESET=preset, SYN_CODER_CTX="8192")
                self.assertEqual(result.returncode, 0, result.stderr)
                name, got_file, got_sha, got_revision, url, got_ctx = result.stdout.split("|")
                self.assertEqual(name, preset)
                self.assertEqual(got_file, file)
                self.assertEqual(got_sha, sha)
                self.assertEqual(got_revision, revision)
                self.assertEqual(got_ctx, ctx)
                self.assertIn(repo, url)
                self.assertTrue(url.endswith("/" + file), url)
                self.assertNotIn("/resolve/main/", url)
            for removed in ("small", "medium", "large", "mini", "nemotron", "gemma4"):
                result = self.run_shell("true", directory, SYN_CODER_MODEL_PRESET=removed)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("auto, qwen, gemma, phi, lucy, llama, or falcon", result.stderr)
            # A model the user chose is never checked against a preset's checksum.
            own = self.run_shell(show, directory, SYN_CODER_MODEL_PATH=str(Path(directory) / "own.gguf"))
            self.assertTrue(own.stdout.startswith("custom|own.gguf||"), own.stdout)
            moved = self.run_shell(show, directory, SYN_CODER_MODEL_PRESET="qwen", SYN_CODER_MODEL_REVISION="main")
            self.assertTrue(moved.stdout.split("|")[2] == "", moved.stdout)
            self.assertIn("/resolve/main/", moved.stdout)
            self.assertNotEqual(self.run_shell("true", directory, SYN_CODER_MODEL_PRESET="huge").returncode, 0)

    def test_recommendation_uses_qwen_when_it_fits_and_lucy_when_it_does_not(self):
        with tempfile.TemporaryDirectory() as directory:
            show = 'printf "%s|%s|%s|%s" "$(recommend_cognicore 4096 15360)" "$(recommend_cognicore 0 15360)" "$(recommend_cognicore 0 4096)" "$(default_cognicore_ctx falcon 0)"'
            result = self.run_shell(show, directory)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stdout, "qwen|qwen|lucy|4096")
            heavy = self.run_shell('printf "%s|%s" "$(default_cognicore_ctx qwen 4096)" "$(default_cognicore_ctx qwen 16000)"', directory)
            self.assertEqual(heavy.stdout, "8192|16384")

    def test_cpu_only_request_stays_on_a_small_cognicore_model(self):
        with tempfile.TemporaryDirectory() as directory:
            result = self.run_shell('printf "%s" "$MODEL_PRESET"', directory, SYN_CODER_GPU_LAYERS="0")
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn(result.stdout, ("qwen", "lucy"))

    @unittest.skipIf(os.name == "nt", "PTY-based launcher interaction test")
    def test_startup_menu_can_select_another_cognicore_model(self):
        import pty

        with tempfile.TemporaryDirectory() as directory:
            env = {k: v for k, v in os.environ.items() if not k.startswith(("SYN_CODER_", "NEMO_"))}
            env["SYN_CODER_WORKSPACE"] = directory
            script = ('source "$1"; prompt_cognicore_model; printf "%s|%s" "$MODEL_PRESET" "$MODEL_FILE"')
            master, slave = pty.openpty()
            try:
                process = subprocess.Popen(
                    [BASH, "-c", script, "test", str(ROOT / "start-syn-coder.sh")],
                    stdin=slave, stdout=slave, stderr=slave, env=env,
                )
                os.write(master, b"4\n")
                os.close(slave)
                slave = None
                self.assertEqual(process.wait(timeout=5), 0)
                output = os.read(master, 65536).decode(errors="replace")
                self.assertIn("lucy|CogniCore-Lucy-1.7B-Q4_K_M.gguf", output)
                self.assertIn("Recommended for this machine", output)
            finally:
                if slave is not None:
                    os.close(slave)
                os.close(master)

    def test_preset_models_use_their_embedded_chat_template(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            server = root / "fake-server"
            server.write_text('#!/bin/sh\nprintf "%s\\n" "$@" > "$ARGV_FILE"\n')
            server.chmod(0o755)
            args_file = root / "args"
            script = ('curl() { return 1; }; wait_for_server() { wait "$SERVER_PID"; SERVER_PID=""; }; '
                      'start_server "$WORKSPACE/fake-server"')
            for preset in ("qwen", "gemma", "phi", "lucy", "llama", "falcon"):
                with self.subTest(preset=preset):
                    result = self.run_shell(script, directory, SYN_CODER_MODEL_PRESET=preset,
                                            SYN_CODER_SERVER_LOG=str(root / "server.log"),
                                            ARGV_FILE=str(args_file))
                    self.assertEqual(result.returncode, 0, result.stderr)
                    args = args_file.read_text().splitlines()
                    self.assertNotIn("--chat-template-file", args)

    def test_model_download_failure_is_propagated(self):
        with tempfile.TemporaryDirectory() as directory:
            result = self.run_shell(
                'download_model() { return 7; }; download_model', directory,
            )
            self.assertEqual(result.returncode, 7)

    def test_model_loading_message_in_noninteractive_output(self):
        with tempfile.TemporaryDirectory() as directory:
            result = self.run_shell(
                'SERVER_PID=$$; probes=0; curl() { probes=$((probes + 1)); (( probes >= 2 )); }; '
                'sleep() { :; }; wait_for_server; SERVER_PID=""', directory,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("Loading model; waiting for llama-server", result.stderr)
            self.assertIn("Local model server is ready", result.stderr)
            self.assertNotIn("\x1b", result.stderr)

    @unittest.skipIf(os.name == "nt", "PTY-based launcher interaction test")
    def test_model_loading_spinner_is_cleared_when_ready(self):
        import pty

        with tempfile.TemporaryDirectory() as directory:
            env = {k: v for k, v in os.environ.items() if not k.startswith(("SYN_CODER_", "NEMO_"))}
            env["SYN_CODER_WORKSPACE"] = directory
            script = ('source "$1"; SERVER_PID=$$; probes=0; '
                      'curl() { probes=$((probes + 1)); (( probes >= 3 )); }; '
                      'sleep() { :; }; wait_for_server; SERVER_PID=""')
            master, slave = pty.openpty()
            try:
                process = subprocess.Popen([BASH, "-c", script, "test", str(ROOT / "start-syn-coder.sh")],
                                           stdin=slave, stdout=slave, stderr=slave, env=env)
                os.close(slave)
                slave = None
                self.assertEqual(process.wait(timeout=5), 0)
                output = os.read(master, 16384).decode(errors="replace")
                self.assertIn("Loading model... |", output)
                self.assertIn("Loading model... /", output)
                self.assertIn("\x1b[2KLocal model server is ready", output)
            finally:
                if slave is not None:
                    os.close(slave)
                os.close(master)

    def test_foreign_workspace_config_cannot_grant_privileges(self):
        with tempfile.TemporaryDirectory() as directory:
            config = Path(directory) / ".env"
            guarded = {"PERMISSION": "trusted", "PYTHON_LSP": "custom", "PYTHON_LSP_COMMAND": "custom",
                       "LAUNCHER": "custom", "LLAMA_SERVER": "custom", "LLAMA_REPO": "custom", "CLI": "custom",
                       "BASH": "custom", "VENDOR_DIR": "custom", "WORKSPACE": "custom", "CONFIG": "custom"}
            for prefix in ("SYN_CODER_", "NEMO_"):
                with self.subTest(prefix=prefix):
                    text = "".join(f"{prefix}{k}={v}\n" for k, v in guarded.items())
                    config.write_text(text + f"{prefix}CTX=4096\n{prefix}MODELS_DIR=cache path\n")
                    show = 'printf "%s|%s|%s|%s" "${SYN_CODER_PERMISSION:-}" "${SYN_CODER_LLAMA_SERVER:-}" "$CTX" "$MODELS_DIR"'
                    implicit = self.run_shell(show, directory)
                    self.assertEqual(implicit.returncode, 0, implicit.stderr)
                    self.assertEqual(implicit.stdout, "||4096|cache path")
                    for suffix in guarded:
                        self.assertIn(f"Ignoring SYN_CODER_{suffix} from", implicit.stderr)
                    explicit = self.run_shell(show, directory, **{f"{prefix}CONFIG": str(config)})
                    self.assertEqual(explicit.returncode, 0, explicit.stderr)
                    self.assertEqual(explicit.stdout, "trusted|custom|4096|cache path")

    def test_denied_canonical_value_does_not_mask_safe_legacy_setting(self):
        with tempfile.TemporaryDirectory() as directory:
            (Path(directory) / ".env").write_text("NEMO_PERMISSION=read-only\nSYN_CODER_PERMISSION=trusted\n")
            result = self.run_shell('printf "%s" "$SYN_CODER_PERMISSION"', directory)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stdout, "read-only")

    def test_source_launch_rebuilds_existing_binary(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "Cargo.toml").touch()
            binary = root / "target/release/syn-coder"
            binary.parent.mkdir(parents=True)
            binary.write_text("#!/bin/sh\nprintf 'agent\\n'\n")
            binary.chmod(0o755)
            result = self.run_shell(
                'ROOT="$WORKSPACE"; cargo() { printf "build\\n"; }; run_agent --version',
                directory,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stdout, "build\nagent\n")

    def test_source_launch_does_not_run_stale_binary_after_build_failure(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "Cargo.toml").touch()
            binary = root / "target/release/syn-coder"
            binary.parent.mkdir(parents=True)
            binary.write_text("#!/bin/sh\nprintf 'stale\\n'\n")
            binary.chmod(0o755)
            result = self.run_shell(
                'ROOT="$WORKSPACE"; cargo() { return 1; }; run_agent --version', directory,
            )
            self.assertNotEqual(result.returncode, 0)
            self.assertNotIn("stale", result.stdout)

    def test_fresh_packaged_launch_uses_new_data_root_and_sibling_binary(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            launcher = self.packaged_launcher(root)
            binary = root / "bin/syn-coder"
            binary.parent.mkdir()
            binary.write_bytes(b"#!/bin/sh\nprintf 'packaged:%s\\n' \"$SYN_CODER_MODEL\"\n")
            binary.chmod(0o755)
            data = root / "data"
            result = self.run_shell('main --version; printf "%s\\n" "$MODEL_PATH" "$VENDOR_DIR" "$SERVER_LOG"',
                                    root, launcher=launcher, XDG_DATA_HOME=str(data), SYN_CODER_ATTACH="1",
                                    SYN_CODER_MODEL_PRESET="qwen")
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertTrue(result.stderr.startswith("Syndicoder\n\n"))  # Plain fallback without the template.
            self.assertIn("Launching Syndicoder...", result.stderr)
            self.assertNotRegex(result.stderr, "NEMO_|NemoCode|nemocode")
            model_id, *paths = result.stdout.splitlines()
            self.assertEqual(model_id, "packaged:CogniCore-Qwen3.5-4B-Q4_K_M")
            dest = data / "syn-coder"
            self.assertEqual(list(map(Path, paths)), [dest / "models/CogniCore-Qwen3.5-4B-Q4_K_M.gguf",
                                                      dest / ".vendor/llama.cpp", dest / ".syn-coder-server.log"])
            self.assertTrue(dest.is_dir())
            self.assertFalse((data / "nemocode").exists())

    def test_packaged_models_reuse_files_and_partials_without_moving_them(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            launcher = self.packaged_launcher(root)
            data = root / "data"
            old = data / "nemocode/models/example.gguf"
            new = data / "syn-coder/models/example.gguf"
            old.parent.mkdir(parents=True)
            new.parent.mkdir(parents=True)
            old_partial = old.with_suffix(".gguf.partial")
            new_partial = new.with_suffix(".gguf.partial")

            def check_path(expected, action="", **extra):
                result = self.run_shell(action + 'printf "%s" "$MODEL_PATH"', root, launcher=launcher,
                                        XDG_DATA_HOME=str(data), NEMO_MODEL_FILE=old.name, **extra)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(Path(result.stdout), expected)

            old_partial.write_bytes(b"existing partial")
            check_path(old)
            new_partial.write_bytes(b"new partial")
            check_path(new)
            old.write_bytes(b"previously downloaded model")
            check_path(old, 'curl() { return 1; }; main --model-install; ')
            self.assertFalse(new.exists())
            self.assertEqual(old.read_bytes(), b"previously downloaded model")
            self.assertEqual(new_partial.read_bytes(), b"new partial")
            for env in ({"NEMO_MODELS_DIR": str(root / "explicit")}, {"SYN_CODER_MODEL_PATH": str(root / "explicit" / old.name)}):
                check_path(root / "explicit" / old.name, **env)
            new.write_bytes(b"new download")
            check_path(new)
            self.assertEqual(old.read_bytes(), b"previously downloaded model")

    def test_packaged_runtime_lookup_honors_pin_and_explicit_paths(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            launcher = self.packaged_launcher(root)
            data = root / "data"
            dirs = [data / name / ".vendor/llama.cpp" for name in ("nemocode", "syn-coder")]
            old = dirs[0] / "b101/llama-server"
            new = dirs[1] / "b102/llama-server"
            for path in (old, new):
                path.parent.mkdir(parents=True)
                path.write_text("#!/bin/sh\n")
                path.chmod(0o755)
            archive = dirs[0] / "downloads/build.tar.gz"
            archive.parent.mkdir()
            archive.write_bytes(b"previous archive")

            def lookup(code, **extra):
                return self.run_shell(code, root, launcher=launcher, XDG_DATA_HOME=str(data), **extra)

            for tag, expected in (("b101", old), ("b102", new), ("", new)):
                with self.subTest(tag=tag):
                    result = lookup('find_vendored_llama_server', SYN_CODER_LLAMA_RELEASE=tag)
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertEqual(Path(result.stdout.strip()), expected)
            cached = lookup('runtime_archive_path build.tar.gz')
            self.assertEqual(Path(cached.stdout.strip()), archive)
            self.assertEqual(archive.read_bytes(), b"previous archive")
            explicit = lookup('find_vendored_llama_server', NEMO_VENDOR_DIR=str(root / "elsewhere"))
            self.assertNotEqual(explicit.returncode, 0)
            missing = lookup('install_llama_server() { printf "unexpected install"; }; ensure_llama_server',
                             SYN_CODER_LLAMA_SERVER=str(root / "missing"))
            self.assertNotEqual(missing.returncode, 0)
            self.assertEqual(missing.stdout, "")

    def test_launcher_prints_the_shared_wordmark(self):
        with tempfile.TemporaryDirectory() as directory:
            result = self.run_shell("print_banner", directory)
            self.assertEqual(result.returncode, 0, result.stderr)
            banner = (ROOT / "templates/syn-coder-banner.txt").read_text(encoding="utf-8")
            self.assertEqual(banner, (
                " ▗▄▄▖▗▖  ▗▖▗▖  ▗▖▗▄▄▄ ▗▄▄▄▖ ▗▄▄▖ ▗▄▖ ▗▄▄▄ ▗▄▄▄▖▗▄▄▖\n"
                "▐▌    ▝▚▞▘ ▐▛▚▖▐▌▐▌  █  █  ▐▌   ▐▌ ▐▌▐▌  █▐▌   ▐▌ ▐▌\n"
                " ▝▀▚▖  ▐▌  ▐▌ ▝▜▌▐▌  █  █  ▐▌   ▐▌ ▐▌▐▌  █▐▛▀▀▘▐▛▀▚▖\n"
                "▗▄▄▞▘  ▐▌  ▐▌  ▐▌▐▙▄▄▀▗▄█▄▖▝▚▄▄▖▝▚▄▞▘▐▙▄▄▀▐▙▄▄▖▐▌ ▐▌\n"
            ))
            self.assertEqual(result.stderr, banner + "\n")


if __name__ == "__main__":
    unittest.main()
