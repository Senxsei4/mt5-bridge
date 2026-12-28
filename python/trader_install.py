"""Puts DegenViewTrader into every MetaTrader 5 on this computer, compiled and ready to drag onto a chart.

Each terminal keeps its data folder under %APPDATA%\\MetaQuotes\\Terminal\\<id>, and that folder's
origin.txt names the program folder, where metaeditor64.exe lives. The expert advisor source goes
to MQL5\\Experts\\DegenView, and MetaEditor compiles it there. The Oasis address and trade key go to
MQL5\\Files\\DegenView\\trader.txt, which the expert advisor reads, so nothing is typed into its inputs.
"""

from __future__ import annotations

import os
import shutil
import subprocess
import sys
from typing import List, Optional, Sequence, Tuple

EA_NAME = "DegenViewTrader"
EXPERTS_DIR = os.path.join("MQL5", "Experts", "DegenView")
FILES_DIR = os.path.join("MQL5", "Files", "DegenView")
CONFIG_NAME = "trader.txt"
COMPILE_SECONDS = 120
NO_WINDOW = 0x08000000 if os.name == "nt" else 0


def bundled_source() -> str:
    """The expert advisor source packed inside the exe, or beside this file when run from source."""
    base = getattr(sys, "_MEIPASS", None) or os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
    return os.path.join(base, "mql5", EA_NAME + ".mq5")


def terminal_data_dirs(appdata: str) -> List[str]:
    """The data folders of the MetaTrader 5 installs that have run on this computer."""
    base = os.path.join(appdata, "MetaQuotes", "Terminal")
    if not os.path.isdir(base):
        return []
    return [d for d in (os.path.join(base, n) for n in sorted(os.listdir(base)))
            if os.path.isfile(os.path.join(d, "origin.txt"))]


def program_dir(data_dir: str) -> Optional[str]:
    """The program folder a data folder belongs to, from its origin.txt (UTF-16 or UTF-8)."""
    try:
        raw = open(os.path.join(data_dir, "origin.txt"), "rb").read()
    except OSError:
        return None
    if raw[:2] in (b"\xff\xfe", b"\xfe\xff"):
        text = raw.decode("utf-16")
    else:
        text = raw.decode("utf-8", errors="replace")
    found = text.strip().strip("\x00 \r\n\t")
    return found if found and os.path.isdir(found) else None


def write_config(data_dir: str, url: str, key: str) -> None:
    """The Oasis address and trade key, one per line. The file is only as private as the user's own folder."""
    folder = os.path.join(data_dir, FILES_DIR)
    os.makedirs(folder, exist_ok=True)
    with open(os.path.join(folder, CONFIG_NAME), "w", encoding="utf-8", newline="\n") as handle:
        handle.write(f"{url.strip()}\n{key.strip()}\n")


def compile_expert(program: str, source: str) -> Tuple[bool, str]:
    """Compiles the source with MetaEditor. Returns whether the .ex5 now exists, and the compiler's log."""
    editor = os.path.join(program, "metaeditor64.exe")
    if not os.path.isfile(editor):
        return False, "MetaEditor was not found in the MetaTrader folder."
    log = source + ".compile.log"
    try:
        subprocess.run([editor, f"/compile:{source}", f"/log:{log}"], timeout=COMPILE_SECONDS,
                       creationflags=NO_WINDOW, check=False)
    except (OSError, subprocess.SubprocessError) as error:
        return False, f"MetaEditor did not run: {error}"
    compiled = os.path.splitext(source)[0] + ".ex5"
    text = ""
    if os.path.isfile(log):
        with open(log, encoding="utf-16", errors="replace") as handle:
            text = handle.read()
    return os.path.isfile(compiled), text


def install_in(data_dir: str, source: str, url: str, key: str) -> str:
    """Installs into one terminal. Returns a line for the window saying what happened."""
    program = program_dir(data_dir)
    if program is None:
        return f"{os.path.basename(data_dir)}: its program folder is missing; reinstall that MetaTrader 5."
    folder = os.path.join(data_dir, EXPERTS_DIR)
    os.makedirs(folder, exist_ok=True)
    target = os.path.join(folder, EA_NAME + ".mq5")
    shutil.copyfile(source, target)
    if url.strip() and key.strip():
        write_config(data_dir, url, key)
    ok, _ = compile_expert(program, target)
    where = os.path.basename(program)
    if not ok:
        return f"{where}: copied, but it did not compile. Open MetaEditor, open {EA_NAME}.mq5 and press F7."
    return f"{where}: {EA_NAME} is ready. Refresh the Navigator and drag it onto a chart."


def install_all(appdata: str, source: str, url: str, key: str) -> List[str]:
    """Installs into every MetaTrader 5 found. Returns one line per terminal, or one line if none."""
    dirs = terminal_data_dirs(appdata)
    if not dirs:
        return ["No MetaTrader 5 found on this computer. Start it once, then press Install again."]
    lines = []
    for d in dirs:
        try:
            lines.append(install_in(d, source, url, key))
        except OSError as error:
            lines.append(f"{os.path.basename(d)}: could not install ({error}).")
    return lines
