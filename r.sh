#!/bin/bash
# p6 restore  --  finishes the move of the "home" filesystem.
# Writes the lower 250000 MiB of the filesystem from the verified image on the SATA drive
# to its new position on the NVMe drive. The part above 250000 MiB is already there.
# Every chunk is read back from the NVMe drive and compared with the image.
# Safe to re-run: chunks that already match are skipped.
set -u
DEV=${DEV:-/dev/nvme0n1}
U=${U:-1048576}        # bytes per unit; only changed for testing
TEST=${TEST:-0}
A=2302071              # old filesystem start (sector 4714641408)
S=103365               # shift
B=$((A+S))             # new filesystem start (sector 4926332928)
N=1048576              # filesystem length (1 TiB)
TOP=250000
CH=${CH:-1000}
DIR=${DIR:-/mnt/media/p6rescue}
IMG=$DIR/home.img
POS=$DIR/home.img.pos
TMAX=${TMAX:-65}; TOK=${TOK:-52}
STOPAT=${STOPAT:--1}   # testing only

die(){ echo; echo "ABORT: $*"; exit 1; }
if [ "$TEST" = 0 ]; then RD="iflag=direct"; WR="oflag=direct conv=notrunc,fsync"; else RD=""; WR="conv=notrunc"; fi
temp(){ [ "$TEST" = 0 ] && smartctl -A "$DEV" 2>/dev/null | awk '/^Temperature:/{print $2; exit}'; }
gate(){
  local t; t=$(temp)
  if [ -n "$t" ] && [ "$t" -ge "$TMAX" ]; then
    echo; echo "  drive at ${t}C, pausing until ${TOK}C"
    while t=$(temp); [ -z "$t" ] || [ "$t" -gt "$TOK" ]; do sleep 15; done
  fi
}
# same D LEN : is the image at filesystem offset D identical to the NVMe drive at the new position?
# Any read failure or short read counts as "not the same".
same(){ dd if="$DEV" bs=$U skip=$((B+$1)) count=$2 $RD status=none | cmp -s -n $(($2*U)) -i $(($1*U)):0 "$IMG" -; }

[ $B = 2405436 ] && [ $((TOP % CH)) = 0 ] || die "arithmetic"
[ -f "$IMG" ] || die "no image at $IMG (is media mounted?)"
[ "$(cat "$POS" 2>/dev/null)" = "$N" ] || die "image is not marked complete"
[ "$(stat -c %s "$IMG")" = $((N*U)) ] || die "image has the wrong size"
if [ "$TEST" = 0 ]; then
  [ "$(id -u)" = 0 ] || die "run with sudo"
  grep -q nvme0n1 /proc/mounts && die "something on the NVMe drive is mounted"
  [ "$(cat /sys/block/nvme0n1/nvme0n1p6/start)" = $((A*2048)) ] || die "p6 start is not as expected"
  [ "$(cat /sys/block/nvme0n1/nvme0n1p6/size)" = 2359175168 ] || die "p6 size is not as expected"
  [ "$(dd if="$IMG" bs=1 skip=3 count=4 status=none)" = "NTFS" ] || die "image does not start with an NTFS header"
  [ -n "$(temp)" ] || die "cannot read drive temperature"
fi

echo "step 1 (read-only): checking that the image and the NVMe new position line up"
for d in 250000 400000 600000 800000 1047000; do
  same $d 1000 || die "image and NVMe drive differ at filesystem offset $d MiB; nothing was written"
  echo "  offset $d MiB: identical"
done
echo "step 2: write filesystem offsets 0..$TOP MiB from the image"
echo "        to NVMe disk $B..$((B+TOP)) MiB (sectors $((B*2048))..$(((B+TOP)*2048)))"
echo; read -r -p "Type RESTORE to go ahead: " ans; [ "$ans" = RESTORE ] || die "not confirmed, nothing done"
d=0; wrote=0; skipped=0
while [ $d -lt $TOP ]; do
  len=$CH
  if [ $STOPAT -ge 0 ] && [ $d -ge $STOPAT ]; then die "simulated failure at $d"; fi
  if same $d $len; then skipped=$((skipped+1))
  else
    dd if="$IMG" of="$DEV" bs=$U skip=$d seek=$((B+d)) count=$len $WR status=none \
      || die "write failed at $d MiB. Your data is safe in the image. Power off, let it cool, boot the USB, mount media and re-run: finished chunks are skipped"
    same $d $len || die "read-back check failed at $d MiB. Your data is safe in the image. Send a photo before re-running"
    wrote=$((wrote+1))
  fi
  d=$((d+len))
  printf "\r  %d of %d MiB (%d%%)  written %d  already correct %d  temp %sC   " $d $TOP $((d*100/TOP)) $wrote $skipped "$(temp)"; gate
done
echo; echo "RESTORE COMPLETE: $wrote chunks written and verified, $skipped already correct"
