"""Prove ordinary Android source input never reaches GPL ASR implementation."""
import re
from pathlib import Path
root=Path(__file__).resolve().parents[2]
lib=(root/'lib').resolve()
# App source uses simple relative or package:folio imports, exports and parts.
uri=re.compile(r"^\s*(?:import|export|part)\s+['\"]([^'\"]+)['\"]",re.M)
def closure(entry):
    visited=set()
    todo=[(lib/entry).resolve()]
    while todo:
        path=todo.pop()
        if path in visited:continue
        if not path.is_relative_to(lib):raise ValueError(f"Local import escapes lib: {path}")
        visited.add(path)
        text=path.read_text(encoding="utf-8")
        for value in uri.findall(text):
            if value.startswith("package:folio/"):
                todo.append((lib/value.split("/",1)[1]).resolve())
            elif ":" not in value:
                todo.append((path.parent/value).resolve())
    return visited
standard=closure("main.dart")
voice=closure("main_voice.dart")
gpl={p for p in lib.rglob("*.dart") if "SPDX-License-Identifier: GPL-3.0-or-later" in p.read_text(encoding="utf-8")}
assert not standard & gpl, f"Standard entrypoint reaches GPL code: {standard & gpl}"
expected={lib/p for p in ["main_voice.dart","ui/voice_transcription.dart","data/tinyasr_engine.dart","data/tinyasr_model.dart"]}
assert expected <= voice, f"Speech source entrypoint missing: {expected-voice}"
assert expected <= gpl
print(f"Standard: {len(standard)} local Dart sources, 0 GPL ASR sources. Voice: {len(voice)} local sources, all {len(expected)} GPL ASR sources reached.")
