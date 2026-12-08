#!/bin/bash
# Cuts the Mac takes (../../mac-capture.sh takes) into the App Store preview: 1920x1080, 30 fps, 15–30 s, a cross-
# dissolve between scenes and our own synthesized pad under it (the iPhone preview's chord, no
# third-party music). The result goes to ../mac.mp4.
#   edit.sh <folder of takes>
set -euo pipefail
T=$(cd "${1:?folder of takes}" && pwd)
cd "$(dirname "$0")"
# Each scene: its take and the seconds kept from it (the first and last moments of a take are cut).
SCENES=("1-signal 0.3 5.8" "2-library 0.3 4.8" "3-album 0.3 4.8" "4-eq 0.3 5.8" "5-processing 0.3 5.8" "6-lyrics 0.3 6.3")
X=0.5
inputs=(); fc=""; i=0; offset=0; prev="v0"; total=0
for s in "${SCENES[@]}"; do
  read -r name a b <<<"$s"
  inputs+=(-i "$T/$name.mov")
  fc+="[$i:v]trim=${a}:${b},setpts=PTS-STARTPTS,fps=30,scale=1920:1080:flags=lanczos,setsar=1,format=yuv420p[v$i];"
  len=$(python3 -I -c "print($b - $a)")
  if [ $i -gt 0 ]; then
    offset=$(python3 -I -c "print(round($total - $X, 3))")
    fc+="[$prev][v$i]xfade=transition=fade:duration=$X:offset=$offset[x$i];"
    prev="x$i"
    total=$(python3 -I -c "print(round($total + $len - $X, 3))")
  else
    total=$len
  fi
  i=$((i + 1))
done
fc="${fc%;}"
ffmpeg -loglevel error -y "${inputs[@]}" -filter_complex "$fc" -map "[$prev]" -c:v libx264 -preset slow -crf 16 -pix_fmt yuv420p -profile:v high -level:v 4.0 -x264-params ref=4 -r 30 video.mp4
D=$(ffprobe -v error -show_entries format=duration -of csv=p=0 video.mp4)
OUT=$(python3 -I -c "print(round($D - 2.5, 2))")
echo "video $D s"

# An A minor add9 chord of sines, each voice breathing slowly, the right channel a few cents off for width.
L="0.16*sin(2*PI*110*t)+0.10*sin(2*PI*164.81*t)+0.09*sin(2*PI*220*t)*(0.75+0.25*sin(2*PI*0.13*t))+0.07*sin(2*PI*261.63*t)*(0.7+0.3*sin(2*PI*0.09*t+1))+0.05*sin(2*PI*329.63*t)*(0.6+0.4*sin(2*PI*0.07*t+2))+0.04*sin(2*PI*493.88*t)*(0.5+0.5*sin(2*PI*0.11*t+3))"
R="0.16*sin(2*PI*110.3*t)+0.10*sin(2*PI*164.6*t)+0.09*sin(2*PI*220.4*t)*(0.75+0.25*sin(2*PI*0.12*t+0.5))+0.07*sin(2*PI*261.9*t)*(0.7+0.3*sin(2*PI*0.08*t))+0.05*sin(2*PI*329.3*t)*(0.6+0.4*sin(2*PI*0.06*t+1))+0.04*sin(2*PI*494.3*t)*(0.5+0.5*sin(2*PI*0.1*t+2))"
ffmpeg -loglevel error -y -f lavfi -i "aevalsrc=(${L})*0.9|(${R})*0.9:s=48000:d=${D}" \
  -af "lowpass=f=1800,aecho=0.8:0.6:180|260:0.25|0.18,afade=t=in:d=2,afade=t=out:st=${OUT}:d=2.5,loudnorm=I=-20:TP=-2" \
  -ar 48000 -c:a aac -b:a 256k pad.m4a
ffmpeg -loglevel error -y -i video.mp4 -i pad.m4a -map 0:v -map 1:a -c copy -shortest -movflags +faststart ../mac.mp4
rm -f video.mp4 pad.m4a
ffprobe -v error -show_entries stream=codec_name,width,height,r_frame_rate,sample_rate,channels:format=duration,size -of compact ../mac.mp4
