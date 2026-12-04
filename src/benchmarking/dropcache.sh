#!/usr/bin/env bash
# empty the page cache for the HDB, so the next run has to read it from disk
# with passwordless sudo: drop every clean page; otherwise ask the kernel to drop each HDB file's pages (no root needed)
# usage: src/benchmarking/dropcache.sh <hdb dir>
sync
if sudo -n true 2>/dev/null; then
  echo 3 | sudo tee /proc/sys/vm/drop_caches > /dev/null
else
  python3 -c '
import os, sys
for root, _, files in os.walk(sys.argv[1]):
    for f in files:
        try:
            fd = os.open(os.path.join(root, f), os.O_RDONLY)
            os.posix_fadvise(fd, 0, 0, os.POSIX_FADV_DONTNEED)
            os.close(fd)
        except OSError:
            pass
' "$1"
fi