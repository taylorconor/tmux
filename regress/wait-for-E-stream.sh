#!/bin/sh

. ./regress-common.inc

PATH=/bin:/usr/bin
TERM=screen
export PATH TERM

[ -z "$TEST_TMUX" ] && TEST_TMUX=$(readlink -f ../tmux)
OUT=$(test_tmpdir)
TMUX="$TEST_TMUX -S$OUT/socket -f/dev/null"
TMUX2="$TEST_TMUX -S$OUT/outer -f/dev/null"
pids=

cleanup()
{
	for pid in $pids; do
		kill "$pid" 2>/dev/null || true
	done
	stop_server $TMUX2 || exit 1
	stop_server $TMUX || exit 1
	rm -rf "$OUT"
}
trap cleanup EXIT

fail() { echo "$*" >&2; exit 1; }
file_has() { grep -Fx -- "$2" "$1" >/dev/null 2>&1; }
file_sub() { grep -F -- "$2" "$1" >/dev/null 2>&1; }
line_count() { [ "$(grep -Fxc -- "$2" "$1" 2>/dev/null || true)" -eq "$3" ]; }
wait_ev()
{
	wait_for_output "$1" $TMUX wait-for -E -l window-renamed || fail "$2"
}

$TMUX new-session -d -s stream 'exec sleep 100' || fail "new-session failed"
$TMUX set -wg automatic-rename off || fail "set automatic-rename failed"

# Reject -s with -v, and reject -s on control and attached clients.
$TMUX wait-for -E -s -v window-renamed 2>/dev/null && fail "accepted -s -v"

mkfifo "$OUT/ctrl.in" || fail "mkfifo ctrl.in failed"
$TMUX -C <"$OUT/ctrl.in" >"$OUT/ctrl.out" 2>&1 &
cpid=$!; pids="$cpid"
exec 3>"$OUT/ctrl.in"
printf 'wait-for -E -s window-renamed\n' >&3
wait_until file_sub "$OUT/ctrl.out" "can't stream" || fail "control accepted -s"
exec 3>&-
wait_for_exit "$cpid" || fail "control did not exit"
wait "$cpid" 2>/dev/null && fail "control exited 0"
pids=

$TMUX set -g @attached_s 0 || fail "set @attached_s failed"
$TMUX bind -n F6 'wait-for -E -s window-renamed ; set -g @attached_s 1' ||
	fail "bind F6 failed"
$TMUX2 new-session -d -s outer -x80 -y24 "$TMUX attach -t stream" ||
	fail "new-session outer failed"
wait_for_clients 1 $TMUX || fail "client did not attach"
$TMUX2 send-keys -t outer F6 || fail "send-keys F6 failed"
wait_for_text "Can't stream" $TMUX2 capture-pane -p -t outer ||
	fail "attached accepted -s"
[ "$($TMUX show -gqv @attached_s)" = 0 ] || fail "attached -s continued"
wait_ev "" "attached -s registered waiter"
stop_server $TMUX2 || fail "stop_server outer failed"
wait_for_clients 0 $TMUX || fail "client still attached"

# Streaming -s default output, unattached, exited via -w.
$TMUX wait-for -E -s window-renamed >"$OUT/def" &
spid=$!; pids="$spid"
wait_ev "client-$spid" "stream waiter"
[ "$($TMUX display-message -p -t stream '#{session_attached}')" = 0 ] ||
	fail "stream attached session"
$TMUX rename-window -t stream:0 one || fail "rename one failed"
wait_until line_count "$OUT/def" window-renamed 1 || fail "missing event 1"
$TMUX rename-window -t stream:0 two || fail "rename two failed"
wait_until line_count "$OUT/def" window-renamed 2 || fail "missing event 2"
kill -0 "$spid" 2>/dev/null || fail "stream exited early"
$TMUX wait-for -E -w "client-$spid" window-renamed || fail "wake failed"
wait_for_exit "$spid" || fail "stream did not exit"
wait "$spid" || fail "stream failed"
pids=
wait_ev "" "stream waiter left"

# Streaming -s with -F filter and -o format.
$TMUX wait-for -E -s -F '#{!=:#{new_name},skip}' \
	-o '#{event}:#{new_name}' window-renamed >"$OUT/fmt" &
fpid=$!; pids="$fpid"
wait_ev "client-$fpid" "fmt waiter"
$TMUX rename-window -t stream:0 skip || fail "rename skip failed"
$TMUX rename-window -t stream:0 alpha || fail "rename alpha failed"
wait_until file_has "$OUT/fmt" "window-renamed:alpha" || fail "missing alpha"
$TMUX rename-window -t stream:0 beta || fail "rename beta failed"
wait_until file_has "$OUT/fmt" "window-renamed:beta" || fail "missing beta"
$TMUX wait-for -E -w "client-$fpid" window-renamed || fail "wake fmt failed"
wait_for_exit "$fpid" || fail "fmt stream did not exit"
wait "$fpid" || fail "fmt stream failed"
pids=
file_sub "$OUT/fmt" skip && fail "filter -F did not skip event"

# One-shot -o format.
$TMUX wait-for -E -o '#{event}:#{new_name}' window-renamed >"$OUT/one" &
opid=$!; pids="$opid"
wait_ev "client-$opid" "one-shot waiter"
$TMUX rename-window -t stream:0 gamma || fail "rename gamma failed"
wait_for_exit "$opid" || fail "one-shot did not exit"
wait "$opid" || fail "one-shot failed"
pids=
[ "$(cat "$OUT/one")" = "window-renamed:gamma" ] ||
	fail "unexpected one-shot output: $(cat "$OUT/one")"

exit 0
