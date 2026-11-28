#!/bin/bash
# p6 image  --  builds a complete copy of the "home" filesystem as a file on the SATA drive.
# It only READS from the NVMe drive. The only thing it writes is the image file.
#   sudo bash i.sh          build (or resume building) the image
#   sudo bash i.sh check    read-only checks of the finished image
# Filesystem offsets below 250000 MiB are read from the old position, the rest from the new
# position (verified identical/complete by the compare step). Offsets are MiB.
set -u
DEV=${DEV:-/dev/nvme0n1}
U=${U:-1048576}        # bytes per unit; only changed for testing
TEST=${TEST:-0}
A=2302071              # old filesystem start (sector 4714641408)
S=103365               # shift
B=$((A+S))             # new filesystem start (sector 4926332928)
N=1048576              # filesystem length (1 TiB)
TOP=250000             # below this: old position; from here up: new position
CH=${CH:-1000}
DIR=${DIR:-/mnt/media/p6rescue}
OUT=$DIR/home.img
POS=$DIR/home.img.pos
TMAX=${TMAX:-65}; TOK=${TOK:-52}
STOPAT=${STOPAT:--1}   # testing only

die(){ echo; echo "ABORT: $*"; exit 1; }
if [ "$TEST" = 0 ]; then RD="iflag=direct"; else RD=""; fi
temp(){ [ "$TEST" = 0 ] && smartctl -A "$DEV" 2>/dev/null | awk '/^Temperature:/{print $2; exit}'; }
gate(){
  local t; t=$(temp)
  if [ -n "$t" ] && [ "$t" -ge "$TMAX" ]; then
    echo; echo "  drive at ${t}C, pausing until ${TOK}C"
    while t=$(temp); [ -z "$t" ] || [ "$t" -gt "$TOK" ]; do sleep 15; done
  fi
}
[ $B = 2405436 ] && [ $((TOP % CH)) = 0 ] || die "arithmetic"

if [ "${1:-}" = check ]; then
  [ -f "$OUT" ] || die "no image at $OUT"
  [ "$(cat "$POS" 2>/dev/null)" = "$N" ] || die "image is not complete (position $(cat "$POS" 2>/dev/null))"
  echo "image size: $(stat -c %s "$OUT") bytes (expected $((N*U)))"
  echo "---- filesystem consistency check (read-only) ----"
  ntfsresize --info --force --no-progress-bar "$OUT" 2>&1 | tail -15
  echo "---- mounting read-only and listing ----"
  mkdir -p /mnt/home
  ntfs-3g -o ro "$OUT" /mnt/home || die "could not mount the image read-only"
  df -h /mnt/home | tail -1
  ls /mnt/home | head -25
  echo "entries found: $(find /mnt/home -xdev 2>/tmp/find.err | wc -l)   read errors: $(wc -l < /tmp/find.err)"
  umount /mnt/home
  exit 0
fi

if [ "$TEST" = 0 ]; then
  [ "$(id -u)" = 0 ] || die "run with sudo"
  grep -q nvme0n1 /proc/mounts && die "something on the NVMe drive is mounted"
  grep -q '^/dev/sda2 /mnt/media [^ ]* rw' /proc/mounts || die "/mnt/media is not mounted read-write"
  [ "$(cat /sys/block/nvme0n1/nvme0n1p6/start)" = $((A*2048)) ] || die "p6 start is not as expected"
  [ "$(cat /sys/block/nvme0n1/nvme0n1p6/size)" = 2359175168 ] || die "p6 size is not as expected"
  sig=$(dd if="$DEV" bs=1M skip=$A count=1 status=none | dd bs=1 skip=3 count=4 status=none)
  [ "$sig" = "NTFS" ] || die "no NTFS header at old start"
  [ -n "$(temp)" ] || die "cannot read drive temperature"
fi
mkdir -p "$DIR" || die "cannot create $DIR"
d=0
if [ -f "$POS" ]; then
  d=$(cat "$POS"); case "$d" in ''|*[!0-9]*) die "position file unreadable";; esac
  [ -f "$OUT" ] || die "position file exists but image is missing"
  echo "resuming at $d of $N MiB"
elif [ "$TEST" = 0 ]; then
  free=$(df --output=avail -m "$DIR" | tail -1)
  [ "$free" -ge $((N+20000)) ] || die "not enough free space on media ($free MiB)"
fi
[ "$d" -lt "$N" ] || { echo "IMAGE already complete"; exit 0; }
echo "building $OUT : $N MiB, reading the NVMe drive only"
while [ $d -lt $N ]; do
  len=$CH; [ $((d+len)) -gt $N ] && len=$((N-d))
  if [ $d -lt $TOP ]; then src=$((A+d)); else src=$((B+d)); fi
  if [ $STOPAT -ge 0 ] && [ $d -ge $STOPAT ]; then die "simulated failure at $d"; fi
  dd if="$DEV" of="$OUT" bs=$U skip=$src seek=$d count=$len $RD conv=notrunc,fsync status=none \
    || { sync; die "read or write failed at $d MiB. Nothing is lost. Power off, let it cool, boot the USB, mount media again and re-run: it resumes"; }
  d=$((d+len))
  echo $d > "$POS.tmp" && sync "$POS.tmp" && mv "$POS.tmp" "$POS" || die "cannot record position"
  printf "\r  %d of %d MiB (%d%%)  temp %sC   " $d $N $((d*100/N)) "$(temp)"; gate
done
sync
echo; echo "IMAGE COMPLETE: $OUT"
