"""Public fixtures for the private Google Drive provider preparation tool."""

import importlib.util
import json
from pathlib import Path
import stat
import subprocess
import sys
import tempfile
import unittest
import xml.etree.ElementTree as ET


SCRIPT = Path(__file__).resolve().parents[1] / "scripts/google_drive_provider.py"
SPEC = importlib.util.spec_from_file_location("google_drive_provider", SCRIPT)
PROVIDER = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(PROVIDER)

TEMPLATE = """<provider id="google">
  <name>Google</name><description>Original description</description>
  <template><group name="auth"><setting name="method">oauth2</setting>
    <group name="oauth2"><group name="web_server">
      <setting name="RedirectUri">http://localhost/oauth2callback</setting>
      <setting name="ClientId">public-client</setting>
      <setting name="ClientSecret">public-placeholder</setting>
      <setting name="Scope" type="as">['old-scope']</setting>
    </group></group>
  </group></template>
</provider>"""
CLIENT = {
    "installed": {
        "client_id": "fixture.apps.googleusercontent.com",
        "client_secret": "test-secret",
    }
}


class GoogleDriveProviderTest(unittest.TestCase):
    def test_native_identity_scope_and_redirect(self):
        root = ET.fromstring(PROVIDER.provider_xml(TEMPLATE, CLIENT))
        self.assertEqual(root.get("id"), "google")
        self.assertEqual(root.findtext("name"), "Google Drive")
        settings = {n.get("name"): n.text for n in root.iter("setting")}
        self.assertEqual(settings["ClientId"], CLIENT["installed"]["client_id"])
        self.assertEqual(settings["ClientSecret"], CLIENT["installed"]["client_secret"])
        self.assertEqual(settings["RedirectUri"], "http://localhost/oauth2callback")
        self.assertIn("https://www.googleapis.com/auth/drive", settings["Scope"])
        self.assertNotIn("old-scope", settings["Scope"])
        self.assertNotIn("calendar", settings["Scope"])
        self.assertNotIn("youtube", settings["Scope"])

    def test_xml_escaping(self):
        client = {
            "installed": {"client_id": 'client<&"', "client_secret": "secret<&\"'"}
        }
        root = ET.fromstring(PROVIDER.provider_xml(TEMPLATE, client))
        self.assertEqual(
            root.findtext(".//setting[@name='ClientId']"),
            client["installed"]["client_id"],
        )
        self.assertEqual(
            root.findtext(".//setting[@name='ClientSecret']"),
            client["installed"]["client_secret"],
        )

    def test_invalid_credentials_are_rejected(self):
        for client in [
            {},
            {"web": CLIENT["installed"]},
            {"installed": {}},
            {"installed": {"client_id": "fixture", "client_secret": " "}},
        ]:
            with self.subTest(client_type=list(client)):
                with self.assertRaises(ValueError):
                    PROVIDER.provider_xml(TEMPLATE, client)

    def test_changed_template_is_rejected(self):
        for template in [
            TEMPLATE.replace('id="google"', 'id="different"'),
            TEMPLATE.replace('name="web_server"', 'name="different"'),
            TEMPLATE.replace('<setting name="ClientId">public-client</setting>', ""),
            TEMPLATE.replace(
                '<setting name="ClientId">public-client</setting>',
                '<setting name="ClientId">a</setting><setting name="ClientId">b</setting>',
            ),
        ]:
            with self.subTest(template_shape=template[:25]):
                with self.assertRaises(ValueError):
                    PROVIDER.provider_xml(template, CLIENT)

    def test_private_json_value_file(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "provider-value.json"
            xml = PROVIDER.provider_xml(TEMPLATE, CLIENT)
            PROVIDER.write_value(path, xml)
            self.assertEqual(json.loads(path.read_text()), xml)
            self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o600)

    def test_existing_file_and_symlink_are_preserved(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "existing"
            path.write_text("preserve me")
            link = Path(directory) / "link"
            link.symlink_to(path)
            for output in [path, link]:
                with self.assertRaises(FileExistsError):
                    PROVIDER.write_value(output, "new contents")
            self.assertEqual(path.read_text(), "preserve me")

    def test_cli_never_prints_credentials(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            template = root / "google.provider"
            credentials = root / "client.json"
            output = root / "provider-value.json"
            template.write_text(TEMPLATE)
            credentials.write_text(json.dumps(CLIENT))
            command = [
                sys.executable,
                "-B",
                str(SCRIPT),
                "--client-json",
                str(credentials),
                "--template",
                str(template),
                "--output",
                str(output),
            ]
            success = subprocess.run(
                command, text=True, capture_output=True, check=True
            )
            self.assertIn("no credentials were printed", success.stdout)
            failure = subprocess.run(command, text=True, capture_output=True)
            self.assertNotEqual(failure.returncode, 0)
            for result in [success, failure]:
                for value in CLIENT["installed"].values():
                    self.assertNotIn(value, result.stdout + result.stderr)


if __name__ == "__main__":
    unittest.main()
