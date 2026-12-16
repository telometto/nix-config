"""Local search credentials and least-privilege proxy policy; never store secrets in Nix."""

import argparse
import base64
import json
import os
import re
import secrets
import subprocess
from pathlib import Path


def initialize(directory, backend_port, openssl="openssl"):
    if not 1 <= backend_port <= 65535:
        raise ValueError("invalid local search backend port")
    root = Path(directory)
    root.mkdir(mode=0o751, parents=True, exist_ok=True)
    certificate, key = root / "certificate.pem", root / "key.pem"
    if not certificate.exists():
        command = [
            openssl,
            "req",
            "-x509",
            "-nodes",
            "-days",
            "3650",
            "-subj",
            "/CN=local-security-log-search",
            "-addext",
            "subjectAltName=IP:127.0.0.1",
            "-out",
            str(certificate),
        ]
        command += (
            ["-key", str(key)]
            if key.exists()
            else ["-newkey", "rsa:2048", "-keyout", str(key)]
        )
        subprocess.run(
            command, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE
        )
        os.chmod(key, 0o600)
        os.chmod(certificate, 0o644)
    passwords = {}
    for role in ("backend", "reader", "writer", "admin"):
        path = root / f"{role}-password"
        try:
            descriptor = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        except FileExistsError:
            pass
        else:
            with os.fdopen(descriptor, "w") as stream:
                stream.write(secrets.token_hex(32))
        password = path.read_text().strip()
        if not re.fullmatch(r"[0-9a-f]{64}", password):
            raise ValueError("invalid local search credential")
        passwords[role] = password
    backend = "https://127.0.0.1:" + str(backend_port)
    token = base64.b64encode(("backend:" + passwords["backend"]).encode()).decode()
    route = {"url_prefix": backend, "headers": ["Authorization: Basic " + token]}
    policy = {
        "users": [
            {
                "username": "reader",
                "password": passwords["reader"],
                "url_map": [
                    {
                        **route,
                        "src_paths": [
                            "/select/logsql/(query|stats_query|stats_query_range|hits|field_names|field_values|stream_field_names|stream_field_values|stream_ids|streams|facets)"
                        ],
                    },
                    {
                        **route,
                        "src_paths": ["/logs/metrics"],
                        "drop_src_path_prefix_parts": 1,
                    },
                ],
            },
            {
                "username": "writer",
                "password": passwords["writer"],
                "url_map": [
                    {
                        **route,
                        "src_paths": [
                            "/insert/jsonline",
                            "/select/logsql/query",
                            "/internal/partition/snapshot/create",
                            "/internal/partition/snapshot/delete",
                        ],
                    },
                ],
            },
        ]
    }
    path = root / "proxy.json"
    descriptor = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(descriptor, "w") as stream:
        json.dump(policy, stream)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--directory", required=True)
    parser.add_argument("--backend-port", type=int, required=True)
    parser.add_argument("--openssl", default="openssl")
    args = parser.parse_args()
    initialize(args.directory, args.backend_port, args.openssl)
