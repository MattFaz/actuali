"""Run with python3 dev/scripts/test_check_wallet_linkage.py."""

import contextlib
import importlib.util
import io
from pathlib import Path
import plistlib
import tempfile
import unittest
from unittest import mock


SCRIPT = Path(__file__).with_name("check-wallet-linkage.py")
SPEC = importlib.util.spec_from_file_location("check_wallet_linkage", SCRIPT)
linkage = importlib.util.module_from_spec(SPEC)
assert SPEC.loader is not None
SPEC.loader.exec_module(linkage)

WEAK = "(undefined) weak external _transaction (from FinanceKit)"
STRONG = "(undefined) external _picker (from FinanceKitUI)"
LOAD = """Load command 3
          cmd LC_LOAD_DYLIB
      cmdsize 88
         name /System/Library/Frameworks/FinanceKit.framework/FinanceKit (offset 24)
"""
WEAK_LOAD = LOAD.replace("LC_LOAD_DYLIB", "LC_LOAD_WEAK_DYLIB")


class WalletLinkageTests(unittest.TestCase):
    def test_only_undefined_wallet_symbols_count(self):
        output = f"""{WEAK}
          {STRONG}
          (undefined) external _other (from Foundation)
          (__TEXT,__text) external _local (from FinanceKit)
        """
        self.assertEqual(linkage.required_imports(output), ([STRONG], 2))

    def test_load_command_applies_only_to_its_framework(self):
        output = (
            LOAD.replace("FinanceKit", "Foundation")
            + WEAK_LOAD
            + LOAD.replace("FinanceKit", "FinanceKitUI")
        )
        self.assertEqual(linkage.required_loads(output), ["LC_LOAD_DYLIB for FinanceKitUI"])

    def run_check(self, symbols="", loads="", extension_loads=""):
        with tempfile.TemporaryDirectory() as directory:
            app = Path(directory) / "Actuali.app"
            widget = app / "PlugIns" / "Widget.appex"
            widget.mkdir(parents=True)
            for bundle in (app, widget):
                with (bundle / "Info.plist").open("wb") as info:
                    plistlib.dump({"CFBundleExecutable": bundle.stem}, info)
            (app / "Actuali.debug.dylib").touch()

            def xcrun(args, *, text):
                tool, binary = args[:3], Path(args[3])
                if tool == ["xcrun", "nm", "-m"]:
                    return symbols if binary.name == "Actuali.debug.dylib" else ""
                self.assertEqual(tool, ["xcrun", "otool", "-l"])
                return extension_loads if binary.parent == widget else loads

            output = io.StringIO()
            with mock.patch.object(linkage.subprocess, "check_output", xcrun):
                with contextlib.redirect_stdout(output):
                    return linkage.check(app), output.getvalue()

    def test_weak_imports_and_loads_pass(self):
        self.assertEqual(self.run_check(WEAK, WEAK_LOAD)[0], 0)

    def test_missing_imports_fail(self):
        self.assertEqual(self.run_check()[0], 1)

    def test_strong_debug_symbol_fails(self):
        status, message = self.run_check(STRONG, WEAK_LOAD)
        self.assertEqual(status, 1)
        self.assertIn(f"Actuali.debug.dylib: {STRONG}", message)

    def test_strong_extension_load_fails_even_with_weak_symbols(self):
        status, message = self.run_check(WEAK, WEAK_LOAD, LOAD)
        self.assertEqual(status, 1)
        self.assertIn("PlugIns/Widget.appex/Widget: LC_LOAD_DYLIB for FinanceKit", message)


if __name__ == "__main__":
    unittest.main()
