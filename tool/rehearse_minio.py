"""Private S3-compatible publication using an isolated, loopback-only MinIO."""

import argparse
import json
import os
import secrets
import socket
import ssl
import subprocess
import tempfile
import time
from pathlib import Path
from urllib.error import HTTPError, URLError
from urllib.request import HTTPSHandler, ProxyHandler, build_opener

import boto3
from botocore.config import Config


def require(ok, message):
    if not ok:
        raise RuntimeError(message)


def exercise(root, endpoint, ca, user, password, connect):
    bucket = "kit-rehearsal"
    client = boto3.client(
        "s3",
        endpoint_url=endpoint,
        verify=str(ca),
        aws_access_key_id=user,
        aws_secret_access_key=password,
        region_name="us-east-1",
        config=Config(signature_version="s3v4", s3={"addressing_style": "path"}, proxies={}),
    )
    client.create_bucket(Bucket=bucket)
    kernel = root / "publisher.dill"
    driver = root / "pilot.dart"
    driver.write_text(
        f"""import 'dart:io';
import '{Path("bin/update_kit.dart").resolve().as_uri()}' as publisher;
Future<void> main(List<String> args) async {{
  SecurityContext.defaultContext.setTrustedCertificates(args.first);
  await publisher.main(args.sublist(1));
}}
"""
    )
    subprocess.run(
        [
            "fvm",
            "dart",
            "compile",
            "kernel",
            "--packages=.dart_tool/package_config.json",
            driver,
            "-o",
            kernel,
        ],
        check=True,
    )

    def cli(*args, data=b"", success=True):
        result = subprocess.run(
            ["fvm", "dart", "--packages=.dart_tool/package_config.json", kernel, ca, *args],
            input=data,
            check=False,
            env={**os.environ, "NO_PROXY": "127.0.0.1", "no_proxy": "127.0.0.1"},
            capture_output=True,
            timeout=60,
        )
        output = result.stdout + result.stderr
        require(b"X-Amz-" not in output and user.encode() not in output, "Grant leaked")
        require((result.returncode == 0) == success, f"Unexpected {args[0]} result")
        return result

    def grant(method, name, seconds=120):
        return client.generate_presigned_url(
            method + "_object", Params={"Bucket": bucket, "Key": name}, ExpiresIn=seconds
        )

    def denied(url):
        try:
            with connect.open(url, timeout=5):
                raise RuntimeError("Private access was allowed")
        except HTTPError as error:
            require(error.code == 403, "Expected access denied")
            error.close()

    pair = cli("keygen")
    public = pair.stderr.split(b"Public key: ")[-1].strip().decode()
    feed = f"{endpoint}/{bucket}/update.json"
    previous = None
    for n in (1, 2, 3):
        name = f"editor-{n}.AppImage"
        file = root / name
        file.write_bytes(bytes(2 * 1024 * 1024) + bytes([n]) * 1024)
        config = root / "config.json"
        config.write_text(
            json.dumps(
                {
                    "app": "demo",
                    "channel": "stable",
                    "target": "linux-x64",
                    "version": f"{n}.0.0",
                    "sequence": n,
                    "installer": str(file),
                    "differential": True,
                }
            )
        )
        manifest = root / "update.json"
        manifest.write_bytes(cli("sign", config, data=pair.stdout).stdout.strip())
        get = {key: grant("get", key) for key in (name, "update.json")}

        def publish(promote=False, success=True, *, name=name, get=get, manifest=manifest):
            key = "update.json" if promote else name
            grants = {"put": {key: grant("put", key)}, "get": get}
            cli(
                "publish",
                "--provider",
                "minio",
                manifest,
                public,
                feed,
                "--private-reads",
                *(["--promote"] if promote else []),
                data=json.dumps(grants).encode(),
                success=success,
            )

        def live():
            return client.get_object(Bucket=bucket, Key="update.json")["Body"].read()

        publish(promote=True, success=False)
        publish()
        publish()  # Conditional PUT retry must preserve the existing asset.
        if previous is not None:
            require(live() == previous, "Staging changed the live feed")
        publish(promote=True)
        require(live() == manifest.read_bytes(), "Incorrect promotion")
        previous = manifest.read_bytes()
        denied(feed)
        denied(f"{endpoint}/{bucket}/{name}")
        for key in get:
            require(
                client.head_object(Bucket=bucket, Key=key)["CacheControl"] == "private, no-store",
                "Unexpected cache policy",
            )
        verify = ["verify-remote", manifest, public, feed, "--get-urls-stdin", "--live", "--json"]
        if n == 2:
            expired = grant("get", name, 1)
            time.sleep(2)
            denied(expired)
            cli(*verify, data=json.dumps({**get, name: expired}).encode(), success=False)
        cli(*verify, data=json.dumps(get).encode())
        print(f"Private v{n} passed conditional writes, read-back and byte ranges", flush=True)


def run(program, root):
    certs = root / "certs"
    certs.mkdir()
    ca = root / "ca.pem"
    config = root / "openssl.cnf"
    config.write_text("""[req]
distinguished_name=dn
prompt=no
[dn]
CN=Kit test CA
[v3]
basicConstraints=critical,CA:TRUE
keyUsage=critical,keyCertSign
[server]
subjectAltName=IP:127.0.0.1
basicConstraints=critical,CA:FALSE
keyUsage=critical,digitalSignature,keyEncipherment
extendedKeyUsage=serverAuth
""")

    def openssl(*args):
        subprocess.run(["openssl", *args], check=True, capture_output=True, cwd=root)

    openssl(
        "req",
        "-newkey",
        "rsa:2048",
        "-x509",
        "-nodes",
        "-days",
        "1",
        "-config",
        config,
        "-extensions",
        "v3",
        "-keyout",
        "ca.key",
        "-out",
        ca,
    )
    openssl(
        "req",
        "-newkey",
        "rsa:2048",
        "-nodes",
        "-config",
        config,
        "-subj",
        "/CN=localhost",
        "-keyout",
        certs / "private.key",
        "-out",
        "leaf.csr",
    )
    openssl(
        "x509",
        "-req",
        "-in",
        "leaf.csr",
        "-CA",
        ca,
        "-CAkey",
        "ca.key",
        "-set_serial",
        "2",
        "-days",
        "1",
        "-extfile",
        config,
        "-extensions",
        "server",
        "-out",
        certs / "public.crt",
    )
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        address = f"127.0.0.1:{s.getsockname()[1]}"
    endpoint = "https://" + address
    user, password = secrets.token_hex(12), secrets.token_hex(24)
    env = {
        "HOME": str(root),
        "PATH": os.defpath,
        "MINIO_ROOT_USER": user,
        "MINIO_ROOT_PASSWORD": password,
        "MINIO_BROWSER": "off",
        "MINIO_UPDATE": "off",
    }
    connect = build_opener(
        ProxyHandler({}), HTTPSHandler(context=ssl.create_default_context(cafile=str(ca)))
    )
    server = subprocess.Popen(
        [program, "server", "--address", address, "--certs-dir", certs, root / "data"],
        cwd=root,
        env=env,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    try:
        for _ in range(100):
            require(server.poll() is None, "Local MinIO exited")
            try:
                with connect.open(endpoint + "/minio/health/ready", timeout=1) as r:
                    if r.status == 200:
                        break
            except URLError:
                time.sleep(0.15)
        else:
            raise RuntimeError("Local MinIO unavailable")
        exercise(root, endpoint, ca, user, password, connect)
    finally:
        server.terminate()
        try:
            server.wait(timeout=10)
        except subprocess.TimeoutExpired:
            server.kill()
            server.wait()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--minio", required=True, type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as temp:
        run(args.minio.resolve(strict=True), Path(temp))
