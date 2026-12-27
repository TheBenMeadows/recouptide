#!/usr/bin/env bash
# Chromium's headless shell needs libnss3, libnspr4 and libasound2. Without root: download the
# Debian/Ubuntu packages and unpack them under web/tools/.syslibs, then print the LD_LIBRARY_PATH
# line to export before `node web/tools/page.test.mjs`. On a machine that has them, skip this.
set -euo pipefail
cd "$(dirname "$0")"
D=.syslibs
mkdir -p "$D/debs" && cd "$D/debs"
apt-get download libnss3 libnspr4 libasound2t64 2>/dev/null || apt-get download libnss3 libnspr4 libasound2
for f in *.deb; do dpkg -x "$f" ../root; done
cd ../root
echo "export LD_LIBRARY_PATH=$PWD/usr/lib/x86_64-linux-gnu:$PWD/usr/lib/x86_64-linux-gnu/nss"
