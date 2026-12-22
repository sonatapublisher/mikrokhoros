#!/usr/bin/env python3
# Copyright © 2026 mikrokhoros contributors.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#   https://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.


"""Check the local build and world selectors used by benchmark-worlds.py."""

import argparse
import contextlib
from importlib.util import module_from_spec, spec_from_file_location
import io
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch


spec = spec_from_file_location("benchmark_worlds", Path(__file__).with_name("benchmark-worlds.py"))
benchmark = module_from_spec(spec)
spec.loader.exec_module(benchmark)
NAME = "khoros.exe" if os.name == "nt" else "khoros"


class BenchmarkInputs(unittest.TestCase):
    def test_resolves_an_executable_in_a_directory_with_spaces(self):
        with tempfile.TemporaryDirectory(prefix="local builds ") as directory:
            path = Path(directory) / NAME
            path.touch(mode=0o700)
            self.assertEqual(benchmark.binary_path(path), path.resolve())

    def test_rejects_absent_files_directories_and_other_programs(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            wrong = root / ("other.exe" if os.name == "nt" else "other")
            wrong.touch(mode=0o700)
            for choice in [root / NAME, wrong]:
                with self.assertRaises(argparse.ArgumentTypeError):
                    benchmark.binary_path(choice)
            (root / NAME).mkdir()
            with self.assertRaises(argparse.ArgumentTypeError):
                benchmark.binary_path(root / NAME)

    @unittest.skipIf(os.name == "nt", "POSIX permissions and symlinks")
    def test_checks_the_resolved_file_and_execute_bit(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / NAME
            path.touch(mode=0o600)
            with self.assertRaises(argparse.ArgumentTypeError):
                benchmark.binary_path(path)
            other = path.rename(path.with_name("other"))
            other.chmod(0o700)
            path.symlink_to(other)
            with self.assertRaises(argparse.ArgumentTypeError):
                benchmark.binary_path(path)

    def test_rejects_bad_selections_before_starting_the_first_build(self):
        with tempfile.TemporaryDirectory() as directory, patch.object(benchmark, "invoke") as invoke:
            first = Path(directory) / NAME
            first.touch(mode=0o700)
            for tail in [["missing"], ["--turns", "1/2"], ["--turns", "-1"],
                         ["--repeats", "0"], ["--worlds", "0"]]:
                with self.subTest(tail=tail), patch("sys.argv", ["bench", str(first), *tail]):
                    with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit) as error:
                        benchmark.main()
                    self.assertEqual(error.exception.code, 2)
            invoke.assert_not_called()

    def test_only_accepts_fresh_world_ids(self):
        valid = "1234567890abcdef" * 2
        self.assertEqual(benchmark.world_id(valid), valid)
        for choice in [None, 0, [], "", "../" + valid, valid + "\n", valid[:-1], valid + ".json"]:
            with self.subTest(choice=choice), self.assertRaises(ValueError):
                benchmark.world_id(choice)


if __name__ == "__main__":
    unittest.main()
