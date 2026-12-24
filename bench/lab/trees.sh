#!/bin/bash
# trees.sh <name>=<commit> ...: builds trompa's client of each commit
set -e
here="$PWD"
for word in "$@"; do
  name="${word%%=*}"; mkdir -p "../trees/$name"; commit="${word#*=}"; cpu="${commit#*@}"; [ "$cpu" = "$commit" ] && cpu=native; git archive "${commit%@*}" | tar x -C "../trees/$name"
  (cd "../trees/$name"; zig build competitors -Drelease -Dcpu="$cpu" --prefix "$here/out/$name"; rm -rf .zig-cache)
done
