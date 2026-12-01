#!/bin/sh
# Run every testbench and print one PASS/FAIL line each.
# Run from the REPO ROOT:
#   sh accel/run_all.sh              # current package defaults (fast tests first)
#   sh accel/run_all.sh profiles     # also repeats the end-to-end tests at the other knob settings
# Exit status is 0 only if everything passed.
PKG=accel/pkg/accel_cfg_pkg.sv
UNIT="tb_mac_lane tb_requant tb_act_mem tb_conv1 tb_conv2 tb_pool tb_fc"
E2E="tb_handshake tb_top"
FAILS=0

run_one() {   # $1 = testbench, $2 = label
    rm -rf "build/$1"
    res=$(sh accel/run.sh "$1" 2>&1 | grep -E "PASS|FAIL|compile failed|TIMEOUT" | tail -1)
    [ -z "$res" ] && res="NO RESULT LINE (see build/$1/compile.log)"
    case "$res" in *PASS*) ;; *) FAILS=$((FAILS + 1));; esac
    printf "%-10s %-13s %s\n" "$2" "$1" "$res"
}

set_profile() {   # $1 = FILT_PAR, $2 = ACT_WORD_BYTES  (portable: no sed -i)
    sed "s/FILT_PAR       = [0-9]*;/FILT_PAR       = $1;/; s/ACT_WORD_BYTES = [0-9]*;/ACT_WORD_BYTES = $2;/" "$PKG" > "$PKG.tmp" && mv "$PKG.tmp" "$PKG"
}

if [ "$1" = "profiles" ]; then
    cp "$PKG" "$PKG.orig"
    trap 'mv -f "$PKG.orig" "$PKG" 2>/dev/null; rm -f "$PKG.tmp"' EXIT INT TERM
fi

echo "=== current package defaults ==="
grep -E "localparam int unsigned (FILT_PAR|ACT_WORD_BYTES) " "$PKG" | sed 's/^ *//' | cut -c1-70
for t in $UNIT $E2E; do run_one "$t" "default"; done

if [ "$1" = "profiles" ]; then
    for p in "1 1" "1 3" "3 3"; do
        set -- $p
        set_profile "$1" "$2"
        echo "=== FILT_PAR=$1 ACT_WORD_BYTES=$2 ==="
        for t in $UNIT $E2E; do run_one "$t" "F$1/W$2"; done
    done
    mv -f "$PKG.orig" "$PKG"; trap - EXIT INT TERM
    echo "(package restored)"
fi

echo
if [ "$FAILS" -eq 0 ]; then echo "ALL TESTBENCHES PASSED"; else echo "$FAILS TESTBENCH(ES) FAILED"; exit 1; fi
