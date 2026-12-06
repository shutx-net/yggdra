#!/bin/sh
# Remakes the screenshots of the user guide, docs/guide/images/*.png. It runs the scripted runs `tour`
# and `calls` of bin/yggdra on the golden snapshots of fixtures/snapshots/golden, and copies seven of
# their frames. The pictures are documentation images: run this again when the look of the viewer
# changes, and commit the result.
#
# Usage: sh tools/guide-images.sh     (from any directory)
#
# It needs bin/yggdra, built as docs/development.md#build says, and a desktop (X11 or Wayland): the
# runs open a window for a few seconds. It runs nothing else from the repository, and it writes only
# the seven files below, to docs/guide/images. Other files there stay. Every other file goes to a
# temporary directory that it removes. The bytes of a frame can differ between GPUs and drivers.
set -u

root=$(cd "$(dirname "$0")/.." && pwd) || exit 1
yggdra="$root/bin/yggdra"
images="$root/docs/guide/images"

if [ ! -x "$yggdra" ]; then
	echo "guide-images.sh: $yggdra is not an executable file; build it first (docs/development.md#build)" >&2
	exit 1
fi

tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM

# script_run <snapshot> <script> <name>: runs one scripted run, with its output in $tmp/<name>.log
# and its frames in $tmp/<name>. raylib logs to standard output, so both streams are kept.
script_run() {
	if ! timeout 180 "$yggdra" view "$root/fixtures/snapshots/golden/$1" --script "$2" --out-dir "$tmp/$3" >"$tmp/$3.log" 2>&1; then
		echo "guide-images.sh: the run of the script $2 failed; the end of its log:" >&2
		tail -n 20 "$tmp/$3.log" >&2
		exit 1
	fi
}

# copy_frame <name>/<frame> <image>: copies a frame of a run to the guide, and says how big it is.
copy_frame() {
	if [ ! -s "$tmp/$1" ]; then
		echo "guide-images.sh: the run wrote no $1, or an empty one" >&2
		exit 1
	fi
	mkdir -p "$images" || exit 1
	cp "$tmp/$1" "$images/$2" || exit 1
	echo "guide-images.sh: wrote $images/$2 ($(wc -c <"$images/$2") bytes)"
}

script_run basic.jsonl tour tour
script_run calls.jsonl calls calls

copy_frame tour/60-overview-2d.png overview-2d.png
copy_frame tour/61-overview-3d.png overview-3d.png
copy_frame tour/63-subject-3d.png selected-3d.png
copy_frame tour/65-details-entry-open.png details-sites.png
copy_frame tour/66-snapshot-tab.png snapshot-tab.png
copy_frame calls/74-subject.png calls-declaration.png
copy_frame calls/79-aggregated-sites.png aggregated-sites.png
