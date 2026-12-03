import importlib.util
from pathlib import Path
import unittest
from unittest.mock import patch


spec = importlib.util.spec_from_file_location("syn_coder_eval", Path(__file__).resolve().parents[1] / "evals/run.py")
runner = importlib.util.module_from_spec(spec)
spec.loader.exec_module(runner)


class ToolOutcomeTests(unittest.TestCase):
    def test_report_uses_the_same_inherited_model_as_the_cli(self):
        with patch.dict(runner.os.environ, {"NEMO_MODEL": "legacy"}, clear=True):
            self.assertEqual(runner.inherited_setting("MODEL"), "legacy")
            runner.os.environ["SYN_CODER_MODEL"] = "canonical"
            self.assertEqual(runner.inherited_setting("MODEL"), "canonical")

    def test_failure_in_structured_checker_output_is_counted(self):
        events = [
            {"kind": "tool_finished", "data": {"outcome": {"schema_version": 1, "status": status}}}
            for status in ("failed", "timed_out", "unavailable", "success")
        ]
        self.assertEqual(runner.summarize_events(events)["tool_errors"], 3)


if __name__ == "__main__":
    unittest.main()
