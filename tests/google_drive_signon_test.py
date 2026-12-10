"""Check the public SignOn runtime without a daemon, account or authentication."""

import configparser
import os
from pathlib import Path
import re
import selectors
import shlex
import struct
import subprocess
import sys
import tempfile
import time


def read_until(process, expected):
    data = b""
    deadline = time.monotonic() + 5
    with selectors.DefaultSelector() as ready:
        ready.register(process.stdout, selectors.EVENT_READ)
        while expected not in data and time.monotonic() < deadline:
            for key, _ in ready.select(timeout=0.1):
                chunk = os.read(key.fileobj.fileno(), 4096)
                if not chunk:
                    raise AssertionError(
                        "SignOn plugin loader exited before responding"
                    )
                data += chunk
    assert expected in data, "SignOn plugin loader did not respond in time"


def load_method(profile, method, env, mechanism=None):
    with subprocess.Popen(
        [str(profile / "bin/signonpluginprocess"), method],
        env=env,
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    ) as process:
        try:
            read_until(process, b"process started")
            if mechanism:
                # Pinned SignOn IPC: PLUGIN_OP_MECHANISMS, with QDataStream text.
                process.stdin.write(struct.pack(">I", 2))
                process.stdin.flush()
                read_until(process, mechanism.encode("utf-16-be"))
        finally:
            if process.poll() is None:
                process.terminate()
            try:
                process.communicate(timeout=2)
            except subprocess.TimeoutExpired:
                process.kill()
                process.communicate(timeout=2)


def service_executable(profile, name):
    service = configparser.ConfigParser(interpolation=None)
    service.read(profile / "share/dbus-1/services" / f"{name}.service")
    command = shlex.split(service["D-BUS Service"]["Exec"])
    assert len(command) == 1, "D-Bus activation must invoke the packaged executable"
    executable = Path(command[0])
    assert os.access(executable, os.X_OK), executable
    return executable.resolve()


def plugin_directory(wrapper):
    match = re.search(r"export SSO_PLUGINS_DIR=(\S+)", wrapper.read_text())
    assert match, "The activated daemon must configure its plugin directory"
    return Path(shlex.split(match[1])[0])


def main(profile):
    with tempfile.TemporaryDirectory(prefix="google-drive-signon-") as scratch:
        root = Path(scratch)
        env = {"PATH": os.defpath, "LANG": "C.UTF-8"}
        if "HOME" in os.environ:
            env["HOME"] = os.environ["HOME"]
        for name in [
            "XDG_CACHE_HOME",
            "XDG_CONFIG_HOME",
            "XDG_DATA_HOME",
            "XDG_STATE_HOME",
            "XDG_RUNTIME_DIR",
            "SSO_CONFIG_FILE_DIR",
            "SSO_STORAGE_PATH",
            "TMPDIR",
        ]:
            directory = root / name
            directory.mkdir(mode=0o700)
            env[name] = str(directory)
        env["XDG_DATA_DIRS"] = env["XDG_DATA_HOME"]
        env["DBUS_SESSION_BUS_ADDRESS"] = f"unix:path={root}/nonexistent-bus"
        load_method(profile, "oauth2", env, "web_server")
        load_method(profile, "password", env)

    daemon = service_executable(profile, "com.google.code.AccountsSSO.SingleSignOn")
    assert daemon == (profile / "bin/signond").resolve()
    plugins = plugin_directory(daemon)
    assert plugins == plugin_directory((profile / "bin/signonpluginprocess").resolve())
    assert (plugins / "liboauth2plugin.so").is_file()
    assert (plugins / "libpasswordplugin.so").is_file()
    ui = service_executable(profile, "com.nokia.singlesignonui")
    assert ui == (profile / "bin/signon-ui").resolve()
    print(
        "OAuth2/web_server and password load; daemon and UI activation paths verified"
    )


if __name__ == "__main__":
    main(Path(sys.argv[1]))
