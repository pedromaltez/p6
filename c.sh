#!/bin/bash
# p6 compare  --  READ-ONLY. Opens the disk for reading only; writes nothing to it.
# Compares the old-position copy of the "home" filesystem with the new-position
# copy, chunk by chunk, over the window where both copies should exist.
# All offsets are in MiB (1 MiB = 2048 sectors).
set -u
DEV=${DEV:-/dev/nvme0n1}
U=${U:-1048576}     # bytes per unit; only changed for testing
A=2302071           # old start of filesystem (sector 4714641408)
S=103365            # shift               (211691520 sectors)
B=$((A+S))          # new start           (sector 4926332928)
N=1048576           # filesystem length   (2147483648 sectors)
F=234760            # lowest filesystem offset GParted got to
LO=${LO:-230000}    # start of window
HI=$((F+S))         # 338125: above this the old copy is already overwritten
STEP=${STEP:-16}
LOG=${LOG:-/tmp/p6cmp.log}
TEST=${TEST:-0}

die(){ echo "ABORT: $*"; exit 1; }
temp(){ smartctl -A "$DEV" 2>/dev/null | awk '/^Temperature:/{print $2; exit}'; }

if [ "$TEST" = 0 ]; then
  [ "$(id -u)" = 0 ] || die "run with sudo"
  [ "$(cat /sys/block/nvme0n1/nvme0n1p6/start)" = 4714641408 ] || die "p6 start is not as expected"
  [ "$(cat /sys/block/nvme0n1/nvme0n1p6/size)" = 2359175168 ] || die "p6 size is not as expected"
  sig=$(dd if="$DEV" bs=1M skip=$A count=1 status=none | dd bs=1 skip=3 count=4 status=none)
  [ "$sig" = "NTFS" ] || die "no NTFS header at old start"
fi
[ $((B)) = 2405436 ] || die "arithmetic"

echo "p6 compare (read-only) window $LO..$HI MiB, step $STEP MiB"
: > "$LOG"
prev=""; rs=$LO; ndiff=0; nsame=0; hidiff=-1; lodiff=-1; n=0
d=$LO
while [ $d -lt $HI ]; do
  len=$STEP; [ $((d+len)) -gt $HI ] && len=$((HI-d))
  cmp -s -n $((len*U)) -i $(((A+d)*U)):$(((B+d)*U)) "$DEV" "$DEV"; rc=$?
  case $rc in
    0) st=SAME; nsame=$((nsame+1));;
    1) st=DIFF
       if [ $d -ge $F ]; then ndiff=$((ndiff+1)); hidiff=$((d+len)); [ $lodiff -lt 0 ] && lodiff=$d; fi;;
    *) die "read error at filesystem offset $d MiB (cmp rc=$rc)";;
  esac
  if [ "$st" != "$prev" ]; then
    [ -n "$prev" ] && echo "$rs..$d $prev" >> "$LOG"
    prev=$st; rs=$d
  fi
  d=$((d+len)); n=$((n+1))
  if [ $((n % 400)) = 0 ]; then
    t=""; [ "$TEST" = 0 ] && t=$(temp)
    echo "  at $d MiB  ($(( (d-LO)*100/(HI-LO) ))%)  temp ${t:-?}C"
    if [ -n "$t" ] && [ "$t" -ge 70 ]; then
      echo "  drive warm, pausing until 60C"
      while [ "$(temp)" -gt 60 ]; do sleep 20; done
    fi
  fi
done
echo "$rs..$d $prev" >> "$LOG"

lines=$(wc -l < "$LOG")
echo "---- ranges (filesystem offset in MiB) ----"
if [ "$lines" -le 30 ]; then cat "$LOG"; else head -15 "$LOG"; echo "  ... $((lines-30)) more ..."; tail -15 "$LOG"; fi
echo "---- summary ----"
echo "ranges=$lines  same_chunks=$nsame  diff_chunks_at_or_above_$F=$ndiff"
echo "LOWEST_DIFF_ABOVE_F=$lodiff  HIGHEST_DIFF_END=$hidiff"
echo "full list: $LOG"
