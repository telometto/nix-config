"""Exercise real extraction as separate UIDs in a disposable VM/user namespace."""

import hashlib
import http.server
import json
import os
from pathlib import Path
import stat
import subprocess
import sys
import tempfile
import threading
import time
import zipfile


def main(binary):
    assert os.geteuid() == 0, "Run inside a disposable VM or mapped user namespace"
    extractor_uid, consumer_uid, shared_gid = 1100, 1200, 100
    payload = b"synthetic media content\n"
    with tempfile.TemporaryDirectory(prefix="unpackerr-permissions-") as directory:
        root = Path(directory)
        root.chmod(0o755)
        downloads = root / "downloads"
        release = downloads / "Synthetic.Release.S01E01"
        library = root / "library"
        for path in [downloads, release, library]:
            path.mkdir()
            os.chown(path, 0, shared_gid)
            path.chmod(0o770)

        archive = release / "episode.zip"
        with zipfile.ZipFile(archive, "w") as target:
            for name, mode, content in [
                ("restricted/", stat.S_IFDIR | 0o700, b""),
                ("restricted/nested.mkv", stat.S_IFREG | 0o600, payload),
                ("loose.mkv", stat.S_IFREG | 0o600, payload),
            ]:
                member = zipfile.ZipInfo(name)
                member.create_system = 3
                member.external_attr = mode << 16
                target.writestr(member, content)
        os.chown(archive, extractor_uid, shared_gid)
        archive.chmod(0o600)
        original = release / "original.mkv"
        original.write_bytes(payload)
        os.chown(original, extractor_uid, shared_gid)
        original.chmod(0o600)
        original_dir = release / "original-directory"
        original_dir.mkdir()
        os.chown(original_dir, extractor_uid, shared_gid)
        original_dir.chmod(0o700)
        seeded = [archive, original, original_dir]

        def snapshot(path):
            info = path.stat()
            return (
                info.st_uid,
                info.st_gid,
                stat.S_IMODE(info.st_mode),
                hashlib.sha256(path.read_bytes()).hexdigest()
                if path.is_file()
                else None,
            )

        before = {path: snapshot(path) for path in seeded}
        imported = threading.Event()
        authenticated = set()

        class Handler(http.server.BaseHTTPRequestHandler):
            def log_message(self, *_):
                pass

            def do_GET(self):
                app = self.path.split("/")[1]
                if self.headers.get("X-Api-Key") != app[0] * 32:
                    self.send_error(401)
                    return
                authenticated.add(app)
                records = []
                if app == "sonarr" and not imported.is_set():
                    records = [
                        {
                            "id": 1,
                            "title": release.name,
                            "outputPath": str(release),
                            "status": "completed",
                            "protocol": "TorrentDownloadProtocol",
                            "size": 1000,
                            "sizeleft": 0,
                            "downloadId": "synthetic-id",
                            "episodeId": 1,
                            "seriesId": 1,
                        }
                    ]
                body = json.dumps(
                    {
                        "page": 1,
                        "pageSize": 2000,
                        "totalRecords": len(records),
                        "records": records,
                    }
                ).encode()
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

        with http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
            threading.Thread(target=server.serve_forever, daemon=True).start()
            port = server.server_address[1]
            apps = ["sonarr", "radarr", "readarr"]
            config = root / "unpackerr.conf"
            config.write_text(
                'parallel = 1\nfile_mode = "0664"\ndir_mode = "0775"\n'
                'interval = "15s"\nstart_delay = "15s"\ndelete_delay = "1s"\n'
                '[webserver]\nmetrics = false\nlisten_addr = "127.0.0.1:5656"\n'
                + "".join(
                    f'[[{app}]]\nurl = "http://127.0.0.1:{port}/{app}"\n'
                    f'paths = ["{downloads}"]\n'
                    'protocols = "torrent,TorrentDownloadProtocol"\ndelete_orig = false\n'
                    for app in apps
                )
            )
            config.chmod(0o644)
            environment = {"HOME": str(root)} | {
                f"UN_{app.upper()}_0_API_KEY": app[0] * 32 for app in apps
            }
            log = root / "unpackerr.log"
            with log.open("w") as output:
                process = subprocess.Popen(
                    [binary, f"--config={config}"],
                    env=environment,
                    cwd=root,
                    stdout=output,
                    stderr=subprocess.STDOUT,
                    user=extractor_uid,
                    group=shared_gid,
                    extra_groups=[],
                    umask=0o002,
                )
                try:
                    files = [release / "loose.mkv", release / "restricted/nested.mkv"]
                    deadline = time.monotonic() + 90
                    while not all(
                        path.exists() and path.read_bytes() == payload for path in files
                    ):
                        assert process.poll() is None, (
                            "Unpackerr exited before extraction"
                        )
                        assert time.monotonic() < deadline, (
                            "Timed out waiting for extraction"
                        )
                        time.sleep(0.2)
                    # These operations execute as a different UID with only the shared GID.
                    # Copying reads the payload; r+b and the probe require group write/traversal.
                    consumer = subprocess.run(
                        [
                            sys.executable,
                            "-c",
                            "import os, pathlib, shutil, sys; "
                            "source, library = map(pathlib.Path, sys.argv[1:]); "
                            "assert source.stat().st_uid != os.geteuid(); "
                            "shutil.copyfile(source, library / source.name); "
                            "f = source.open('r+b'); first = f.read(1); f.seek(0); f.write(first); f.close(); "
                            "probe = source.parent / 'consumer-probe'; "
                            "probe.touch(); probe.unlink()",
                            str(files[1]),
                            str(library),
                        ],
                        user=consumer_uid,
                        group=shared_gid,
                        extra_groups=[],
                        capture_output=True,
                        text=True,
                    )
                    assert consumer.returncode == 0, consumer.stderr
                    assert (library / "nested.mkv").read_bytes() == payload
                    for path in files:
                        assert path.stat().st_uid == extractor_uid
                        assert stat.S_IMODE(path.stat().st_mode) == 0o664
                    assert (
                        stat.S_IMODE((release / "restricted").stat().st_mode) == 0o775
                    )
                    imported.set()
                    while any(path.exists() for path in files):
                        assert process.poll() is None, "Unpackerr exited before cleanup"
                        assert time.monotonic() < deadline, (
                            "Timed out waiting for cleanup"
                        )
                        time.sleep(0.2)
                    assert authenticated == set(apps), authenticated
                    assert {path: snapshot(path) for path in seeded} == before
                    print(
                        "PASS: restrictive members accessible by shared GID across UIDs; seeded data unchanged; cleanup completed"
                    )
                except BaseException:
                    print(log.read_text(), file=sys.stderr)
                    raise
                finally:
                    process.terminate()
                    process.wait(timeout=10)
                    server.shutdown()


if __name__ == "__main__":
    main(sys.argv[1])
