#!/bin/bash
# QA fixture extraction. Input is the exact output of prepare_public_receipts.sh.
# Copy only reviewed rectangles from public instructions, without resampling.
# Never point this at personal receipts or a different edition of a guide.
set -euo pipefail
src="${1:?source directory required}"
dest="${2:?new output directory required}"
mkdir "$dest"
if command -v magick >/dev/null; then tool=magick; else tool=convert; fi
rows() {
    local file="$src/$1" name="${1%.*}" size="$2" geometry
    shift 2
    test "$("$tool" "$file" -format '%wx%h' info:)" = "$size"
    local -a ops=(-size "$size" xc:white)
    for geometry in "$@"; do
        ops+=('(' "$file" -crop "$geometry" +repage ')' -geometry "+${geometry#*+}" -composite)
    done
    "$tool" "${ops[@]}" -strip -depth 8 -define png:compression-filter=5 -define png:compression-level=9 -define png:exclude-chunk=all "PNG24:$dest/rows-$name.png"
}

# Only status, amount, payment rail and action labels. Keep the whitespace
# between fields so that Vision must still join separated columns correctly.
rows simulator.png 1170x2532 310x89+420+198 447x94+362+650 882x132+150+818 517x79+331+1728
rows dbs.png 1080x2400 390x104+343+395 936x167+81+728 373x78+94+1447 612x98+226+1947
rows ocbc.png 1284x2777 902x104+189+540 334x94+12+846 359x171+8+1025 653x116+313+2522
rows uob.png 375x812 198x53+78+85 160x44+112+180 42x22+80+251 145x54+32+434 97x23+33+512
rows mae.png 220x478 156x65+0+110 101x28+60+398
rows cimb.png 800x1180 250x149+249+278 494x94+118+716
rows hsbc.jpg 631x1266 254x91+186+294 534x154+46+576 298x53+162+949

rows simulator-input.png 1170x2532 254x108+446+195 815x61+184+507 854x157+170+815 398x89+163+1083
rows dbs-review.png 1080x2400 402x89+179+114 935x170+82+321 389x92+85+1031 417x94+329+2088
rows ocbc-confirm.png 1284x2777 561x117+351+145 329x77+14+612 368x171+10+769 514x106+386+2527
rows uob-review.png 1170x2532 1024x173+64+285 426x117+370+563 458x158+97+1437 610x50+58+1696
rows maybank-confirm.png 320x623 98x29+112+64 123x131+29+268 116x29+106+580
rows maybank-quote.png 320x640 96x21+114+60 136x27+45+168 107x52+103+195 231x82+43+260 106x29+110+573
rows hsbc-review.jpg 1600x900 270x32+707+108 399x53+603+255 126x34+613+323 386x37+607+377
