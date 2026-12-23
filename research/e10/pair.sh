#!/bin/bash
set -eu
cd "$E10_DIR"
ffmpeg -v error -y -i before.mp4 -i after.mp4 -filter_complex "[0:v][1:v]hstack=inputs=2,setpts=2*PTS[v]" -map '[v]' -c:v libx264 -threads 2 -pix_fmt yuv420p -crf 15 -movflags +faststart transition.mp4
