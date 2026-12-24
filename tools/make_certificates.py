#!/usr/bin/env python3
"""Makes the certificates of the TLS tests.

    python3 tools/make_certificates.py src/sim/certificates

It needs the Python package `cryptography`. The keys are for tests alone, and each run makes new ones. The
names say what is wrong with a certificate of a server. `good` and `private` have no fault of their own:
`private` is what PostgreSQL's documentation tells a reader to make, with a common name and no list of names.
A client shows `for_a_client`, `client_rsa` and `client_long`, which have more certificates behind them,
`client_expired` and `client_impostor`.
"""

import datetime
import hashlib
import ipaddress
import pathlib
import sys

from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec, rsa
from cryptography.x509.oid import ExtendedKeyUsageOID, NameOID

START = datetime.datetime(2026, 1, 1, tzinfo=datetime.timezone.utc)
END = datetime.datetime(2126, 1, 1, tzinfo=datetime.timezone.utc)
HOST = "db.test"
SERVER = ExtendedKeyUsageOID.SERVER_AUTH
CLIENT = ExtendedKeyUsageOID.CLIENT_AUTH
# `client_certificates_bytes_max` of src/tls/limits.zig.
LONG_BYTES = 8192
# stdx reads no longer extension than one of 1,024 bytes.
FILLER_BYTES = 960


def name_of(text):
    return x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, text)])


class Authority:
    """A CA with its key. `issuer` is null for a root. Extensions with `filler_bytes` make its certificate longer."""

    def __init__(self, text, issuer=None, filler_bytes=0):
        self.key = ec.generate_private_key(ec.SECP256R1())
        self.name = name_of(text)
        parent = issuer or self
        usage = {name: name in ("key_cert_sign", "crl_sign") for name in USAGES}
        made = (
            builder(self.name, parent.name, self.key)
            .add_extension(x509.BasicConstraints(ca=True, path_length=None), critical=True)
            .add_extension(x509.KeyUsage(**usage), critical=True)
        )
        for index, start in enumerate(range(0, filler_bytes, FILLER_BYTES)):
            filler = bytes(min(FILLER_BYTES, filler_bytes - start))
            identifier = x509.ObjectIdentifier(f"2.25.{index + 1}")
            made = made.add_extension(x509.UnrecognizedExtension(identifier, filler), critical=False)
        self.certificate = made.sign(parent.key, hashes.SHA256())


USAGES = (
    "digital_signature", "content_commitment", "key_encipherment", "data_encipherment", "key_agreement",
    "key_cert_sign", "crl_sign", "encipher_only", "decipher_only",
)


def builder(subject, issuer, key, start=START, end=END):
    return (
        x509.CertificateBuilder()
        .subject_name(subject)
        .issuer_name(issuer)
        .public_key(key.public_key())
        .serial_number(x509.random_serial_number())
        .not_valid_before(start)
        .not_valid_after(end)
    )


def leaf(authority, names=(x509.DNSName(HOST),), purpose=SERVER, key=None, subject=HOST, end=END):
    """A certificate of a server, and its key."""
    key = key or ec.generate_private_key(ec.SECP256R1())
    made = builder(name_of(subject), authority.name, key, end=end)
    if names:
        made = made.add_extension(x509.SubjectAlternativeName(names), critical=False)
    if purpose:
        usage = {name: name == "digital_signature" for name in USAGES}
        made = made.add_extension(x509.KeyUsage(**usage), critical=True)
        made = made.add_extension(x509.ExtendedKeyUsage([purpose]), critical=False)
    else:
        # OpenSSL adds this one by itself from its version 3.2 on.
        made = made.add_extension(x509.SubjectKeyIdentifier.from_public_key(key.public_key()), critical=False)
    return made.sign(authority.key, hashes.SHA256()), key


def write_old_form(path, key):
    path.write_bytes(key.private_bytes(
        serialization.Encoding.PEM, serialization.PrivateFormat.TraditionalOpenSSL, serialization.NoEncryption()
    ))


def self_signed():
    key = ec.generate_private_key(ec.SECP256R1())
    made = builder(name_of(HOST), name_of(HOST), key)
    made = made.add_extension(x509.SubjectAlternativeName([x509.DNSName(HOST)]), critical=False)
    return made.sign(key, hashes.SHA256()), key


def long_chain(root, key):
    """The most certificates that a client can show, with the most bytes. The root signed the first one, so a server
    reads no other. A signature of ECDSA has not always the same length, so this makes the last one again until the sum
    is right."""
    chain = [leaf(root, purpose=CLIENT, key=key)[0]]
    chain += [Authority(f"trompa test long {index}", root, 2 * FILLER_BYTES).certificate for index in range(2)]
    filler_bytes = 2 * FILLER_BYTES
    while True:
        last = Authority("trompa test long 2", root, filler_bytes).certificate
        missing = LONG_BYTES - sum(len(item.public_bytes(serialization.Encoding.DER)) for item in [*chain, last])
        if missing == 0:
            return [*chain, last]
        filler_bytes += missing


class NoAuthority:
    """A server's certificate that signs another one, which only a CA may do."""

    def __init__(self, certificate, key):
        self.certificate, self.key, self.name = certificate, key, certificate.subject


def write(directory, name, certificates, key=None):
    text = b"".join(item.public_bytes(serialization.Encoding.PEM) for item in certificates)
    (directory / f"{name}.pem").write_bytes(text)
    if key:
        private = key.private_bytes(
            serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8, serialization.NoEncryption()
        )
        (directory / f"{name}.key.pem").write_bytes(private)


def main():
    directory = pathlib.Path(sys.argv[1])
    directory.mkdir(parents=True, exist_ok=True)
    root = Authority("trompa test root")
    # A CA with the same name and another key. Only its signature tells it from the root.
    impostor = Authority("trompa test root")
    middle = Authority("trompa test intermediate", root)
    write(directory, "root", [root.certificate])

    good, good_key = leaf(root)
    write(directory, "good", [good], good_key)
    info = good_key.public_key().public_bytes(
        serialization.Encoding.DER, serialization.PublicFormat.SubjectPublicKeyInfo
    )
    (directory / "good.pin").write_text(hashlib.sha256(info).hexdigest())
    certificate, key = leaf(root, key=rsa.generate_private_key(public_exponent=65537, key_size=2048))
    write(directory, "good_rsa", [certificate], key)
    certificate, key = leaf(root, names=[x509.DNSName("*.db.test")])
    write(directory, "good_wildcard", [certificate], key)
    certificate, key = leaf(middle)
    write(directory, "good_intermediate", [certificate, middle.certificate], key)
    write(directory, "no_intermediate", [certificate], key)
    certificate, key = leaf(root, names=(), purpose=None)
    write(directory, "private", [certificate], key)

    certificate, key = leaf(root, end=START + datetime.timedelta(days=1))
    write(directory, "expired", [certificate], key)
    certificate, key = leaf(root, names=[x509.DNSName("other.test")])
    write(directory, "other_name", [certificate], key)
    certificate, key = leaf(root, names=[x509.IPAddress(ipaddress.ip_address("192.0.2.10"))])
    write(directory, "address", [certificate], key)
    certificate, key = leaf(impostor)
    write(directory, "impostor", [certificate], key)
    certificate, key = self_signed()
    write(directory, "self_signed", [certificate], key)
    certificate, key = leaf(NoAuthority(good, good_key))
    write(directory, "signed_by_server", [certificate, good], key)
    certificate, key = leaf(root, purpose=CLIENT)
    write(directory, "for_a_client", [certificate], key)
    # The same key as `openssl ecparam -genkey` writes it.
    write_old_form(directory / "for_a_client.sec1.key.pem", key)

    large_key = rsa.generate_private_key(public_exponent=65537, key_size=4096)
    certificate, key = leaf(middle, purpose=CLIENT, key=large_key)
    write(directory, "client_rsa", [certificate, middle.certificate], key)
    # The same key as `openssl genrsa` wrote it before OpenSSL 3.
    write_old_form(directory / "client_rsa.pkcs1.key.pem", key)
    write(directory, "client_long", long_chain(root, large_key), large_key)
    certificate, key = leaf(root, purpose=CLIENT, end=START + datetime.timedelta(days=1))
    write(directory, "client_expired", [certificate], key)
    certificate, key = leaf(impostor, purpose=CLIENT)
    write(directory, "client_impostor", [certificate], key)


if __name__ == "__main__":
    main()
