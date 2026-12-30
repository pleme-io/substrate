import os
import subprocess

from src import tick, tock


def test_it_says():
    assert tick.say("x") == tock.say("x") == "says: x\n"


def test_a_named_program_is_there():
    assert subprocess.run(["hello"], capture_output=True, check=False).returncode == 0


def test_a_script_starts_and_the_root_belongs_to_somebody(tmp_path):
    script = tmp_path / "say"
    script.write_text("#!/usr/bin/env sh\necho said\n")
    script.chmod(0o755)
    assert subprocess.run([script], capture_output=True, check=True).stdout == b"said\n"
    assert os.stat("/").st_uid in {0, os.getuid()}
