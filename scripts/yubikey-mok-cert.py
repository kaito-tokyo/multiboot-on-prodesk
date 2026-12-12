#!/usr/bin/env python3
"""Re-issue the self-signed MOK certificate for the key in YubiKey PIV slot 82.

mokutil 0.7.2 refuses certificates without a Subject Key Identifier, and
`ykman piv certificates generate` writes none. This builds a certificate for the
SAME key (no new key, the attestation stays valid) with the extensions of the
old, proven MOK.crt (openssl req -x509 defaults):
  SubjectKeyIdentifier, AuthorityKeyIdentifier, BasicConstraints CA:TRUE (critical)

Run on the machine the YubiKey is plugged into, in a venv with yubikey-manager:
  python3 -m venv ~/ykvenv && ~/ykvenv/bin/pip install yubikey-manager
  YUBIKEY_SERIAL=<serial> ~/ykvenv/bin/python yubikey-mok-cert.py mok/yubikey/yubikey-mok.pub.pem new.crt
It asks for the PIV PIN; touch the YubiKey when it blinks.
It only writes the PEM file. Put it into slot 82 afterwards with
  ykman piv certificates import --verify 82 new.crt
"""
import datetime
import getpass
import os
import sys

from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import padding, rsa
from cryptography.x509.oid import NameOID
from ykman.device import list_all_devices
from ykman.piv import sign_certificate_builder
from yubikit.core.smartcard import SmartCardConnection
from yubikit.piv import KEY_TYPE, SLOT, PivSession

SERIAL = int(os.environ["YUBIKEY_SERIAL"])  # the YubiKey that holds the MOK key (ykman list --serials)
SUBJECT = "ProDesk multiboot MOK (YubiKey)"
DAYS = 36500


def main(pub_path: str, out_path: str) -> None:
    with open(pub_path, "rb") as f:
        pub = serialization.load_pem_public_key(f.read())
    if not isinstance(pub, rsa.RSAPublicKey) or pub.key_size != 2048:
        sys.exit("expected an RSA 2048 public key")

    name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, SUBJECT)])
    now = datetime.datetime.now(datetime.timezone.utc).replace(microsecond=0)
    builder = (
        x509.CertificateBuilder()
        .subject_name(name)
        .issuer_name(name)
        .public_key(pub)
        .serial_number(x509.random_serial_number())
        .not_valid_before(now)
        .not_valid_after(now + datetime.timedelta(days=DAYS))
        .add_extension(x509.SubjectKeyIdentifier.from_public_key(pub), critical=False)
        .add_extension(x509.AuthorityKeyIdentifier.from_issuer_public_key(pub), critical=False)
        .add_extension(x509.BasicConstraints(ca=True, path_length=None), critical=True)
    )

    devices = [(d, i) for d, i in list_all_devices() if i.serial == SERIAL]
    if len(devices) != 1:
        sys.exit(f"YubiKey {SERIAL} not found (or found more than once)")
    device, _ = devices[0]
    with device.open_connection(SmartCardConnection) as conn:
        session = PivSession(conn)
        session.verify_pin(getpass.getpass("PIV PIN: "))
        print("Touch the YubiKey if it blinks...")
        cert = sign_certificate_builder(
            session, SLOT.RETIRED1, KEY_TYPE.RSA2048, builder, hashes.SHA256
        )

    # Self-check: same key as the attested one, and the signature verifies.
    if cert.public_key().public_numbers() != pub.public_numbers():
        sys.exit("public key mismatch")
    pub.verify(
        cert.signature,
        cert.tbs_certificate_bytes,
        padding.PKCS1v15(),
        cert.signature_hash_algorithm,
    )
    with open(out_path, "wb") as f:
        f.write(cert.public_bytes(serialization.Encoding.PEM))
    print(f"wrote {out_path}")
    print("SHA1", cert.fingerprint(hashes.SHA1()).hex(":").upper())


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    main(sys.argv[1], sys.argv[2])
