#!/bin/bash
# p6 table  --  last step: point partition 6 at the filesystem's new position.
# Changes only partition 6's start and size in the partition table (same partition ID, type,
# name and flags), then updates the "starts at sector" field in the NTFS header to match,
# then runs a read-only consistency check on the real partition.
set -u
DEV=${DEV:-/dev/nvme0n1}
TEST=${TEST:-0}
OLDS=4714641408; OLDZ=2359175168      # current start and size of p6 (sectors)
NEWS=4926332928; NEWZ=2147483648      # where the filesystem now is, and its length
FSSECT=2147483640                     # sector count recorded inside the NTFS header
die(){ echo; echo "ABORT: $*"; exit 1; }
u(){ od -A n -t u$1 -j $2 -N $1 | tr -d ' '; }

if [ "$TEST" = 0 ]; then
  [ "$(id -u)" = 0 ] || die "run with sudo"
  grep -q nvme0n1 /proc/mounts && die "something on the NVMe drive is mounted"
fi
# 1. the filesystem must really be at the new position
dd if="$DEV" bs=512 skip=$NEWS count=1 status=none > /tmp/boot.new || die "cannot read new position"
[ "$(dd if=/tmp/boot.new bs=1 skip=3 count=4 status=none)" = "NTFS" ] || die "no NTFS header at the new position"
[ "$(u 8 40 < /tmp/boot.new)" = "$FSSECT" ] || die "NTFS header at new position has an unexpected size"
[ "$(u 2 510 < /tmp/boot.new)" = 43605 ] || die "NTFS header at new position has no boot signature"
echo "NTFS header found at the new position (sector $NEWS), size field correct"

# 2. partition table
sfdisk --dump "$DEV" > /tmp/gpt.before || die "cannot read the partition table"
echo "---- current partition table ----"; cat /tmp/gpt.before
old="start= *$OLDS, size= *$OLDZ,"; new="start= *$NEWS, size= *$NEWZ,"
if [ "$(grep -c -E "$new" /tmp/gpt.before)" = 1 ] && [ "$(grep -c -E "start= *$OLDS," /tmp/gpt.before)" = 0 ]; then
  echo "partition table already points at the new position"
else
  [ "$(grep -c -E "$old" /tmp/gpt.before)" = 1 ] || die "partition 6 is not where expected in the table"
  sed -E "s/$old/start= $NEWS, size= $NEWZ,/" /tmp/gpt.before > /tmp/gpt.after
  [ "$(diff /tmp/gpt.before /tmp/gpt.after | grep -c '^[<>]')" = 2 ] || die "edit touched more than one line"
  echo "---- the one line that changes ----"; diff /tmp/gpt.before /tmp/gpt.after | grep '^[<>]'
  echo; read -r -p "Type TABLE to write this change: " ans; [ "$ans" = TABLE ] || die "not confirmed, nothing done"
  sfdisk "$DEV" < /tmp/gpt.after > /tmp/sfdisk.log 2>&1 || { cat /tmp/sfdisk.log; die "sfdisk failed; send a photo"; }
  sfdisk --dump "$DEV" > /tmp/gpt.now
  [ "$(grep -c -E "$new" /tmp/gpt.now)" = 1 ] || die "table does not show the new position after writing"
  for k in label-id first-lba last-lba; do
    [ "$(grep "^$k" /tmp/gpt.before)" = "$(grep "^$k" /tmp/gpt.now)" ] || die "$k changed unexpectedly"
  done
  [ "$(grep -v -E "$old" /tmp/gpt.before | grep 'start=')" = "$(grep -v -E "$new" /tmp/gpt.now | grep 'start=')" ] || die "another partition's entry changed unexpectedly"
  echo "partition table updated; all other entries unchanged"
fi
if [ "$TEST" = 0 ]; then
  partprobe "$DEV" 2>/dev/null; sleep 2
  [ "$(cat /sys/block/nvme0n1/nvme0n1p6/start)" = "$NEWS" ] && [ "$(cat /sys/block/nvme0n1/nvme0n1p6/size)" = "$NEWZ" ] \
    || die "the running system has not picked up the new table yet (table on disk is correct). Send a photo"
fi

# 3. NTFS header field "hidden sectors" = partition start (low 32 bits)
h=$((NEWS & 0xFFFFFFFF)); cur=$(u 4 28 < /tmp/boot.new)
if [ "$cur" = "$h" ]; then echo "NTFS start field already correct ($h)"
else
  [ "$cur" = $((OLDS & 0xFFFFFFFF)) ] || die "NTFS start field has an unexpected value ($cur)"
  printf "$(printf '\\%03o\\%03o\\%03o\\%03o' $((h&255)) $((h>>8&255)) $((h>>16&255)) $((h>>24&255)))" \
    | dd of="$DEV" bs=1 seek=$((NEWS*512+28)) count=4 conv=notrunc status=none || die "could not write NTFS start field"
  sync
  [ "$(dd if="$DEV" bs=512 skip=$NEWS count=1 status=none | u 4 28)" = "$h" ] || die "NTFS start field did not read back correctly"
  echo "NTFS start field updated: $cur -> $h"
fi

# 4. read-only consistency check of the real partition
if [ "$TEST" = 0 ]; then
  echo "---- consistency check of /dev/nvme0n1p6 (read-only) ----"
  ntfsresize --info --force --no-progress-bar /dev/nvme0n1p6 2>&1 | tail -9
fi
echo "DONE"
