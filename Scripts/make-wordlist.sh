#!/bin/sh
# Builds Resources/common-words.txt, the words autocorrect corrects toward and never touches.
# Source: SCOWL 2020.12.07 (http://wordlist.aspell.net), sizes 10–50 ("common" through "medium"),
# English + American + British spellings, contractions, and a few capitalized words in lowercase.
# Usage: Scripts/make-wordlist.sh path/to/scowl-2020.12.07/final
# Sorted with LC_ALL=C: WordList binary-searches the bytes.
set -e
F=${1:?path to SCOWL final/ folder}
L="10 20 35 40 50"
{
  for v in english american british; do for n in $L; do f="$F/$v-words.$n"; [ -f "$f" ] && iconv -f ISO-8859-1 -t UTF-8 "$f" | grep -v '[A-Z]'; done; done
  for f in "$F"/english-contractions.* "$F"/english-upper.10 "$F"/english-upper.35; do iconv -f ISO-8859-1 -t UTF-8 "$f" | tr '[:upper:]' '[:lower:]'; done
  # Missing from SCOWL's common sizes but everyday here.
  printf '%s\n' journaling journaled journaler journalers
} | tr -d '\r' | grep -v '^$' | LC_ALL=C sort -u > Resources/common-words.txt
wc -l < Resources/common-words.txt
