import os
import tempfile
import unittest
from unittest import mock

import trader_install as ti


def make_terminal(root, name, program_text, encoding="utf-16"):
    """A fake MetaTrader data folder and program folder, with origin.txt written as MetaTrader does."""
    data = os.path.join(root, "MetaQuotes", "Terminal", name)
    program = os.path.join(root, "programs", name)
    os.makedirs(data)
    os.makedirs(program)
    with open(os.path.join(data, "origin.txt"), "wb") as handle:
        handle.write(program.encode(encoding))
    with open(os.path.join(program, "metaeditor64.exe"), "wb") as handle:
        handle.write(b"x")
    return data, program


class TraderInstallTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = self.tmp.name
        self.source = os.path.join(self.root, "src.mq5")
        with open(self.source, "w") as handle:
            handle.write("// ea")

    def tearDown(self):
        self.tmp.cleanup()

    def test_finds_only_folders_with_origin(self):
        data, _ = make_terminal(self.root, "AAA", "")
        os.makedirs(os.path.join(self.root, "MetaQuotes", "Terminal", "junk"))
        self.assertEqual(ti.terminal_data_dirs(self.root), [data])

    def test_no_terminal_folder_gives_empty_list(self):
        self.assertEqual(ti.terminal_data_dirs(self.root), [])

    def test_origin_read_in_utf16_and_utf8(self):
        data, program = make_terminal(self.root, "U16", "", encoding="utf-16")
        self.assertEqual(ti.program_dir(data), program)
        data8, program8 = make_terminal(self.root, "U8", "", encoding="utf-8")
        self.assertEqual(ti.program_dir(data8), program8)

    def test_missing_program_folder_is_none(self):
        data, program = make_terminal(self.root, "GONE", "")
        os.remove(os.path.join(program, "metaeditor64.exe"))
        os.rmdir(program)
        self.assertIsNone(ti.program_dir(data))

    def test_install_copies_source_writes_config_and_reports_ready(self):
        data, program = make_terminal(self.root, "T1", "")
        with mock.patch.object(ti, "compile_expert", return_value=(True, "")) as compile_:
            line = ti.install_in(data, self.source, "https://oasis.example", "ocx_key")
        target = os.path.join(data, ti.EXPERTS_DIR, ti.EA_NAME + ".mq5")
        self.assertTrue(os.path.isfile(target))
        with open(os.path.join(data, ti.FILES_DIR, ti.CONFIG_NAME)) as handle:
            self.assertEqual(handle.read(), "https://oasis.example\nocx_key\n")
        compile_.assert_called_once_with(program, target)
        self.assertIn("ready", line)
        self.assertNotIn("ocx_key", line)

    def test_failed_compile_tells_the_user_what_to_do(self):
        data, _ = make_terminal(self.root, "T2", "")
        with mock.patch.object(ti, "compile_expert", return_value=(False, "")):
            line = ti.install_in(data, self.source, "", "")
        self.assertIn("F7", line)
        self.assertFalse(os.path.exists(os.path.join(data, ti.FILES_DIR, ti.CONFIG_NAME)))

    def test_update_overwrites_previous_copy(self):
        data, _ = make_terminal(self.root, "T3", "")
        with mock.patch.object(ti, "compile_expert", return_value=(True, "")):
            ti.install_in(data, self.source, "https://a", "ocx_1")
            with open(self.source, "w") as handle:
                handle.write("// newer")
            ti.install_in(data, self.source, "https://b", "ocx_2")
        with open(os.path.join(data, ti.EXPERTS_DIR, ti.EA_NAME + ".mq5")) as handle:
            self.assertEqual(handle.read(), "// newer")
        with open(os.path.join(data, ti.FILES_DIR, ti.CONFIG_NAME)) as handle:
            self.assertEqual(handle.read(), "https://b\nocx_2\n")

    def test_install_all_with_no_terminal_says_so(self):
        lines = ti.install_all(self.root, self.source, "", "")
        self.assertEqual(len(lines), 1)
        self.assertIn("No MetaTrader 5", lines[0])

    def test_install_all_covers_every_terminal(self):
        make_terminal(self.root, "A", "")
        make_terminal(self.root, "B", "")
        with mock.patch.object(ti, "compile_expert", return_value=(True, "")):
            lines = ti.install_all(self.root, self.source, "", "")
        self.assertEqual(len(lines), 2)


if __name__ == "__main__":
    unittest.main()
