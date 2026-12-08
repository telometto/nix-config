"""Validate redacted deployment records without contacting a host."""

import argparse
import json
from pathlib import Path
import sys
from jsonschema import Draft202012Validator, FormatChecker

SCHEMA = Path(__file__).with_name("deployment-record.schema.json")


def validate(record):
    validator = Draft202012Validator(
        json.loads(SCHEMA.read_text()), format_checker=FormatChecker()
    )
    # Schema messages can contain caller data. Report only paths and keywords.
    errors = sorted(
        f"{'/'.join(map(str, error.absolute_path)) or '/'}: {error.validator}"
        for error in validator.iter_errors(record)
    )
    if not errors and record["result"] == "success":
        if record["target"]["currentToplevel"] != record["intended"]["toplevel"]:
            errors.append("target/currentToplevel: intended-closure")
        if any(
            item["revision"] != record["source"]["revision"]
            for item in record["evidence"]
        ):
            errors.append("evidence: source-revision")
    return errors


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("record", help="JSON file, or - for standard input")
    args = parser.parse_args()
    try:
        text = sys.stdin.read() if args.record == "-" else Path(args.record).read_text()
        errors = validate(json.loads(text))
    except (OSError, ValueError):
        print("Cannot read a valid JSON deployment record", file=sys.stderr)
        return 2
    if errors:
        print("Invalid deployment record: " + "; ".join(errors), file=sys.stderr)
        return 1
    print("Valid deployment record")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
