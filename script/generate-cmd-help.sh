#!/usr/bin/env bash
cd "$(dirname "$0")/.."
source ./script/setup.sh

incremental_dir=.incremental/generate-cmd-help.sh
this_file=./script/generate-cmd-help.sh
adoc_files=(docs/window-tiler-*.adoc)
incremental_file="$incremental_dir/$(shasum -a 256 "$this_file" "${adoc_files[@]}" | shasum -a 256 | awk '{print $1}')"

if test -f "$incremental_file"; then
    exit 0
fi

out_file='./Sources/Common/cmdHelpGenerated.swift'

window_tiler_prefix="window-tiler"
____usage_prefix="   USAGE:"
_______or_prefix="      OR:"
____strip_prefix="   "

triple_quote='"""'

cat << EOF > $out_file
// FILE IS GENERATED FROM docs/window-tiler-*.adoc files
// TO REGENERATE THE FILE RUN generate.sh

EOF

for file in "${adoc_files[@]}"; do
    subcommand=$(basename "$file" | sed 's/^window-tiler-//' | sed 's/\.adoc$//' | sed 's/-/_/g')
    sed -n -E '/tag::synopsis/, /end::synopsis/ p' "$file" | \
        sed '1d' | \
        sed '$d' | \
        sed '/^$/ d' | \
        sed "1   s/^$window_tiler_prefix/$____usage_prefix/" | \
        sed "2,$ s/^$window_tiler_prefix/$_______or_prefix/" | \
        sed     "s/^$____strip_prefix//" | \
        sed "1 s/^/let ${subcommand}_help_generated = $triple_quote\n/" | \
        sed "\$ s/$/\n${triple_quote}/" | \
        sed '2,$ s/^/    /' >> $out_file
done

rm -rf "$incremental_dir" && mkdir -p "$incremental_dir" && touch "$incremental_file"
