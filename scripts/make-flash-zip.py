#!/usr/bin/env python3
"""
Build and sign a recovery-installable zip that writes a raw ext4 system image
to the ANDROID partition of the AC8227L head unit (stock AOSP recovery).

    ./scripts/make-flash-zip.py --image gsi-raw.img --out gsi-flash.zip \
        [--binary tools/flasher/update-binary] [--keys keys/] \
        [--recovery-keys path/to/recovery/res/keys]

The stock firmware is signed with the public AOSP test key, so the zip is
signed with that key (downloaded into --keys if missing). The signature uses
the "whole-file" format checked by the AOSP recovery verifier (SHA-1, RSA e=3
for a v1 key), with no signed attributes.

After signing, the zip is re-verified with an independent re-implementation
of the recovery verifier. If --recovery-keys is given (res/keys extracted from
the recovery ramdisk), the key there is compared with the signing key.
"""
import argparse
import hashlib
import os
import struct
import subprocess
import sys
import urllib.request
import zipfile

AOSP_KEYS = "https://raw.githubusercontent.com/aosp-mirror/platform_build/master/target/product/security/"
UPDATE_BINARY_PATH = "META-INF/com/google/android/update-binary"
EOCD_SIG = b"PK\x05\x06"


def die(msg):
    sys.exit(f"ERROR: {msg}")


# ------------------------------------------------------------------ keys
def ensure_keys(keydir):
    os.makedirs(keydir, exist_ok=True)
    for name in ("testkey.pk8", "testkey.x509.pem"):
        path = os.path.join(keydir, name)
        if not os.path.exists(path):
            print(f"downloading {name}")
            urllib.request.urlretrieve(AOSP_KEYS + name, path)
    pem = os.path.join(keydir, "testkey.pem")
    if not os.path.exists(pem):
        subprocess.run(["openssl", "pkcs8", "-inform", "DER", "-nocrypt",
                        "-in", os.path.join(keydir, "testkey.pk8"), "-out", pem], check=True)
    return pem, os.path.join(keydir, "testkey.x509.pem")


def cert_modulus_exponent(cert):
    out = subprocess.run(["openssl", "x509", "-in", cert, "-noout", "-modulus"],
                         check=True, capture_output=True, text=True).stdout
    n = int(out.strip().split("=", 1)[1], 16)
    txt = subprocess.run(["openssl", "x509", "-in", cert, "-noout", "-text"],
                         check=True, capture_output=True, text=True).stdout
    e = 3 if "Exponent: 3 " in txt else 65537
    return n, e


def dumpkey_v1(n):
    """Format a 2048-bit RSA public key the way AOSP dumpkey writes res/keys (v1)."""
    words = 64
    n0inv = (-pow(n, -1, 1 << 32)) % (1 << 32)
    rr = pow(1 << (32 * words), 2, n)
    nw = ",".join(str((n >> (32 * i)) & 0xFFFFFFFF) for i in range(words))
    rw = ",".join(str((rr >> (32 * i)) & 0xFFFFFFFF) for i in range(words))
    return "{%d,0x%x,{%s},{%s}}" % (words, n0inv, nw, rw)


def parse_res_keys(text):
    """Return list of (version, modulus, exponent) from a recovery res/keys file."""
    keys = []
    # res/keys may hold several keys; this handles the common single-key case
    t = text.strip()
    version = 1
    if t.startswith("v"):
        version = int(t[1])
        t = t[2:].strip()
    inner = t.strip("{}")
    parts = inner.split(",{")
    words = int(parts[0].split(",")[0])
    nwords = [int(x) for x in parts[1].rstrip("}").split(",")]
    n = sum(w << (32 * i) for i, w in enumerate(nwords[:words]))
    e = 3 if version in (1, 3) else 65537
    keys.append((version, n, e))
    return keys


# ------------------------------------------------------------- DER walker
def der_read(buf, pos):
    tag = buf[pos]
    pos += 1
    length = buf[pos]
    pos += 1
    if length & 0x80:
        nb = length & 0x7F
        length = int.from_bytes(buf[pos:pos + nb], "big")
        pos += nb
    return tag, buf[pos:pos + length], pos + length


def pkcs7_signature_strict(der):
    """Extract the signature like AOSP recovery's read_pkcs7(): strict, no signed attributes."""
    tag, ci, _ = der_read(der, 0)
    assert tag == 0x30, "ContentInfo"
    tag, oid, p = der_read(ci, 0)
    assert tag == 0x06 and oid == bytes.fromhex("2a864886f70d010702"), "signedData OID"
    tag, explicit, _ = der_read(ci, p)
    assert tag == 0xA0, "[0] content"
    tag, sd, _ = der_read(explicit, 0)
    assert tag == 0x30, "SignedData"
    p = 0
    tag, _, p = der_read(sd, p); assert tag == 0x02, "version"
    tag, _, p = der_read(sd, p); assert tag == 0x31, "digestAlgorithms"
    tag, _, p = der_read(sd, p); assert tag == 0x30, "encapContentInfo"
    tag, val, np = der_read(sd, p)
    if tag == 0xA0:                       # certificates (optional)
        p = np
        tag, val, np = der_read(sd, p)
    if tag == 0xA1:                       # crls (optional)
        p = np
        tag, val, np = der_read(sd, p)
    assert tag == 0x31, "signerInfos"
    tag, si, _ = der_read(val, 0); assert tag == 0x30, "SignerInfo"
    p = 0
    tag, _, p = der_read(si, p); assert tag == 0x02, "SignerInfo.version"
    tag, _, p = der_read(si, p); assert tag == 0x30, "issuerAndSerial"
    tag, _, p = der_read(si, p); assert tag == 0x30, "digestAlgorithm"
    tag, _, p = der_read(si, p); assert tag == 0x30, "signatureAlgorithm (signed attrs present?)"
    tag, sig, p = der_read(si, p); assert tag == 0x04, "signature"
    return sig


# --------------------------------------------------------- recovery verify
SHA1_DIGESTINFO = bytes.fromhex("3021300906052b0e03021a05000414")


def recovery_verify(path, n, e):
    size = os.path.getsize(path)
    with open(path, "rb") as f:
        f.seek(size - 6)
        footer = f.read(6)
        if footer[2:4] != b"\xff\xff":
            return "no signature footer"
        comment_size = footer[4] | footer[5] << 8
        sig_start = footer[0] | footer[1] << 8
        eocd_size = comment_size + 22
        f.seek(size - eocd_size)
        eocd = f.read(eocd_size)
        if eocd[:4] != EOCD_SIG:
            return "bad EOCD"
        if EOCD_SIG in eocd[4:]:
            return "EOCD marker inside comment"
        signed_len = size - eocd_size + 22 - 2
        h = hashlib.sha1()
        f.seek(0)
        left = signed_len
        while left:
            chunk = f.read(min(left, 1 << 20))
            h.update(chunk)
            left -= len(chunk)
    sig_der = eocd[eocd_size - sig_start: eocd_size - 6]
    sig = pkcs7_signature_strict(sig_der)
    m = pow(int.from_bytes(sig, "big"), e, n)
    em = m.to_bytes(256, "big")
    expected_tail = SHA1_DIGESTINFO + h.digest()
    pad_len = 256 - 3 - len(expected_tail)
    expected = b"\x00\x01" + b"\xff" * pad_len + b"\x00" + expected_tail
    return "OK" if em == expected else "signature mismatch"


# ------------------------------------------------------------------ build
def build_zip(image, binary, out, scatter=None):
    with open(image, "rb") as f:
        f.seek(1024 + 56)
        if f.read(2) != b"\x53\xef":
            die("image is not raw ext4 (sparse? convert with simg2img)")
    if os.path.getsize(image) >= 0x7FFFFFFF:
        die("image too large for a non-zip64 package")
    if os.path.exists(out):
        os.remove(out)
    with zipfile.ZipFile(out, "w", compression=zipfile.ZIP_STORED, allowZip64=False) as z:
        z.write(binary, UPDATE_BINARY_PATH)
        if scatter:
            z.write(scatter, "scatter.txt")     # required by the MediaTek recovery
        z.write(image, "system.img")
    with open(out, "rb") as f:
        f.seek(-22, 2)
        tail = f.read(22)
    if tail[:4] != EOCD_SIG or tail[20:22] != b"\x00\x00":
        die("unexpected zip layout")


def sign_zip(path, key_pem, cert):
    size = os.path.getsize(path)
    p = subprocess.Popen(["openssl", "smime", "-sign", "-binary", "-noattr", "-md", "sha1",
                          "-outform", "DER", "-signer", cert, "-inkey", key_pem],
                         stdin=subprocess.PIPE, stdout=subprocess.PIPE)
    with open(path, "rb") as f:
        left = size - 2                    # everything except the comment-length field
        while left:
            chunk = f.read(min(left, 1 << 20))
            p.stdin.write(chunk)
            left -= len(chunk)
    p.stdin.close()
    pkcs7 = p.stdout.read()
    if p.wait() != 0:
        die("openssl signing failed")

    message = b"signed by SignApk\x00"
    sig_start = len(pkcs7) + 6
    comment_size = len(message) + len(pkcs7) + 6
    if comment_size > 0xFFFF:
        die("signature too large")
    footer = struct.pack("<HHH", sig_start, 0xFFFF, comment_size)
    comment = message + pkcs7 + footer
    if EOCD_SIG in comment:
        die("signature contains an EOCD marker by chance - re-run")
    with open(path, "r+b") as f:
        f.seek(size - 2)
        f.write(struct.pack("<H", comment_size))
        f.write(comment)


def main():
    here = os.path.dirname(os.path.abspath(__file__))
    ap = argparse.ArgumentParser()
    ap.add_argument("--image", required=True, help="raw (non-sparse) ext4 system image")
    ap.add_argument("--out", required=True)
    ap.add_argument("--binary", default=os.path.join(here, "..", "tools", "flasher", "update-binary"))
    ap.add_argument("--keys", default=os.path.join(here, "..", "keys"))
    ap.add_argument("--recovery-keys", help="res/keys from the recovery ramdisk, to check the key matches")
    ap.add_argument("--scatter", help="scatter.txt to embed (the MediaTek recovery requires one)")
    a = ap.parse_args()

    if not os.path.exists(a.binary):
        die(f"update-binary not found: {a.binary} (run make in tools/flasher)")
    key_pem, cert = ensure_keys(a.keys)
    n, e = cert_modulus_exponent(cert)

    if a.recovery_keys:
        rk = open(a.recovery_keys).read()
        mine = dumpkey_v1(n)
        if rk.strip().rstrip(",").startswith(mine) or rk.strip() == mine:
            print("recovery res/keys: MATCHES the AOSP test key")
        else:
            versions = parse_res_keys(rk)
            if any(k[1] == n for k in versions):
                print("recovery res/keys: modulus matches the AOSP test key")
            else:
                die("recovery res/keys does NOT match the signing key - the recovery would reject this zip")

    print("building zip...")
    if not a.scatter:
        print("WARNING: no --scatter given; the stock MediaTek recovery will refuse the package")
    build_zip(a.image, a.binary, a.out, a.scatter)
    print("signing...")
    sign_zip(a.out, key_pem, cert)
    print("verifying like the recovery does...")
    result = recovery_verify(a.out, n, e)
    if result != "OK":
        die(f"self-verification failed: {result}")
    print(f"OK: {a.out} ({os.path.getsize(a.out)} bytes) signed and verified")


if __name__ == "__main__":
    main()
