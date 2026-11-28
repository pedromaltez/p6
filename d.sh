#!/bin/bash
# p6 diff detail -- READ-ONLY. Shows exactly what differs between the old-position and
# new-position copies in the 16 MiB chunk at filesystem offset 317024 MiB.
set -u
DEV=${DEV:-/dev/nvme0n1}
U=${U:-1048576}
A=2302071; B=2405436; D=${D:-317024}; L=${L:-16}
src=$(( (A+D)*U )); dst=$(( (B+D)*U ))
cmp -l -n $((L*U)) -i $src:$dst "$DEV" "$DEV" > /tmp/d.txt; rc=$?
[ $rc -le 1 ] || { echo "ABORT: read error (cmp rc=$rc)"; exit 1; }
n=$(wc -l < /tmp/d.txt)
[ "$n" -gt 0 ] || { echo "no differences in this chunk now"; exit 0; }
first=$(head -1 /tmp/d.txt | awk '{print $1}'); last=$(tail -1 /tmp/d.txt | awk '{print $1}')
echo "differing bytes: $n   first at byte $first   last at byte $last   (of $((L*U)) in the chunk)"
echo "span covers $(( (last-first)/4096 + 1 )) 4K-clusters; cluster number of first difference: $(( (D*U + first - 1)/4096 ))"
show(){ dd if="$DEV" bs=512 skip=$(( ($1 + $2)/512 )) count=1 status=none | od -A x -t x1z | head -${3:-6}; }
o1=$(( (first-1)/512*512 )); o2=$(( (last-1)/512*512 ))
echo "--- OLD position, at first difference ---"; show $src $o1
echo "--- NEW position, at first difference ---"; show $dst $o1
echo "--- OLD position, at last difference ---";  show $src $o2 4
echo "--- NEW position, at last difference ---";  show $dst $o2 4
if [ "${TEST:-0}" = 0 ]; then
  echo "--- where the filesystem says its journal (\$LogFile) is: VCN / LCN / length ---"
  ntfsinfo --force -i 2 -v /dev/nvme0n1p6 2>/dev/null | grep -a -i -A3 'runlist' | head -8
fi
