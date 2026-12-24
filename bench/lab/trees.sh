#!/bin/bash
# trees.sh <name>=<commit> ...: builds trompa's client of each commit
set -e
here="$PWD"
for word in "$@"; do
  name="${word%%=*}"; mkdir -p "../trees/$name"; git archive "${word#*=}" | tar x -C "../trees/$name"
  (cd "../trees/$name"; zig build competitors -Drelease --prefix "$here/out/$name"; rm -rf .zig-cache)
done
