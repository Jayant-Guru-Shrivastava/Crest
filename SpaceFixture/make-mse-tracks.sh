#!/bin/bash
set -euo pipefail
output="$1"
ffmpeg -nostdin -loglevel error -f lavfi -i 'testsrc2=size=480x270:rate=12' -t 75 -an -c:v libx264 -profile:v baseline -level:v 3.0 -crf 30 -pix_fmt yuv420p -g 12 -movflags +empty_moov+frag_keyframe+default_base_moof "$output/video-fragments.mp4"
ffmpeg -nostdin -loglevel error -f lavfi -i 'sine=frequency=440:sample_rate=48000' -t 75 -vn -c:a aac -b:a 64k -movflags +empty_moov+default_base_moof -frag_duration 1000000 "$output/audio-fragments.mp4"
ffprobe -v error -show_entries stream=codec_name,profile,level -of compact=p=0 "$output/video-fragments.mp4"
ffprobe -v error -show_entries stream=codec_name,profile -of compact=p=0 "$output/audio-fragments.mp4"
