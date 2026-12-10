#!/usr/bin/env python3
"""Prepare a private, JSON-encoded provider XML value for `sops set --value-file`."""

import argparse
import json
import os
from pathlib import Path
import tempfile
import xml.etree.ElementTree as ET


SCOPES = [
    "https://www.googleapis.com/auth/userinfo.email",
    "https://www.googleapis.com/auth/userinfo.profile",
    "https://www.googleapis.com/auth/drive",
]


def provider_xml(template: str, client: dict) -> str:
    installed = client.get("installed")
    if not isinstance(installed, dict):
        raise ValueError(
            "Expected credentials for a Google Desktop app, under 'installed'."
        )
    for key in ["client_id", "client_secret"]:
        if not isinstance(installed.get(key), str) or not installed[key].strip():
            raise ValueError(f"Desktop credentials are missing a nonempty {key}.")

    root = ET.fromstring(template)
    if root.tag != "provider" or root.get("id") != "google":
        raise ValueError("Expected the packaged KDE Google provider template.")
    oauth = root.find(
        "./template/group[@name='auth']/group[@name='oauth2']/group[@name='web_server']"
    )
    if oauth is None:
        raise ValueError(
            "The packaged provider's OAuth structure changed; review it before proceeding."
        )
    for name, value in {
        "ClientId": installed["client_id"],
        "ClientSecret": installed["client_secret"],
        "Scope": "[" + ", ".join(repr(scope) for scope in SCOPES) + "]",
    }.items():
        settings = oauth.findall(f"setting[@name='{name}']")
        if len(settings) != 1:
            raise ValueError(
                f"Expected exactly one {name} setting in the packaged provider."
            )
        settings[0].text = value
    if (name := root.find("name")) is not None:
        name.text = "Google Drive"
    if (description := root.find("description")) is not None:
        description.text = "Access Google Drive from Dolphin and other KDE applications"
    ET.indent(root)
    return ET.tostring(root, encoding="unicode", xml_declaration=True) + "\n"


def write_value(path: Path, xml: str) -> None:
    # Publish only a complete private file, preserving existing files and symlinks.
    fd, temporary = tempfile.mkstemp(prefix=".google-drive-provider-", dir=path.parent)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as stream:
            json.dump(xml, stream, ensure_ascii=False)
            stream.write("\n")
        os.link(temporary, path)
    finally:
        os.unlink(temporary)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--client-json",
        required=True,
        type=Path,
        help="Downloaded Google Desktop app credentials",
    )
    parser.add_argument(
        "--output",
        required=True,
        type=Path,
        help="New private file for the JSON-encoded XML value",
    )
    parser.add_argument(
        "--template",
        type=Path,
        default=Path(
            "/run/current-system/sw/share/accounts/providers/kde/google.provider"
        ),
        help="Packaged KDE provider XML (default: active system package)",
    )
    args = parser.parse_args()
    try:
        client = json.loads(args.client_json.read_text())
        if not isinstance(client, dict):
            raise ValueError("The credentials document must be a JSON object.")
        xml = provider_xml(args.template.read_text(), client)
        write_value(args.output, xml)
    except (ValueError, OSError, ET.ParseError) as error:
        parser.exit(1, f"Could not prepare provider: {error}\n")
    print(
        "Private provider value prepared. Import it with sops set --value-file; no credentials were printed."
    )


if __name__ == "__main__":
    main()
