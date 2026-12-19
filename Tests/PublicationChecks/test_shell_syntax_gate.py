import shlex
import subprocess
import tempfile
import textwrap
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
CI_WORKFLOW = REPO_ROOT / ".github/workflows/ci.yml"
PRECOMMIT_CONFIG = REPO_ROOT / ".pre-commit-config.yaml"


def extract_ci_syntax_gate_script() -> str:
    lines = CI_WORKFLOW.read_text(encoding="utf-8").splitlines()
    for index, line in enumerate(lines):
        if line.strip() == "- name: Check shell script syntax":
            run_index = index + 1
            if run_index >= len(lines) or lines[run_index].strip() != "run: |":
                raise AssertionError("Expected 'run: |' immediately after Check shell script syntax")
            block_lines = []
            block_indent = None
            for body_line in lines[run_index + 1 :]:
                if not body_line.strip():
                    block_lines.append("")
                    continue
                indent = len(body_line) - len(body_line.lstrip(" "))
                if block_indent is None:
                    block_indent = indent
                if indent < block_indent:
                    break
                block_lines.append(body_line)
            return textwrap.dedent("\n".join(block_lines)).strip()
    raise AssertionError("Could not find 'Check shell script syntax' step in .github/workflows/ci.yml")


def extract_precommit_bash_syntax_entry() -> str:
    lines = PRECOMMIT_CONFIG.read_text(encoding="utf-8").splitlines()
    in_hook = False
    for line in lines:
        stripped = line.strip()
        if stripped == "- id: bash-syntax":
            in_hook = True
            continue
        if in_hook and stripped.startswith("- id:"):
            break
        if in_hook and stripped.startswith("entry:"):
            return stripped.split("entry:", 1)[1].strip()
    raise AssertionError("Could not find 'bash-syntax' hook entry in .pre-commit-config.yaml")


class ShellSyntaxGateTests(unittest.TestCase):
    def test_ci_gate_checks_every_script_and_fails_on_later_syntax_error(self):
        gate_script = extract_ci_syntax_gate_script()
        with tempfile.TemporaryDirectory() as tmp:
            scripts_dir = Path(tmp) / "scripts"
            scripts_dir.mkdir()
            first = scripts_dir / "01_valid.sh"
            second = scripts_dir / "02_later.sh"
            first.write_text("#!/usr/bin/env bash\necho ok\n", encoding="utf-8")
            second.write_text("#!/usr/bin/env bash\necho also ok\n", encoding="utf-8")

            ok = subprocess.run(
                ["bash", "-eo", "pipefail", "-c", gate_script],
                cwd=tmp,
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(ok.returncode, 0, ok.stderr)

            # Introduce a syntax error in the second script; `bash -n scripts/*.sh`
            # would silently pass because it only parses the first expanded file.
            second.write_text("#!/usr/bin/env bash\nif true; then\n  echo missing_fi\n", encoding="utf-8")
            broken = subprocess.run(
                ["bash", "-eo", "pipefail", "-c", gate_script],
                cwd=tmp,
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertNotEqual(broken.returncode, 0, "Gate must fail when a later script has a syntax error")
            self.assertIn("02_later.sh", broken.stderr)

    def test_precommit_hook_checks_every_script_and_fails_on_later_syntax_error(self):
        entry = extract_precommit_bash_syntax_entry()
        argv = shlex.split(entry)
        with tempfile.TemporaryDirectory() as tmp:
            first = Path(tmp) / "01_valid.sh"
            second = Path(tmp) / "02_later.sh"
            first.write_text("#!/usr/bin/env bash\necho ok\n", encoding="utf-8")
            second.write_text("#!/usr/bin/env bash\necho also ok\n", encoding="utf-8")

            ok = subprocess.run(
                [*argv, str(first), str(second)],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(ok.returncode, 0, ok.stderr)

            second.write_text("#!/usr/bin/env bash\nif true; then\n  echo missing_fi\n", encoding="utf-8")
            broken = subprocess.run(
                [*argv, str(first), str(second)],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertNotEqual(
                broken.returncode,
                0,
                "Pre-commit hook must fail when a later script has a syntax error",
            )
            self.assertIn("02_later.sh", broken.stderr)

    def test_repo_shell_scripts_pass_ci_gate(self):
        gate_script = extract_ci_syntax_gate_script()
        result = subprocess.run(
            ["bash", "-eo", "pipefail", "-c", gate_script],
            cwd=REPO_ROOT,
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(result.returncode, 0, result.stderr)


if __name__ == "__main__":
    unittest.main()
