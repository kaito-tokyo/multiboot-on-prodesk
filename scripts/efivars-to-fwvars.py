# Turn one efivars file (4-byte attributes + EFI_SIGNATURE_LISTs) into virt-fw-vars arguments.
#   python3 -I efivars-to-fwvars.py /sys/firmware/efi/efivars/db-<guid> --add-db CERTDIR
# X.509 entries are written to CERTDIR and given as "<opt>-cert OWNER FILE"; SHA-256 entries as
# "<opt>-hash OWNER HEX". Used by scripts/qemu-test-esp.sh to copy the real PK/KEK/db/dbx into OVMF.
import os, struct, sys, uuid

X509 = uuid.UUID('a5c059a1-94e4-4aa7-87b5-ab155c2bf072')
SHA256 = uuid.UUID('c1c41626-504c-4092-aca9-41f936934328')
path, opt, outdir = sys.argv[1:4]
name = os.path.basename(path).split('-')[0]
d = open(path, 'rb').read()[4:]
off = n = 0
while off < len(d):
    t = uuid.UUID(bytes_le=d[off:off + 16])
    ls, hs, ss = struct.unpack('<III', d[off + 16:off + 28])
    p = off + 28 + hs
    while p < off + ls:
        owner = uuid.UUID(bytes_le=d[p:p + 16])
        data = d[p + 16:p + ss]
        if t == X509:
            f = os.path.join(outdir, f'{name}-{n}.der')
            open(f, 'wb').write(data)
            print(f'{opt}-cert', owner, f)
        elif t == SHA256:
            print(f'{opt}-hash', owner, data.hex())
        else:
            sys.exit(f'{path}: unsupported signature type {t}')
        n += 1
        p += ss
    off += ls
