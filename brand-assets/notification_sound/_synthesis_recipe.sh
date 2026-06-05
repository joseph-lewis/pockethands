#!/bin/bash
# GoCode notification sound — "rising bubble" — synthesis recipe.
#
# Regenerates the canonical gocode_notify.{wav,mp3,ogg,caf} from scratch
# using sox + ffmpeg + afconvert (all available via Homebrew on macOS).
# Run from this directory:  ./_synthesis_recipe.sh
#
# Character: a deep "blop blop blop" that continuously rises in pitch
# (180 -> 620 Hz across three tremolo-modulated "glugs") like a single
# air bubble ascending to the surface of a fish tank. ~0.52s, mono,
# 48 kHz, low-passed at 2.2 kHz so it stays warm and never shrill.
#
# This file is the source of truth — if the binaries are ever lost,
# re-run this to reproduce them bit-for-similar.
set -e
SR=48000

# Three rising "glugs". Each picks up roughly where the last ended so the
# overall gesture is one continuous ascent. `tremolo` gives the watery
# bubble wobble; `fade` gives the percussive blop envelope.
sox -n -r $SR -c 1 m_1.wav synth 0.118 sine 180:250 tremolo 56 38 fade t 0.005 0.118 0.092 gain -3
sox -n -r $SR -c 1 m_2.wav synth 0.118 sine 250:380 tremolo 56 38 fade t 0.005 0.118 0.092 gain -2
sox -n -r $SR -c 1 m_3.wav synth 0.137 sine 380:620 tremolo 51 34 fade t 0.005 0.137 0.103 gain -1

# Calm gaps between glugs.
sox -n -r $SR -c 1 mgap.wav trim 0 0.075
sox m_1.wav mgap.wav m_2.wav mgap.wav m_3.wav m_raw.wav

# Watery body (reverb) + low-pass to keep it deep, then normalize.
sox m_raw.wav gocode_notify.wav reverb 27 55 73 lowpass 2200 norm -1.5

# Derived delivery formats:
ffmpeg -y -loglevel error -i gocode_notify.wav -codec:a libmp3lame -qscale:a 4 gocode_notify.mp3
sox gocode_notify.wav -C 5 gocode_notify.ogg              # Android res/raw
afconvert gocode_notify.wav gocode_notify.caf -d ima4 -f caff  # iOS bundle (IMA4 ADPCM)

# Cleanup intermediates.
rm -f m_1.wav m_2.wav m_3.wav mgap.wav m_raw.wav
echo "Done: gocode_notify.{wav,mp3,ogg,caf}"
