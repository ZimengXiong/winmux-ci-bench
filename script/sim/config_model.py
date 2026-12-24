from __future__ import annotations

import argparse
import copy
import itertools
import sys
import tomllib

HEADER = "[workspace-sidebar.workspace-labels]"
PATH = ("workspace-sidebar", "workspace-labels")


class Refused(Exception):
    pass


def parse(text):
    try:
        return tomllib.loads(text)
    except tomllib.TOMLDecodeError:
        return None


def strip_comment(line):
    quote, escaped = None, False
    for index, char in enumerate(line):
        if escaped:
            escaped = False
        elif quote == '"' and char == "\\":
            escaped = True
        elif quote:
            quote = None if char == quote else quote
        elif char in "\"'":
            quote = char
        elif char == "#":
            return line[:index]
    return line


def split_assignment(line):
    line = line.strip()
    if line.startswith("#"):
        return None
    quote, escaped = None, False
    for index, char in enumerate(line):
        if escaped:
            escaped = False
        elif quote == '"' and char == "\\":
            escaped = True
        elif quote:
            quote = None if char == quote else quote
        elif char in "\"'":
            quote = char
        elif char == "=":
            return line[:index].strip()
    return None


class Old:
    def header(self, line):
        line = line.strip(" \t")
        return line if line.startswith("[") and line.endswith("]") else None

    def key(self, line):
        line = line.strip(" \t")
        if not line or line.startswith("#") or "=" not in line:
            return None
        key = line.split("=", 1)[0].strip(" \t")
        if len(key) >= 2 and key[0] == key[-1] == '"':
            return key[1:-1].replace('\\"', '"').replace("\\\\", "\\")
        return key

    def escape(self, text):
        return text.replace("\\", "\\\\").replace('"', '\\"')

    def save(self, before, after):
        return after


class New(Old):
    def header(self, line):
        line = strip_comment(line).strip()
        return line if line.startswith("[") and line.endswith("]") else None

    def key(self, line):
        key = split_assignment(line)
        if key is None or len(key) < 2 or key[0] != key[-1] or key[0] not in "\"'":
            return key
        if key[0] == "'":
            return key[1:-1]
        result, escaped = "", False
        for char in key[1:-1]:
            if escaped:
                result += {"n": "\n", "r": "\r", "t": "\t"}.get(char, char)
                escaped = False
            elif char == "\\":
                escaped = True
            else:
                result += char
        return result

    def escape(self, text):
        for raw, safe in (("\\", "\\\\"), ('"', '\\"'), ("\n", "\\n"), ("\r", "\\r"), ("\t", "\\t")):
            text = text.replace(raw, safe)
        return text

    def save(self, before, after):
        if parse(before) is not None and parse(after) is None:
            raise Refused
        return after


def edit(rules, text, key, value):
    lines = text.split("\n")
    rendered = None if value is None else f'"{rules.escape(key)}" = "{rules.escape(value)}"'
    start = next((i for i, line in enumerate(lines) if rules.header(line) == HEADER), None)
    if start is None:
        if value is None:
            return text
        if text and not text.endswith("\n"):
            text += "\n"
        return f"{text}{chr(10) if text else ''}{HEADER}\n{rendered}"
    end = next((i for i in range(start + 1, len(lines)) if rules.header(lines[i])), len(lines))
    body, wrote = [], False
    for line in lines[start + 1:end]:
        if rules.key(line) == key:
            if rendered and not wrote:
                body.append(rendered)
                wrote = True
            continue
        body.append(line)
    if rendered and not wrote:
        body.append(rendered)
    if any(rules.key(line) is not None for line in body):
        return "\n".join(lines[:start + 1] + body + lines[end:])
    head = lines[:start]
    if head and head[-1]:
        head.append("")
    return "\n".join(head + lines[end:])


def configs():
    comments = ("", " # note", " # [x]")
    keys = (None, '"1"', "'1'", "1", '"a=b"', "'a=b'", '"q\\"q"')
    before = ("", "config-version = 2\n", "[workspace-sidebar]\nenabled = true\n")
    after = ("", "[gaps]{}\ninner.horizontal = 4\n", "[mode.main.binding]{}\nalt-h = 'focus left'\n",
             "[[on-window-detected]]{}\nrun = 'layout floating'\n")
    shapes = ("table", "missing", "inline", "dotted")
    for first, shape, key, extra, comment, last, note, newline in itertools.product(
            before, shapes, keys, (False, True), comments, after, comments, ("\n", "\r\n")):
        body = first
        if shape == "table":
            body += f"\n{HEADER}{comment}\n" + (f"{key} = 'Old'{note}\n" if key else "")
            body += '"other" = "Web"\n\n' if extra else "\n"
        elif shape == "inline" and first.startswith("[workspace"):
            body += "workspace-labels = { other = 'Web' }\n"
        elif shape == "dotted" and first.startswith("[workspace"):
            body += "workspace-labels.other = 'Web'\n"
        elif shape != "missing":
            continue
        body += last.format(note)
        yield body.replace("\n", newline)


def expected(before, key, value):
    after = copy.deepcopy(before)
    table = after.setdefault(PATH[0], {}).setdefault(PATH[1], {})
    if value is None:
        table.pop(key, None)
    else:
        table[key] = value
    return after


def pruned(table):
    if not isinstance(table, dict):
        return table
    result = {key: pruned(value) for key, value in table.items()}
    return {key: value for key, value in result.items() if value != {}}


def check(rules):
    failures, runs, refused = {}, 0, 0
    names, values = ("1", "a=b", 'q"q', "back\\slash"), ("Code", None, 'say "hi"', "two\nlines", "tab\there")
    for text in dict.fromkeys(configs()):
        before = parse(text)
        if before is None:
            continue
        for name, value in itertools.product(names, values):
            runs += 1
            current = text
            try:
                for label in ("First", value):
                    current = rules.save(current, edit(rules, current, name, label))
            except Refused:
                refused += 1
                continue
            after = parse(current)
            if after is None:
                failures.setdefault("the saved config no longer parses", (text, name, value, current))
            elif pruned(after) != pruned(expected(before, name, value)):
                failures.setdefault("another setting changed or the label was not saved", (text, name, value, current))
    return runs, refused, failures


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--without-fixes", action="store_true")
    args = parser.parse_args()
    runs, refused, failures = check(Old() if args.without_fixes else New())
    print(f"config edits: {runs} runs, {refused} refused, {len(failures)} kinds of failure")
    for problem, (text, name, value, result) in failures.items():
        print(f"  {problem}: set {name!r} to {value!r}\n    before {text!r}\n    after  {result!r}")
    sys.exit(bool(failures))


if __name__ == "__main__":
    main()
