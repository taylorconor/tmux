#!/bin/sh

# Exercise the J format modifier: per-job intervals, interval 0, keeping a
# running job across forced redraws, and shared jobs across clients.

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

cleanup()
{
	stop_server $TMUX2
	stop_server $TMUX
	rm -rf "$OUT"
}
trap cleanup 0 1 15

fail()
{
	echo "$*" >&2
	exit 1
}

file_equals()
{
	[ -f "$1" ] && [ "$(cat "$1")" = "$2" ]
}

cat >"$OUT/count.sh" <<EOF
#!/bin/sh
n=\$((\$(cat "$OUT/count_runs" 2>/dev/null || echo 0) + 1))
printf '%s\n' "\$n" >"$OUT/count_runs"
printf 'CNT:%s\n' "\$n"
EOF
chmod +x "$OUT/count.sh"

cat >"$OUT/once.sh" <<EOF
#!/bin/sh
n=\$((\$(cat "$OUT/once_runs" 2>/dev/null || echo 0) + 1))
printf '%s\n' "\$n" >"$OUT/once_runs"
printf 'ONCE:%s:%s\n' "\$1" "\$n"
EOF
chmod +x "$OUT/once.sh"

cat >"$OUT/slow.sh" <<EOF
#!/bin/sh
n=\$((\$(cat "$OUT/slow_starts" 2>/dev/null || echo 0) + 1))
printf '%s\n' "\$n" >"$OUT/slow_starts"
if [ "\$n" -gt 1 ]; then
	while [ ! -f "$OUT/slow_gate" ]; do
		sleep 0.05
	done
fi
d=\$((\$(cat "$OUT/slow_done" 2>/dev/null || echo 0) + 1))
printf '%s\n' "\$d" >"$OUT/slow_done"
printf 'SLOW:%s\n' "\$n"
EOF
chmod +x "$OUT/slow.sh"

cat >"$OUT/shared.sh" <<EOF
#!/bin/sh
n=\$((\$(cat "$OUT/shared_runs" 2>/dev/null || echo 0) + 1))
printf '%s\n' "\$n" >"$OUT/shared_runs"
printf 'SH:%s\n' "\$n"
EOF
chmod +x "$OUT/shared.sh"

cat >"$OUT/shared_slow.sh" <<EOF
#!/bin/sh
n=\$((\$(cat "$OUT/shslow_starts" 2>/dev/null || echo 0) + 1))
printf '%s\n' "\$n" >"$OUT/shslow_starts"
if [ "\$n" -gt 1 ]; then
	while [ ! -f "$OUT/shslow_gate" ]; do
		sleep 0.05
	done
fi
printf 'SHSLOW:%s\n' "\$n"
EOF
chmod +x "$OUT/shared_slow.sh"

$TMUX new-session -d -s inner -x 80 -y 8 'exec sleep 100' || exit 1
$TMUX set -g status-interval 1 || exit 1
$TMUX set -g status-format[0] "#{J/3:$OUT/count.sh}" || exit 1

$TMUX2 new-session -d -s outer -x 80 -y 8 'sleep 100' || exit 1
$TMUX2 set -g status off || exit 1
$TMUX2 respawn-pane -k -t outer:0.0 "$TMUX attach -t inner" || exit 1
wait_for_clients 1 $TMUX || fail "client 1 did not attach"
C1=$($TMUX list-clients -F '#{client_name}') || exit 1

# Minimum interval suppresses reruns across redraws until it elapses.
wait_for_text 'CNT:1' $TMUX2 capture-pane -pt outer:0.0 -S7 -E7 ||
    fail "interval job did not produce initial output"
$TMUX refresh-client -S -t "$C1" || exit 1
sleep 1
$TMUX refresh-client -S -t "$C1" || exit 1
[ "$(cat "$OUT/count_runs")" = "1" ] ||
    fail "interval job ran early: runs=$(cat "$OUT/count_runs")"
wait_for_text 'CNT:2' $TMUX2 capture-pane -pt outer:0.0 -S7 -E7 ||
    fail "interval job did not refresh after interval passed"

# Interval 0 runs once until the expanded command changes.
$TMUX set -g @tag A || exit 1
$TMUX set -g status-format[0] "#{J/0:$OUT/once.sh #{@tag}}" || exit 1
wait_for_text 'ONCE:A:1' $TMUX2 capture-pane -pt outer:0.0 -S7 -E7 ||
    fail "interval 0 job did not run"
sleep 1
$TMUX refresh-client -S -t "$C1" || exit 1
sleep 1
[ "$(cat "$OUT/once_runs")" = "1" ] ||
    fail "interval 0 job reran without command change"
$TMUX set -g @tag B || exit 1
$TMUX refresh-client -S -t "$C1" || exit 1
wait_for_text 'ONCE:B:2' $TMUX2 capture-pane -pt outer:0.0 -S7 -E7 ||
    fail "interval 0 job did not rerun when command changed"

# Forced redraws keep previous output without stopping a running job.
$TMUX set -g status-format[0] "#{J:$OUT/slow.sh}" || exit 1
wait_for_text 'SLOW:1' $TMUX2 capture-pane -pt outer:0.0 -S7 -E7 ||
    fail "slow job did not finish first run"
wait_until file_equals "$OUT/slow_starts" 2 ||
    fail "second run did not start"
$TMUX refresh-client -S -t "$C1" || exit 1
$TMUX refresh-client -S -t "$C1" || exit 1
sleep 0.2
[ "$(cat "$OUT/slow_starts")" = "2" ] ||
    fail "forced redraw restarted running job: starts=$(cat "$OUT/slow_starts")"
line=$($TMUX2 capture-pane -pt outer:0.0 -S7 -E7) || exit 1
printf '%s\n' "$line" | grep -Fq 'SLOW:1' ||
    fail "previous output not shown while running: '$line'"
: >"$OUT/slow_gate"
wait_for_text 'SLOW:2' $TMUX2 capture-pane -pt outer:0.0 -S7 -E7 ||
    fail "status did not update after slow job finished"
[ "$(cat "$OUT/slow_done")" = "2" ] ||
    fail "expected 2 completed runs, got $(cat "$OUT/slow_done")"

# Shared jobs run once across clients, pane borders and display-message.
$TMUX set -g status-interval 0 || exit 1
$TMUX set -g status-format[0] "#{J/30/s:$OUT/shared.sh}" || exit 1
$TMUX split-window -h -t inner:0 'exec sleep 100' || exit 1
$TMUX set -g pane-border-status top || exit 1
$TMUX set -g pane-border-format "#{J/30/s:$OUT/shared.sh}" || exit 1
$TMUX refresh-client -S -t "$C1" || exit 1
wait_for_text 'SH:1' $TMUX2 capture-pane -pt outer:0.0 -S7 -E7 ||
    fail "client 1 did not render shared job"
wait_for_text 'SH:1' $TMUX2 capture-pane -pt outer:0.0 -S0 -E0 ||
    fail "pane border did not render shared job"

$TMUX2 new-window -t outer -n c2 "$TMUX attach -t inner" || exit 1
wait_for_clients 2 $TMUX || fail "client 2 did not attach"
wait_for_text 'SH:1' $TMUX2 capture-pane -pt outer:c2.0 -S7 -E7 ||
    fail "client 2 did not render shared job"
[ "$(cat "$OUT/shared_runs")" = "1" ] ||
    fail "shared job ran more than once: runs=$(cat "$OUT/shared_runs")"

out=$($TMUX display-message -p "#{J/30/s:$OUT/shared.sh}") || exit 1
[ "$out" = "SH:1" ] || fail "display-message missed shared job: '$out'"
[ "$(cat "$OUT/shared_runs")" = "1" ] ||
    fail "display-message reran shared job: runs=$(cat "$OUT/shared_runs")"
$TMUX display-message -p "#{J/30:echo DETACHED}" >/dev/null || exit 1
$TMUX set -g pane-border-status off || exit 1

# Detaching one client while a shared job runs still updates the other.
$TMUX set -g status-interval 1 || exit 1
$TMUX set -g status-format[0] "#{J/1/s:$OUT/shared_slow.sh}" || exit 1
wait_for_text 'SHSLOW:1' $TMUX2 capture-pane -pt outer:0.0 -S7 -E7 ||
    fail "shared run 1 not shown on client 1"
wait_for_text 'SHSLOW:1' $TMUX2 capture-pane -pt outer:c2.0 -S7 -E7 ||
    fail "shared run 1 not shown on client 2"
wait_until file_equals "$OUT/shslow_starts" 2 ||
    fail "shared run 2 did not start"
$TMUX detach-client -t "$C1" || exit 1
wait_for_clients 1 $TMUX || fail "client 1 did not detach"
: >"$OUT/shslow_gate"
wait_for_text 'SHSLOW:2' $TMUX2 capture-pane -pt outer:c2.0 -S7 -E7 ||
    fail "client 2 did not update after client 1 detached"

# Plain #(), modifier chaining, escaping and nested job/cycle blocking.
$TMUX set -g status-format[0] "#(echo PLAIN_OK)" || exit 1
wait_for_text 'PLAIN_OK' $TMUX2 capture-pane -pt outer:c2.0 -S7 -E7 ||
    fail "plain #() did not work"

$TMUX set -g status-format[0] \
    "#{J/10/s;=6:echo ABCDEFGH} #{J/10/s;s/foo/bar/:echo foo}" || exit 1
wait_for_text 'ABCDEF bar' $TMUX2 capture-pane -pt outer:c2.0 -S7 -E7 ||
    fail "modifier chaining failed"

$TMUX set -g status-format[0] \
    "#{J/10:echo A:B:C} #{J/10:v=ESC; echo \"\${v#}\"}" || exit 1
wait_for_text 'A:B:C ESC' $TMUX2 capture-pane -pt outer:c2.0 -S7 -E7 ||
    fail "colon or brace escaping failed"

$TMUX set -g status-format[0] "#{J/10:echo '[#{A:ZZZZ,YYYY}]'}" || exit 1
wait_for_text '[]' $TMUX2 capture-pane -pt outer:c2.0 -S7 -E7 ||
    fail "A modifier inside J command was not blocked"
line=$($TMUX2 capture-pane -pt outer:c2.0 -S7 -E7) || exit 1
case "$line" in
*ZZZZ*|*YYYY*) fail "A modifier expanded inside J command: '$line'" ;;
esac

$TMUX set -g status-format[0] \
    "#{J/10:echo '#{J/10:touch $OUT/nested}SAFE'}" || exit 1
wait_for_text 'SAFE' $TMUX2 capture-pane -pt outer:c2.0 -S7 -E7 ||
    fail "nested job in command did not render"
[ ! -f "$OUT/nested" ] || fail "nested J ran inside command"

$TMUX set -g status-format[0] \
    "#{J/10:echo '##{J/10:touch $OUT/nested2}OUTSAFE'}" || exit 1
wait_for_text 'OUTSAFE' $TMUX2 capture-pane -pt outer:c2.0 -S7 -E7 ||
    fail "nested job in output did not render"
[ ! -f "$OUT/nested2" ] || fail "nested J ran inside output"

# Bad or empty arguments must not upset the server.
for f in '#{J:}' '#{J/x:echo OK}' '#{J/-5:echo OK}' \
    '#{J/999999999999999999:echo OK}' '#{J/s/10:echo OK}'; do
	$TMUX set -g status-format[0] "$f" || fail "setting $f failed"
	$TMUX has-session >/dev/null 2>&1 || fail "server lost with $f"
done

# Stop the server while a shared job is still running.
$TMUX set -g status-format[0] "#{J/30/s:sleep 30}" || exit 1
$TMUX refresh-client -S || exit 1
sleep 0.1
$TMUX has-session >/dev/null 2>&1 ||
    fail "server lost with running shared job"

exit 0
