#!/bin/sh
# SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
# SPDX-License-Identifier: Apache-2.0
#
# Records the README clips and encodes them as small GIFs in docs/images/.
# Usage: tools/make_gifs.sh [clip ...]   (default: all)
# ENCODE_ONLY=1 encodes the frames of the last recording again.
# Needs ffmpeg. Godot path from $GODOT or the usual app location.
set -e
cd "$(dirname "$0")/.."
G="${GODOT:-/Users/raum/Downloads/Godot.app/Contents/MacOS/Godot}"
CLIPS="${*:-wade shove carry fall styles flow cascade}"
for c in $CLIPS; do
	[ -n "$ENCODE_ONLY" ] || "$G" --path . res://tools/record_clips.tscn --resolution 640x360 --fixed-fps 30 -- clip="$c" 2>&1 | grep "^clip " || true
	# 12 fps, 400 px wide, one shared palette of the whole picture (stats_mode=diff
	# spends it on the moving water alone and turns the red player brown), ordered
	# dither (compresses far better than error diffusion), only changed rectangles
	ffmpeg -loglevel error -y -framerate 30 -i "tools/clips/$c/f%04d.png" \
		-vf "fps=12,scale=400:-1:flags=lanczos,split[a][b];[a]palettegen=max_colors=128:stats_mode=full[p];[b][p]paletteuse=dither=bayer:bayer_scale=4:diff_mode=rectangle" \
		"docs/images/clip_$c.gif"
	ls -l "docs/images/clip_$c.gif" | awk '{printf "%s %d KB\n", $9, $5/1024}'
done
