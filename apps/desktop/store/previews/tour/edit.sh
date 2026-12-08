#!/bin/bash
# Cuts the XCUITest take into the App Store preview (886x1920, 30 fps) and lays an ambient pad under it.
# The take: a Debug build installed on a 6.9" iPhone simulator, then from this folder
#   xcodegen
#   xcrun simctl io <udid> recordVideo --codec=h264 --force take.mov & rec=$!
#   xcodebuild test -project Tour.xcodeproj -scheme Tour -destination id=<udid> -derivedDataPath dd
#   kill -INT $rec; wait $rec   # (SIGINT, not a kill: the recorder finishes the file) SEGS are seconds of that take (re-pick them for a new one); the result,
# BitSpring-preview-6.9.mp4, goes to ../iphone-6.9.mp4.
set -euo pipefail
cd "$(dirname "$0")"

SEGS=("9.2 11.4" "12.0 15.5" "17.8 19.0" "21.2 26.8" "28.0 30.2" "33.2 35.6" "36.6 38.6" "39.4 44.8" "45.8 47.4" "48.2 51.4")
fc=""
labels=""
i=0
for s in "${SEGS[@]}"; do
  read -r a b <<<"$s"
  fc+="[0:v]trim=${a}:${b},setpts=PTS-STARTPTS,fps=30,scale=886:1925:flags=lanczos,crop=886:1920:0:2,setsar=1[v${i}];"
  labels+="[v${i}]"
  i=$((i + 1))
done
fc+="${labels}concat=n=${i}:v=1:a=0[v]"
ffmpeg -loglevel error -y -i take.mov -filter_complex "$fc" -map "[v]" -c:v libx264 -preset slow -crf 16 -pix_fmt yuv420p -profile:v high -level:v 4.0 -x264-params ref=4 -r 30 video.mp4
D=$(ffprobe -v error -show_entries format=duration -of csv=p=0 video.mp4)
OUT=$(python3 -I -c "print(round($D - 2.5, 2))")
echo "video $D s"

# An A minor add9 chord of sines, each voice breathing slowly, the right channel a few cents off for width.
L="0.16*sin(2*PI*110*t)+0.10*sin(2*PI*164.81*t)+0.09*sin(2*PI*220*t)*(0.75+0.25*sin(2*PI*0.13*t))+0.07*sin(2*PI*261.63*t)*(0.7+0.3*sin(2*PI*0.09*t+1))+0.05*sin(2*PI*329.63*t)*(0.6+0.4*sin(2*PI*0.07*t+2))+0.04*sin(2*PI*493.88*t)*(0.5+0.5*sin(2*PI*0.11*t+3))"
R="0.16*sin(2*PI*110.3*t)+0.10*sin(2*PI*164.6*t)+0.09*sin(2*PI*220.4*t)*(0.75+0.25*sin(2*PI*0.12*t+0.5))+0.07*sin(2*PI*261.9*t)*(0.7+0.3*sin(2*PI*0.08*t))+0.05*sin(2*PI*329.3*t)*(0.6+0.4*sin(2*PI*0.06*t+1))+0.04*sin(2*PI*494.3*t)*(0.5+0.5*sin(2*PI*0.1*t+2))"
ffmpeg -loglevel error -y -f lavfi -i "aevalsrc=(${L})*0.9|(${R})*0.9:s=48000:d=${D}" \
  -af "lowpass=f=1800,aecho=0.8:0.6:180|260:0.25|0.18,afade=t=in:d=2,afade=t=out:st=${OUT}:d=2.5,loudnorm=I=-20:TP=-2" \
  -ar 48000 -c:a aac -b:a 256k pad.m4a
ffmpeg -loglevel error -y -i video.mp4 -i pad.m4a -map 0:v -map 1:a -c copy -shortest -movflags +faststart BitSpring-preview-6.9.mp4
ffprobe -v error -show_entries stream=codec_name,width,height,r_frame_rate,sample_rate,channels:format=duration,size -of compact BitSpring-preview-6.9.mp4
