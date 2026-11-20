#!/bin/sh

# Exercise the J format modifier: minimum interval caching, non-collision
# with #() and other intervals, keeping a running job on forced redraws,
# and restarting when the expanded command changes.

PATH=/bin:/usr/bin
TERM=screen
LC_ALL=C.UTF-8
export PATH TERM LC_ALL

. ./regress-common.inc

[ -z "$TEST_TMUX" ] && TEST_TMUX=$(readlink -f ../tmux)

OUT=$(test_tmpdir)
TMUX_TMPDIR="$OUT"
export TMUX_TMPDIR
TMUX="$TEST_TMUX -LtestA$$ -f/dev/null"
TMUX2="$TEST_TMUX -LtestB$$ -f/dev/null"

trap 'stop_servers; rm -rf "$OUT"' 0 1 15
cap() { $TMUX2 capture-pane -pt outer:0.0 -S7 -E7; }
match() { cap | grep -Eq "$1"; }

cat >"$OUT/job.sh" <<EOF
#!/bin/sh
f="$OUT/runs_\$1"
n=\$((\$(cat "\$f" 2>/dev/null || echo 0) + 1))
printf '%s\n' "\$n" >"\$f.tmp" && mv "\$f.tmp" "\$f"
if [ "\$2" = gate ]; then
	printf '%s\n' "\$\$" >"$OUT/pid_\$1_\$n.tmp"
	mv "$OUT/pid_\$1_\$n.tmp" "$OUT/pid_\$1_\$n"
	while [ ! -f "$OUT/gate_\$1_\$n" ]; do sleep 0.05; done
fi
printf '%s:%s' "\$1" "\$n"
EOF
chmod +x "$OUT/job.sh"

$TMUX new -d -s inner -x 60 -y 8 'exec sleep 100' || exit 1
$TMUX set -g status-interval 1 \; set -g @seq S0 \; \
    set -g status-format[0] "#{@seq} #{J/3:$OUT/job.sh int}" || exit 1
$TMUX2 new -d -s outer -x 60 -y 8 'exec sleep 100' || exit 1
$TMUX2 set -g status off \; \
    respawn-pane -k -t outer:0.0 "$TMUX attach -t inner" || exit 1
wait_for_clients 1 $TMUX || exit 1

# Minimum interval suppresses forced reruns until it elapses.
wait_for_text 'S0 int:1' cap || exit 1
$TMUX set -g @seq S1 \; refresh-client -S || exit 1
wait_for_text 'S1 int:1' cap || exit 1
[ "$(cat "$OUT/runs_int")" = "1" ] || exit 1
wait_for_text 'S1 int:2' cap || exit 1

# Plain #() and different J intervals do not collide in the job cache.
$TMUX set -g status-interval 0 \; \
    set -g status-format[0] "J:#{J/60:$OUT/job.sh col}" \; \
    refresh-client -S || exit 1
wait_for_text 'J:col:1' cap || exit 1
$TMUX set -g status-format[0] \
    "P:#($OUT/job.sh col) J:#{J/60:$OUT/job.sh col}" \; \
    refresh-client -S || exit 1
wait_until match 'P:col:[2-9].*J:col:1' || exit 1
$TMUX set -g status-format[0] \
    "S:#{J/1:$OUT/job.sh col} L:#{J/60:$OUT/job.sh col}" \; \
    refresh-client -S || exit 1
wait_until match 'S:col:[3-9].*L:col:1' || exit 1

# Forced redraws keep a running J job and its previous output; changing
# the expanded command kills it and starts the new one.
: >"$OUT/gate_A_1"
$TMUX set -g @tag A \; set -g @seq R0 \; \
    set -g status-format[0] "#{@seq} #{J:exec $OUT/job.sh #{@tag} gate}" \; \
    refresh-client -S || exit 1
wait_for_text 'R0 A:1' cap || exit 1
$TMUX set -g status-interval 1 || exit 1
wait_until test -f "$OUT/pid_A_2" || exit 1
$TMUX set -g status-interval 0 \; set -g @seq R1 \; refresh-client -S || exit 1
wait_for_text 'R1 A:1' cap || exit 1
kill -0 "$(cat "$OUT/pid_A_2")" 2>/dev/null || exit 1
[ "$(cat "$OUT/runs_A")" = "2" ] || exit 1
: >"$OUT/gate_A_2"
wait_for_text 'R1 A:2' cap || exit 1

$TMUX set -g @tag B \; refresh-client -S || exit 1
wait_until test -f "$OUT/pid_B_1" || exit 1
pid_b=$(cat "$OUT/pid_B_1")
: >"$OUT/gate_C_1"
$TMUX set -g @tag C \; refresh-client -S || exit 1
wait_for_exit "$pid_b" || exit 1
wait_for_text 'R1 C:1' cap || exit 1

# Chaining, nested job/cycle blocking, and bad/empty arguments.
$TMUX set -g status-format[0] \
    "#{J/10;=6:echo ABCDEFGH} #{J/10;s/foo/bar/:echo foo}" \; \
    refresh-client -S || exit 1
wait_for_text 'ABCDEF bar' cap || exit 1
$TMUX set -g status-format[0] \
    "#{J/10:echo '[#{A:Z,Y}#{J/10:touch $OUT/n}]'}" \; \
    refresh-client -S || exit 1
wait_for_text '[]' cap || exit 1
[ ! -f "$OUT/n" ] || exit 1
for f in '#{J:}' '#{J/0:echo OK}' '#{J/-5:echo OK}' '#{J/x:echo OK}'; do
	$TMUX set -g status-format[0] "$f" \; refresh-client -S || exit 1
	$TMUX has-session >/dev/null 2>&1 || exit 1
done

exit 0
