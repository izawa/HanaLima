#!/usr/bin/env python3
"""Writes docs/generated/ui-map.md: the app's screens and their labels, for a user's AI assistant.

    scripts/make-ui-map.py            # extract strings, then write the map
    scripts/make-ui-map.py --check    # fail if the committed map is out of date

The labels are the compiler's own extraction (scripts/extract-strings.sh: every localizable
literal with its line and column), so the keys are exactly what the catalog translates. This
script only adds where each label sits: the view type and the view-building member (a `var … some
View` or a `func … -> some View`) around it, what kind of control it is (from the code just before
the literal), and which view types each type shows. When a control is shown or enabled is left to
the source: every line carries its file and line number.

Literals outside the app's screen types (models, LimaKit, NetworkKit…: error messages, reasons for
refusing) go to docs/generated/ui-messages.md. The driver's screen window is another package; its
menu labels are read from its text(Japanese, English) pairs.
"""
import json
import pathlib
import re
import subprocess
import sys
from collections import defaultdict

ROOT = pathlib.Path(__file__).resolve().parent.parent
SOURCES = ROOT / "Sources"
APP = "Sources/HanaLima/"
DRIVER_WINDOW = ROOT / "Driver/Sources/lima-driver-hanalima/DisplayWindow.swift"
CATALOG = ROOT / "Resources/Localizable.xcstrings"
OUT = ROOT / "docs/generated/ui-map.md"
MESSAGES = ROOT / "docs/generated/ui-messages.md"

# What kind of control a literal labels, from the code just before it on the same line.
# First match wins, so the more specific patterns come first.
ROLES = [
    (r"\.help\(\s*$", "ヘルプ"),
    (r"\.navigationTitle\(\s*$", "タイトル"),
    (r"\.alert\(\s*$", "アラート"),
    (r"\.confirmationDialog\(\s*$", "確認"),
    (r"\bCommandMenu\(\s*$", "メニュー"),
    (r"\bWindow\(\s*$", "ウインドウ"),
    (r"\bButton\(\s*$", "ボタン"),
    (r"\bToggle\(\s*$", "スイッチ"),
    (r"\bPicker\(\s*$", "選択"),
    (r"\bMenu\(\s*$", "メニュー"),
    (r"\bSection\(\s*$", "区画"),
    (r"\bLabeledContent\(\s*$", "項目"),
    (r"\bTextField\(\s*$", "入力欄"),
    (r"\bSecureField\(\s*$", "入力欄"),
    (r"\bNumberField\(title:\s*Text\(\s*$", "入力欄"),
    (r"\bStepper\(\s*$", "増減"),
    (r"\bDisclosureGroup\(\s*$", "開閉"),
    (r"\bLabel\(\s*$", "ラベル"),
    (r"\bText\(\s*$", "文"),
    (r"\bNSMenuItem\(title:\s*$", "メニュー項目"),
    (r"\bMenuAction\.item\(String\(localized:\s*$", "メニュー項目"),
    (r"(?:prompt|placeholder):\s*$", "入力欄の例"),
    (r"(?:title|message):\s*$", "文"),
]


def scan(text):
    """Yields (index, char) for code outside comments and string literals, including the code in
    string interpolations, so braces can be counted."""
    i, n = 0, len(text)
    stack = []  # one entry per open string: its closing delimiter; interpolation depth below it
    while i < n:
        c = text[i]
        if stack and stack[-1][0] != "code":
            delim = stack[-1][0]
            if c == "\\" and text.startswith("\\(", i):
                stack.append(["code", 0])
                i += 2
                continue
            if c == "\\":
                i += 2
                continue
            if text.startswith(delim, i):
                stack.pop()
                i += len(delim)
                continue
            i += 1
            continue
        if text.startswith("//", i):
            i = text.find("\n", i)
            i = n if i < 0 else i
            continue
        if text.startswith("/*", i):
            j = text.find("*/", i + 2)
            i = n if j < 0 else j + 2
            continue
        if text.startswith('"""', i):
            stack.append(['"""'])
            i += 3
            continue
        if c == '"':
            stack.append(['"'])
            i += 1
            continue
        if stack:  # code inside an interpolation
            if c == "(":
                stack[-1][1] += 1
            elif c == ")":
                if stack[-1][1] == 0:
                    stack.pop()
                    i += 1
                    continue
                stack[-1][1] -= 1
        yield i, c
        i += 1


def blocks(text):
    """Maps each '{' to its '}' (indices), skipping strings and comments."""
    pairs, open_ = {}, []
    for i, c in scan(text):
        if c == "{":
            open_.append(i)
        elif c == "}" and open_:
            pairs[open_.pop()] = i
    return pairs


TYPE_DECL = re.compile(r"\b(?:struct|final class|class|enum|extension)\s+(\w+)[^{]*\{")
MEMBER_DECL = re.compile(
    r"\b(?:var\s+(\w+)\s*:\s*some\s+(?:View|Scene|Commands)|func\s+(\w+)\s*\([^{]*?->\s*some\s+(?:View|Scene))[^{]*\{")


def line_of(text, index):
    return text.count("\n", 0, index) + 1


def declarations(text, pairs, pattern, name):
    out = []
    for m in pattern.finditer(text):
        start = m.end() - 1
        if start in pairs:
            out.append((name(m), line_of(text, m.start()), line_of(text, pairs[start])))
    return out


def innermost(spans, line):
    found = [s for s in spans if s[1] <= line <= s[2]]
    return min(found, key=lambda s: s[2] - s[1]) if found else None


# A Text that is the label of the control opened on the line above (`Toggle(isOn: …) {`).
ENCLOSING = [
    (r"\bToggle\b.*\{\s*$", "スイッチ"),
    (r"\bButton\b.*\{\s*$", "ボタン"),
    (r"\bMenu\b.*\{\s*$", "メニュー"),
    (r"\bPicker\b.*\{\s*$", "選択"),
    (r"\bDisclosureGroup\b.*\{\s*$", "開閉"),
    (r"\bheader:\s*\{\s*$", "区画"),
    (r"\blabel:\s*\{\s*$", "ラベル"),
]


def role(prefix, above=""):
    for pattern, name in ROLES:
        if re.search(pattern, prefix):
            if name == "文" and prefix.strip() == "Text(":
                for enclosing, label in ENCLOSING:
                    if re.search(enclosing, above):
                        return label
            return name
    return "文字列"


def load_catalog():
    """Returns localized(key, language): the catalog's value, or None."""
    strings = json.loads(CATALOG.read_text())["strings"]

    def localized(key, language):
        unit = strings.get(key, {}).get("localizations", {}).get(language, {})
        if "stringUnit" in unit:
            return unit["stringUnit"]["value"]
        plural = unit.get("variations", {}).get("plural", {})
        return plural.get("other", {}).get("stringUnit", {}).get("value")
    return localized


def readable(text):
    """Format specifiers as placeholders a reader can follow, and `%%` as the `%` it shows."""
    text = re.sub(r"%(?:\d+\$)?(?:lld|ld|d|@|f|\.\d+f)", "…", text).replace("%%", "%")
    return text.replace("\r", "").replace("\n", " ")


def extract():
    """Runs the extraction build; its diagnostics go to stderr as they are."""
    run = subprocess.run([str(ROOT / "scripts/extract-strings.sh")], stdout=subprocess.PIPE, text=True)
    if run.returncode != 0:
        sys.exit("✗ could not extract the strings (scripts/extract-strings.sh failed, see above)")
    return pathlib.Path(run.stdout.strip())


def collect(stringsdata):
    """Every non-empty literal of our own sources, by the type (name, file) around it."""
    localized = load_catalog()
    types = {}            # (name, file) -> {"name", "file", "line", "items"}
    loose = []            # literals outside any type
    sources = {}
    for f in sorted(stringsdata.glob("*.stringsdata")):
        data = json.loads(f.read_text())
        src = pathlib.Path(data["source"])
        if not src.is_file() or SOURCES not in src.parents:
            continue
        rel = src.relative_to(ROOT).as_posix()
        text = sources.setdefault(rel, src.read_text())
        lines = text.split("\n")
        pairs = blocks(text)
        tdecls = declarations(text, pairs, TYPE_DECL, lambda m: m.group(1))
        mdecls = declarations(text, pairs, MEMBER_DECL, lambda m: m.group(1) or m.group(2))
        for entries in data["tables"].values():
            for e in entries:
                key = e["key"]
                if not key.strip():
                    continue
                ln, col = e["location"]["startingLine"], e["location"]["startingColumn"]
                # The compiler's column counts UTF-8 bytes.
                prefix = lines[ln - 1].encode()[: col - 1].decode(errors="ignore")
                above = next((l for l in reversed(lines[: ln - 1]) if l.strip()), "")
                item = dict(line=ln, ja=localized(key, "ja") or key, en=localized(key, "en"),
                            role=role(prefix, above))
                owner = innermost(tdecls, ln)
                if not owner:
                    loose.append(dict(item, file=rel))
                    continue
                t = types.setdefault((owner[0], rel), dict(name=owner[0], file=rel, line=owner[1], items=[]))
                member = innermost(mdecls, ln)
                item["member"] = member[0] if member and owner[1] <= member[1] else None
                t["items"].append(item)
    return types, loose, sources


RENDERS = r"\b(?:struct\s+(\w+)\s*:\s*(?:[\w.]+\s*,\s*)*(?:View|App|NSViewRepresentable)\b|class\s+(\w+))"


def screen_types(sources):
    """The types whose labels go to the map, as (name, file), and the ones among them that draw
    something (SwiftUI views, the app, AppKit classes), which alone can be shown by another screen.
    The first set adds every type and extension declared in Sources/HanaLima/Views: the sidebar's
    AppKit outline and menus, and the titles the screens use (a tab's title, an example's name)."""
    found, renders = set(), set()
    for rel, text in sources.items():
        if not rel.startswith(APP):
            continue
        drawn = [a or b for a, b in re.findall(RENDERS, text) if rel.startswith(APP + "Views/") or a]
        renders |= {(n, rel) for n in drawn}
        found |= {(n, rel) for n in drawn}
        if rel.startswith(APP + "Views/"):
            found |= {(n, rel) for n in re.findall(r"\b(?:struct|class|enum|extension)\s+(\w+)", text)}
    return found, renders


def children(screens, renders, sources):
    """Which screen types each screen type shows: a call like `ConfigTab(` or `ConfigTab {` in its
    body. A name declared in the same file means that one (nested and private types share names
    across files); otherwise the name must be declared in exactly one file."""
    files = defaultdict(set)
    for name, rel in renders:
        files[name].add(rel)
    shows = defaultdict(set)
    for rel, text in sources.items():
        pairs = blocks(text)
        lines = text.split("\n")
        for name, start, end in declarations(text, pairs, TYPE_DECL, lambda m: m.group(1)):
            if (name, rel) not in renders:
                continue
            body = "\n".join(lines[start:end - 1])
            for other, where in files.items():
                if other == name or not re.search(rf"(?<![\w.]){re.escape(other)}\s*[({{]", body):
                    continue
                target = rel if rel in where else next(iter(where)) if len(where) == 1 else None
                if target:
                    shows[(name, rel)].add((other, target))
    return shows


def driver_labels():
    if not DRIVER_WINDOW.is_file():
        return []
    text = DRIVER_WINDOW.read_text()
    out = []
    for m in re.finditer(r'\btext\(\s*"((?:[^"\\]|\\.)*)"\s*,\s*"((?:[^"\\]|\\.)*)"\s*\)', text):
        out.append((line_of(text, m.start()), m.group(1), m.group(2)))
    return out


def label_line(it, indent=""):
    ja = readable(it["ja"])
    en = readable(it["en"]) if it["en"] else ""
    return f"{indent}- {it['line']}　{it['role']}　{ja}" + (f" ／ {en}" if en and en != ja else "")


def names(keys):
    return "、".join(sorted(n for n, _ in keys))


def type_section(key, t, shows, parents):
    name, rel = key
    lines = [f"## {name}（{rel}:{t['line']}）" if t else f"## {name}（{rel}）"]
    relations = []
    if shows.get(key):
        relations.append("中: " + names(shows[key]))
    if parents.get(key):
        relations.append("元: " + names(parents[key]))
    if relations:
        lines.append(" ／ ".join(relations))
    lines.append("")
    current = object()
    for it in sorted(t["items"] if t else [], key=lambda i: i["line"]):
        if it["member"] != current:
            current = it["member"]
            if current:
                lines.append(f"- `{current}`")
        lines.append(label_line(it, "  " if current else ""))
    return lines + [""]


def screen_order(screens, shows, types):
    """Depth first from the app, so a screen comes right after the one that shows it.
    A type nothing shows comes after the first screen of its file."""
    seen, order = set(), []

    def place(key):
        t = types.get(key)
        return (key[1], t["line"] if t else 0, key[0])

    def visit(key):
        if key in seen:
            return
        seen.add(key)
        order.append(key)
        for child in sorted(shows.get(key, ()), key=place):
            visit(child)
    visit(("HanaLimaApp", APP + "HanaLimaApp.swift"))
    # e.g. a tab's titles or a list of examples, next to the screen that uses them.
    after, rest = {}, []
    for key in sorted(screens - seen, key=place):
        host = next((k for k in order if k[1] == key[1]), None)
        if host:
            seen.add(key)
            after.setdefault(host, []).append(key)
        else:
            rest.append(key)
    placed = []
    for key in order:
        placed.append(key)
        placed.extend(after.get(key, ()))
    order.clear()
    for key in rest:
        visit(key)
    return placed + order


HEADER = [
    "`scripts/make-ui-map.py` が書いたファイルです。手で直さないでください。",
    "",
    "各行は「行番号　種類　日本語の表示 ／ 英語の表示」です（英語が日本語と同じなら省きます）。",
    "種類は文字列の直前のコードから決めたもので、「文」は説明文や状態の表示、「文字列」は種類を",
    "決められなかったものです。「…」は値が入る所です。",
]


def render_screens(types, screens, shows):
    parents = defaultdict(set)
    for p, cs in shows.items():
        for c in cs:
            parents[c].add(p)
    lines = ["# HanaLima の画面の地図（生成物）", ""] + HEADER + [
        "画面の型を、アプリ（`HanaLimaApp`）から順にたどった順に並べています。見出しの下の「中:」は",
        "その型が中に表示する型、「元:」はその型を表示する型です。いつ表示されるか、押せるかは、",
        "ファイルと行番号からソースを読んで確かめてください。メイン画面は `ContentView`（左のサイドバーで",
        "選んだものを右に出す）、VM の画面は `InstanceDetailView`（タブの表示は、その中の `Tab`）、",
        "アプリの設定（⌘,）は `SettingsView` です。エラーや確認の文面は `ui-messages.md` にあります。",
        "",
    ]
    for key in screen_order(screens, shows, types):
        if key in types or shows.get(key):
            lines += type_section(key, types.get(key), shows, parents)
    rel_driver = DRIVER_WINDOW.relative_to(ROOT).as_posix()
    lines += [
        f"## ドライバーの画面のウインドウ（{rel_driver}）",
        "",
        "HanaLima のドライバーの VM の画面は、アプリとは別のプロセスのウインドウです。",
        "メニューの文字列は日本語と英語の組で書かれています。",
        "",
    ]
    lines += [f"- {ln}　メニュー　{ja} ／ {en}" for ln, ja, en in driver_labels()]
    return "\n".join(lines) + "\n"


def render_messages(types, screens, loose):
    lines = ["# HanaLima の画面の文面（生成物）", ""] + HEADER + [
        "画面の型の外（モデル、LimaKit、NetworkKit などの型）に書かれた文字列です。エラーメッセージ、",
        "確認の文面、断る理由、状態の表示などがここにあります。",
        "",
    ]
    for key in sorted(set(types) - screens, key=lambda k: (k[1], types[k]["line"])):
        lines += type_section(key, types[key], {}, {})
    for it in sorted(loose, key=lambda i: (i["file"], i["line"])):
        lines.append(f"- {it['file']}:{it['line']}　{readable(it['ja'])}")
    return "\n".join(lines) + "\n"


def main():
    types, loose, sources = collect(extract())
    screens, renders = screen_types(sources)
    shows = children(screens, renders, sources)
    outputs = {OUT: render_screens(types, screens, shows), MESSAGES: render_messages(types, screens, loose)}
    if "--check" in sys.argv[1:]:
        stale = [p for p, text in outputs.items() if (p.read_bytes() if p.is_file() else b"") != text.encode()]
        for p in stale:
            print(f"✗ {p.relative_to(ROOT)} is out of date: run scripts/make-ui-map.py")
        if stale:
            sys.exit(1)
        print("✓ the UI map is up to date")
        return
    for path, text in outputs.items():
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)
        print(f"✓ {path.relative_to(ROOT)}: {len(text.encode())} bytes")


if __name__ == "__main__":
    main()
