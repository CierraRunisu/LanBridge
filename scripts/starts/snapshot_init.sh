#!/bin/sh
CRASHDIR="@CRASHDIR@"
LOG="$CRASHDIR/logs/boot.log"
n=0
while [ ! -f "$CRASHDIR/configs/lanbridge.conf" ] && [ "$n" -lt 60 ];do sleep 2;n=$((n+1));done
[ -f "$CRASHDIR/configs/lanbridge.conf" ] || exit 0
/bin/sh "$CRASHDIR/lanbridge.sh" web on >>"$LOG" 2>&1
/bin/sh "$CRASHDIR/scripts/starts/general_init.sh" >>"$LOG" 2>&1
