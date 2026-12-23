#!/bin/bash
# trees.sh <name>=<commit>[+<patch>...] ...: builds trompa's client of each commit, with the patches of this directory
set -e
here="$PWD"
for word in "$@"; do
  name="${word%%=*}"; rest="${word#*=}"; IFS=+ read -r commit patches <<< "$rest"
  mkdir -p "../trees/$name"; git archive "$commit" | tar x -C "../trees/$name"
  (cd "../trees/$name"; cp "$here/build.zig.zon" .
   for patch in ${patches//+/ }; do python3 "$here/bench/lab/${patch%%:*}.py" . "${patch#*:}"; done
   zig build competitors -Drelease --prefix "$here/out/$name"; rm -rf .zig-cache)
done
