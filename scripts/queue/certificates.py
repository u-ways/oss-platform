"""Issue one private set of broker and role certificates in a caller's temporary directory."""

from pathlib import Path
import re
import subprocess
import tempfile


def generate(directory: Path, hostname: str) -> None:
    if not re.fullmatch(r"[a-z0-9-]+(?:\.[a-z0-9-]+)*", hostname):
        raise ValueError("invalid broker DNS name")
    if any(directory.iterdir()):
        raise ValueError("certificate directory must be empty")

    def openssl(*args: str, data: bytes = b"") -> bytes:
        return subprocess.run(
            ["openssl", *args], input=data, capture_output=True, cwd=directory, check=True, umask=0o077
        ).stdout

    key = ("-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:P-256", "-nodes")
    with tempfile.TemporaryDirectory(dir=directory) as temporary:
        signer = Path(temporary).resolve() / "ca.key"
        openssl(
            "req", "-x509", *key, "-keyout", str(signer), "-out", "ca.crt",
            "-subj", "/CN=Receipt queue CA", "-days", "365",
            "-addext", "basicConstraints=critical,CA:TRUE,pathlen:0", "-addext", "keyUsage=critical,keyCertSign",
        )
        for role in ("broker", "publisher", "worker", "operator"):
            csr = openssl("req", "-new", *key, "-keyout", f"{role}.key", "-subj", f"/CN={role}")
            purpose = f"serverAuth\nsubjectAltName=DNS:{hostname}" if role == "broker" else "clientAuth"
            extensions = signer.with_suffix(".ext")
            extensions.write_text(f"basicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature\nextendedKeyUsage={purpose}\n")
            openssl(
                "x509", "-req", "-CA", "ca.crt", "-CAkey", str(signer), "-days", "365",
                "-extfile", str(extensions), "-out", f"{role}.crt", data=csr,
            )
