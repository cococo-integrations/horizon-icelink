#!/usr/bin/env python3
"""Run the CLI plugin's tests offline. `cococo test` does not find them itself,
so this wraps the plugin's library in a disposable project."""
from pathlib import Path
import shutil
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
plugin = root / "plugins/horizon-icelink"

with tempfile.TemporaryDirectory(prefix="icelink-plugin-") as folder:
    target = Path(folder)
    shutil.copyfile(plugin / "lib/commands.lua", target / "commands.lua")
    shutil.copyfile(plugin / "tests/commands.test.lua", target / "commands.test.lua")
    (target / "main.cococo").write_text(
        'integration_library "plugin" {\n  name = "plugin"\n'
        '  source = file("commands.lua")\n  source.test = file("commands.test.lua")\n}\n')
    result = subprocess.run(["cococo", "test", "--schema", str(root / "validation/platform.graphql"),
                             "--schema-dir", str(root / "validation/schemas"), str(target)])
raise SystemExit(result.returncode)
