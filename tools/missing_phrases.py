"""The interface phrases the app says (L("...")) that a language's dictionaries don't have.

    python tools/missing_phrases.py <path to vi-translator-client-core> ar

The dictionaries are all in vi-translator-client-core: the desktop's (web/i18n/<code>.js), the phone
apps' (phrases/phone) and this app's (phrases/ios); a phrase missing from all of them shows in
English. Add it there.
"""
import glob
import json
import os
import re
import sys


def js_object(text):
    """The object literal of `I18N.add("xx", {...});`: JSON once whole-line comments and trailing commas are gone."""
    body = text[text.index("{") : text.rindex("}") + 1]
    body = "\n".join(l for l in body.splitlines() if not l.lstrip().startswith("//"))
    return json.loads(re.sub(r",(\s*[}\]])", r"\1", body))


core = sys.argv[1]
lang = sys.argv[2] if len(sys.argv) > 2 else "ar"
keys = set()
pat = re.compile(r'\bL\("((?:[^"\\]|\\.)*)"')
for f in glob.glob("App/**/*.swift", recursive=True):
    for m in pat.finditer(open(f, encoding="utf-8").read()):
        keys.add(m.group(1).replace('\\"', '"'))
d = js_object(open(os.path.join(core, "web", "i18n", lang + ".js"), encoding="utf-8").read())
for sub in ["phone", "ios"]:
    try:
        d.update(json.load(open(os.path.join(core, "phrases", sub, lang + ".json"), encoding="utf-8")))
    except FileNotFoundError:
        pass
missing = sorted(k for k in keys if k not in d)
print(len(keys), "phrases,", len(missing), "missing in", lang)
for k in missing:
    print(json.dumps(k, ensure_ascii=False))
