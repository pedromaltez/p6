#!/bin/bash
# p6 finish  --  completes the interrupted move of the "home" filesystem.
#   sudo bash f.sh backup  TOP          save the region that "copy" will overwrite (undo data)
#   sudo bash f.sh copy    TOP          finish the move, top-down, 1 GiB at a time, verified
#                                       (re-run the same command to resume after an interruption)
#   sudo bash f.sh restore TOP          put the saved region back (undo "copy")
# Offsets are MiB (1 MiB = 2048 sectors). "filesystem offset" = distance from the filesystem start.
set -u
echo "f.sh is withdrawn: do not use (its verification step has a known flaw)."; exit 1
DEV=${DEV:-/dev/nvme0n1}
U=${U:-1048576}        # bytes per unit; only changed for testing
TEST=${TEST:-0}
A=2302071              # old filesystem start (sector 4714641408)
S=103365               # shift (211691520 sectors)
B=$((A+S))             # new filesystem start (sector 4926332928)
N=1048576              # filesystem length
P=1151941              # current p6 length (2359175168 sectors)
F=234760               # lowest filesystem offset GParted reached
HI=$((F+S))            # 338125: old copy is intact only below this offset
T0=$((A+P))            # 3454012: start of the unallocated space after p6
TAIL=361000            # usable unallocated space after p6
ST=$((T0+TAIL+2))      # one block in the unallocated space that records progress
CH=${CH:-1024}         # chunk size
TMAX=${TMAX:-65}; TOK=${TOK:-52}
STOPAT=${STOPAT:--1}   # testing only: simulate a failure at this offset

die(){ echo; echo "ABORT: $*"; exit 1; }
if [ "$TEST" = 0 ]; then RD="iflag=direct"; WR="oflag=direct conv=notrunc,fsync"; WRX=",fsync oflag=direct"; else RD=""; WR="conv=notrunc"; WRX=""; fi
temp(){ [ "$TEST" = 0 ] && smartctl -A "$DEV" 2>/dev/null | awk '/^Temperature:/{print $2; exit}'; }
gate(){
  local t; t=$(temp)
  if [ -n "$t" ] && [ "$t" -ge "$TMAX" ]; then
    echo; echo "  drive at ${t}C, pausing until ${TOK}C"
    while t=$(temp); [ -z "$t" ] || [ "$t" -gt "$TOK" ]; do sleep 15; done
  fi
}
# same X Y LEN : are LEN units at disk offsets X and Y identical (read straight from the disk)?
same(){ cmp -s <(dd if="$DEV" bs=$U skip=$1 count=$3 $RD status=none) <(dd if="$DEV" bs=$U skip=$2 count=$3 $RD status=none); }
# put X Y LEN : copy LEN units from disk offset X to disk offset Y
put(){ dd if="$DEV" of="$DEV" bs=$U skip=$1 seek=$2 count=$3 $RD $WR status=none; }
# verify_same FROM TO : every chunk of filesystem offsets FROM..TO must be identical at old and new position
verify_same(){
  local d=$1 len
  while [ $d -lt $2 ]; do
    len=$CH; [ $((d+len)) -gt $2 ] && len=$(($2-d))
    same $((A+d)) $((B+d)) $len || die "old and new copies differ at filesystem offset $d..$((d+len)) MiB"
    d=$((d+len)); printf "\r  checked up to %d MiB  temp %sC   " $d "$(temp)"
  done; echo
}

# progress record: "P6STATE1 <backup TOP> <copy TOP> <copy position>"
getstate(){ dd if="$DEV" bs=$U skip=$ST count=1 $RD status=none | tr -d '\0' | head -1; }
setstate(){ printf 'P6STATE1 %s %s %s\n' "$1" "$2" "$3" | dd of="$DEV" bs=$U seek=$ST count=1 conv=notrunc,sync${WRX} status=none || die "could not record progress"; }
readstate(){ SBK=0; SCT=0; SCD=0; local s; s=$(getstate); case "$s" in "P6STATE1 "*) read -r _ SBK SCT SCD <<< "$s";; esac
  case "$SBK$SCT$SCD" in *[!0-9]*) die "progress record unreadable: $s";; esac; }

MODE=${1:-}; TOP=${2:-}
case "$MODE" in backup|copy|restore) ;; *) die "usage: f.sh backup|copy|restore TOP";; esac
case "$TOP" in ''|*[!0-9]*) die "TOP must be a number";; esac
[ $((A+S)) = 2405436 ] && [ $HI = 338125 ] && [ $T0 = 3454012 ] || die "arithmetic"
[ "$TOP" -gt "$F" ] && [ "$TOP" -le "$HI" ] || die "TOP must be above $F and at most $HI"
[ "$TOP" -le "$TAIL" ] || die "TOP too large for the backup space"

if [ "$TEST" = 0 ]; then
  [ "$(id -u)" = 0 ] || die "run with sudo"
  grep -q nvme0n1 /proc/mounts && die "something on the NVMe drive is mounted"
  [ "$(cat /sys/block/nvme0n1/nvme0n1p6/start)" = $((A*2048)) ] || die "p6 start is not as expected"
  [ "$(cat /sys/block/nvme0n1/nvme0n1p6/size)" = $((P*2048)) ] || die "p6 size is not as expected"
  for f in /sys/block/nvme0n1/nvme0n1p*/start; do
    [ "$(cat $f)" -gt $((A*2048)) ] && die "unexpected partition after p6: $f"
  done
  [ "$(cat /sys/block/nvme0n1/size)" -ge $(((T0+TAIL+4)*2048)) ] || die "disk smaller than expected"
  sig=$(dd if="$DEV" bs=1M skip=$A count=1 status=none | dd bs=1 skip=3 count=4 status=none)
  [ "$sig" = "NTFS" ] || die "no NTFS header at old start"
  [ -n "$(temp)" ] || die "cannot read drive temperature"
fi

readstate
confirm(){ echo; read -r -p "Type $1 to go ahead: " ans; [ "$ans" = "$1" ] || die "not confirmed, nothing done"; }

if [ "$MODE" = backup ]; then
  echo "BACKUP: read  disk $B..$((B+TOP)) MiB  (sectors $((B*2048))..$(((B+TOP)*2048)))"
  echo "        write disk $T0..$((T0+TOP)) MiB (unallocated space after p6)"
  [ "$SCT" = 0 ] || die "a copy has already started (position $SCD); a backup taken now would not be an undo"
  confirm BACKUP
  d=0
  while [ $d -lt $TOP ]; do
    len=$CH; [ $((d+len)) -gt $TOP ] && len=$((TOP-d))
    put $((B+d)) $((T0+d)) $len || die "write failed at backup offset $d (nothing important changed; re-run backup)"
    same $((B+d)) $((T0+d)) $len || die "backup verify failed at offset $d"
    d=$((d+len)); printf "\r  backed up %d of %d MiB  temp %sC   " $d $TOP "$(temp)"; gate
  done
  setstate $TOP 0 0
  echo; echo "BACKUP COMPLETE and verified ($TOP MiB)"; exit 0
fi

if [ "$MODE" = restore ]; then
  echo "RESTORE: write the saved region back to disk $B..$((B+TOP)) MiB"
  [ "$SBK" = "$TOP" ] || die "no completed backup recorded for TOP=$TOP (recorded: $SBK)"
  confirm RESTORE
  d=0
  while [ $d -lt $TOP ]; do
    len=$CH; [ $((d+len)) -gt $TOP ] && len=$((TOP-d))
    put $((T0+d)) $((B+d)) $len || die "write failed at restore offset $d (re-run restore)"
    same $((T0+d)) $((B+d)) $len || die "restore verify failed at offset $d"
    d=$((d+len)); printf "\r  restored %d of %d MiB  temp %sC   " $d $TOP "$(temp)"; gate
  done
  setstate $TOP 0 0
  echo; echo "RESTORE COMPLETE: disk is as it was before the copy"; exit 0
fi

# ---- copy ----
if [ "$SBK" != "$TOP" ] && [ "${NOBACKUP:-0}" != 1 ]; then die "no completed backup recorded for TOP=$TOP (recorded: $SBK). Run backup first"; fi
if [ "$SCT" = 0 ]; then D=$TOP
else
  [ "$SCT" = "$TOP" ] || die "a copy with TOP=$SCT is already in progress; use that TOP"
  D=$SCD; echo "resuming: already done down to $D MiB"
fi
[ "$D" -gt 0 ] || { echo "COPY already complete"; exit 0; }
W=$((D+S)); [ $W -gt $HI ] && W=$HI
echo "COPY: filesystem offsets 0..$D MiB, top-down, from old position to new position"
echo "      read  disk $A..$((A+D)) MiB   write disk $B..$((B+D)) MiB"
echo "step 1: read-only check that offsets $D..$W are already identical at both positions"
verify_same $D $W
echo "check passed"
confirm COPY
setstate $SBK $TOP $D
d=$D
while [ $d -gt 0 ]; do
  len=$CH; [ $len -gt $d ] && len=$d
  e=$((d-len))
  if [ $e -le $STOPAT ]; then die "simulated failure at $d"; fi
  put $((A+e)) $((B+e)) $len || die "write failed for $e..$d. The old copy of this chunk is intact. Re-run the same command to resume"
  same $((A+e)) $((B+e)) $len || die "verify failed for $e..$d. The old copy of this chunk is intact. Send a photo before doing anything else"
  setstate $SBK $TOP $e
  d=$e; printf "\r  done down to %d MiB  temp %sC   " $d "$(temp)"; gate
done
echo; echo "COPY COMPLETE: filesystem is whole at its new position (disk $B MiB, sector $((B*2048)))"
