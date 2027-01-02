#!/bin/bash
# Installs the voice helper (listening and speaking, on this Mac only) into one folder that can be
# deleted to remove all of it: its own Python, its packages and its models, about 4 GB.
#
#   install.sh FOLDER
#
# Prints "STEP n/5 what it's doing" lines. Everything downloaded is a fixed version checked against
# its checksum (requirements.lock has the packages'). Run again after a failure, it picks up where it
# left off. Nothing goes in the home folder.
set -euo pipefail
lib=$(cd "$(dirname "$0")" && pwd)
dir=${1:?folder}
version=$(tr -d '[:space:]' < "$lib/VERSION")
mkdir -p "$dir/tools" "$dir/downloads" "$dir/models" "$dir/torch/hub" "$dir/nltk"
chmod 700 "$dir"
rm -f "$dir/installed"

step() { echo "STEP $1/5 $2"; }
fetch() {  # fetch URL SHA256 FILE
  if [[ -f "$3" ]] && echo "$2  $3" | /usr/bin/shasum -a 256 -c - >/dev/null 2>&1; then return; fi
  /usr/bin/curl -fsSL --retry 3 --proto '=https' "$1" -o "$3.part"
  echo "$2  $3.part" | /usr/bin/shasum -a 256 -c - >/dev/null 2>&1 || { rm -f "$3.part"; echo "A download didn't match its checksum: $1" >&2; exit 1; }
  mv "$3.part" "$3"
}

[[ "$(uname -m)" == arm64 ]] || { echo "Voice needs a Mac with Apple silicon." >&2; exit 1; }
free=$(/bin/df -k "$dir" | awk 'NR==2 {print int($4/1048576)}')
(( free >= 8 )) || { echo "Voice needs 8 GB free to install; this Mac has $free GB." >&2; exit 1; }

export UV_CACHE_DIR="$dir/downloads/uv" UV_PYTHON_INSTALL_DIR="$dir/python" UV_NO_CONFIG=1
export HF_HOME="$dir/models" NLTK_DATA="$dir/nltk" TORCH_HOME="$dir/torch" HF_HUB_DISABLE_TELEMETRY=1 DO_NOT_TRACK=1

step 1 "Getting Python"
fetch https://github.com/astral-sh/uv/releases/download/0.14.0/uv-aarch64-apple-darwin.tar.gz \
  9f29a3f22aff771cb5695eb5e3f77e359177e6d09ea0278b0aa3928ec6b63fb1 "$dir/downloads/uv.tar.gz"
/usr/bin/tar xzf "$dir/downloads/uv.tar.gz" -C "$dir/tools" --strip-components 1
uv="$dir/tools/uv"
"$uv" python install 3.12.16 --no-bin -q
[[ -x "$dir/env/bin/python" ]] || "$uv" venv -q --python 3.12.16 --managed-python "$dir/env"

step 2 "Getting the voice software (1.5 GB)"
"$uv" pip sync -q --python "$dir/env/bin/python" --require-hashes --only-binary :all: "$lib/requirements.lock"

step 3 "Getting the speech detector"
# The server would fetch whatever is newest on GitHub and run it; this is the copy it finds instead.
fetch https://github.com/snakers4/silero-vad/archive/refs/tags/v6.3.tar.gz \
  ec66074b498fecb97729d41ca6f73e9335b1d78351928cbef64d5c0973fca824 "$dir/downloads/silero.tar.gz"
rm -rf "$dir/torch/hub/snakers4_silero-vad_master"; mkdir -p "$dir/torch/hub/snakers4_silero-vad_master"
/usr/bin/tar xzf "$dir/downloads/silero.tar.gz" -C "$dir/torch/hub/snakers4_silero-vad_master" --strip-components 1
nltk=https://raw.githubusercontent.com/nltk/nltk_data/gh-pages/packages
fetch $nltk/tokenizers/punkt_tab.zip e57f64187974277726a3417ca6f181ec5403676c717672eef6a748a7b20e0106 "$dir/downloads/punkt_tab.zip"
fetch $nltk/taggers/averaged_perceptron_tagger_eng.zip 6025f530624335c67d6547d44757b357b4e79bae030a0383e9887a92c1718f0b "$dir/downloads/tagger.zip"
mkdir -p "$dir/nltk/tokenizers" "$dir/nltk/taggers"
/usr/bin/unzip -qo "$dir/downloads/punkt_tab.zip" -d "$dir/nltk/tokenizers"
/usr/bin/unzip -qo "$dir/downloads/tagger.zip" -d "$dir/nltk/taggers"

step 4 "Getting the listening and speaking models (3 GB)"
"$dir/env/bin/python" -I "$lib/helper.py" --download

step 5 "Trying it out"
"$dir/env/bin/python" -I "$lib/helper.py" --check
rm -rf "$dir/downloads"
echo "$version" > "$dir/installed"
echo "DONE"
