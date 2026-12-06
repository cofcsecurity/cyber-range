#!/usr/bin/env python3
"""Roadrunner Express: decryptor (organizer / Gold tool).

Usage: decryptor.py <folder> <keyfile>
Reverses the drill encryptor: every <name>.rre in <folder> becomes <name>
again. Works on the samba folder and on the fs folder's files copied out of
the share. The key file is the one apply.sh generated on the Caldera box
(/opt/caldera/rre-key.txt).
"""

import os
import subprocess
import sys


def main():
    if len(sys.argv) != 3:
        sys.stderr.write("usage: decryptor.py <folder> <keyfile>\n")
        return 2
    folder, key = sys.argv[1], sys.argv[2]
    if not os.path.isdir(folder) or not os.path.isfile(key):
        sys.stderr.write("decryptor: bad folder or key\n")
        return 2
    n = 0
    for name in sorted(os.listdir(folder)):
        if not name.endswith(".rre"):
            continue
        rre = os.path.join(folder, name)
        out = rre[:-4]
        if os.path.exists(out):
            os.remove(rre)          # a plaintext copy already exists
            continue
        rc = subprocess.run(["openssl", "enc", "-d", "-aes-256-cbc", "-pbkdf2",
                             "-pass", "file:" + key, "-in", rre, "-out", out],
                            capture_output=True).returncode
        if rc == 0:
            os.remove(rre)
            n += 1
    print("roadrunner: decrypted %d files" % n)
    return 0


if __name__ == "__main__":
    sys.exit(main())