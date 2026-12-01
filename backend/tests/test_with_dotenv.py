import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "scripts" / "with_dotenv.py"


class DotenvTests(unittest.TestCase):
    def test_quotes_comments_escapes_and_process_precedence(self):
        content = """# comment
export QUOTED=\"value with spaces and $literal\" # trailing comment
SINGLE='single $value # literal'
ESCAPED=\"line\\nvalue\\t\\\"quoted\\\"\"
HASH=abc#literal
COMMENTED=abc # comment
EMPTY=
PRECEDENCE=file
"""
        with tempfile.TemporaryDirectory() as directory:
            env_file = Path(directory) / "test.env"
            env_file.write_text(content)
            code = (
                "import os; "
                "assert os.environ['QUOTED'] == 'value with spaces and $literal'; "
                "assert os.environ['SINGLE'] == 'single $value # literal'; "
                "assert os.environ['ESCAPED'] == 'line\\nvalue\\t\"quoted\"'; "
                "assert os.environ['HASH'] == 'abc#literal'; "
                "assert os.environ['COMMENTED'] == 'abc'; "
                "assert os.environ['EMPTY'] == ''; "
                "assert os.environ['PRECEDENCE'] == 'process'"
            )
            env = os.environ.copy()
            env["PRECEDENCE"] = "process"
            subprocess.run([sys.executable, str(SCRIPT), str(env_file), sys.executable, "-c", code], check=True, env=env)

    def test_missing_file_and_malformed_line_fail(self):
        with tempfile.TemporaryDirectory() as directory:
            missing = Path(directory) / "missing.env"
            result = subprocess.run([sys.executable, str(SCRIPT), str(missing), sys.executable, "-c", "pass"], capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            env_file = Path(directory) / "bad.env"
            env_file.write_text("NOT AN ASSIGNMENT\n")
            result = subprocess.run([sys.executable, str(SCRIPT), str(env_file), sys.executable, "-c", "pass"], capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertNotIn("NOT AN ASSIGNMENT", result.stdout)


if __name__ == "__main__":
    unittest.main()
