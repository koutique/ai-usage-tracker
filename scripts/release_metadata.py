#!/usr/bin/env python3
import argparse
import pathlib
import re

ROOT = pathlib.Path(__file__).resolve().parents[1]
VERSION_PATTERN = re.compile(r"([1-9][0-9]{0,2})\.([0-9])")


def version_number(version):
    match = VERSION_PATTERN.fullmatch(version)
    if match is None:
        raise ValueError(f"Expected a version like 1.0 or 1.1, got {version!r}")
    return int(match[1]) * 10 + int(match[2])


def release_notes(version):
    changelog = (ROOT / "CHANGELOG.md").read_text(encoding="utf-8")
    headings = list(re.finditer(r"^## ([^\r\n]+)$", changelog, re.MULTILINE))
    matches = [index for index, heading in enumerate(headings) if heading[1] == version]
    if len(matches) != 1:
        raise ValueError(f"CHANGELOG.md needs exactly one '## {version}' heading")
    index = matches[0]
    end = headings[index + 1].start() if index + 1 < len(headings) else len(changelog)
    notes = changelog[headings[index].end():end].strip()
    if not notes:
        raise ValueError(f"The changelog for {version} is empty")
    return notes


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("field", choices=["version", "build", "notes", "validate-next"])
    parser.add_argument("--previous", default="")
    args = parser.parse_args()
    version = (ROOT / "VERSION").read_text(encoding="utf-8").strip()
    try:
        number = version_number(version)
        if args.field == "version":
            print(version)
        elif args.field == "build":
            print(number)
        elif args.field == "notes":
            print(release_notes(version))
        else:
            release_notes(version)
            if args.previous:
                expected = version_number(args.previous.removeprefix("v")) + 1
            else:
                expected = 10
            if expected != number:
                raise ValueError(f"The next release must be {expected // 10}.{expected % 10}; VERSION is {version}")
    except ValueError as error:
        parser.exit(1, f"{error}\n")


if __name__ == "__main__":
    main()
