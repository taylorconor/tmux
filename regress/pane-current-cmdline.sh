#!/bin/sh

case "$(uname -s)" in
Linux|OpenBSD|CYGWIN*) ;;
*) exit 101 ;;
esac

. ./regress-common.inc

PATH=/bin:/usr/bin
TERM=screen
export PATH TERM

[ -z "$TEST_TMUX" ] && TEST_TMUX=$(readlink -f ../tmux)
OUT=$(test_tmpdir)
TMUX_TMPDIR="$OUT"
export TMUX_TMPDIR
TMUX="$TEST_TMUX -LtestA$$ -f/dev/null"

cleanup()
{
	stop_server $TMUX || exit 1
	rm -rf "$OUT"
}
trap cleanup EXIT

fail()
{
	echo "$*" >&2
	exit 1
}

$TMUX new-session -d -s fg 'exec sleep 60' || fail "new-session fg failed"
wait_for_text "sleep 60" \
	$TMUX display-message -p -t fg:0.0 '#{pane_current_cmdline}' ||
	fail "pane_current_cmdline did not show sleep 60"

pane2=$($TMUX new-window -d -t fg -P -F '#{pane_id}' \
	'ENV=/dev/null PS1="$ " exec /bin/sh -i') ||
	fail "new-window interactive sh failed"
wait_for_text "/bin/sh -i" \
	$TMUX display-message -p -t "$pane2" '#{pane_current_cmdline}' ||
	fail "interactive shell cmdline did not appear"

$TMUX send-keys -t "$pane2" '/bin/sh -c "read x" fgtest arg1 arg2' Enter ||
	fail "send-keys foreground child failed"
wait_for_text "read x fgtest arg1 arg2" \
	$TMUX display-message -p -t "$pane2" '#{pane_current_cmdline}' ||
	fail "pane_current_cmdline missing multi-arg child cmdline"

$TMUX send-keys -t "$pane2" C-c || fail "send-keys C-c failed"
wait_for_text "/bin/sh -i" \
	$TMUX display-message -p -t "$pane2" '#{pane_current_cmdline}' ||
	fail "pane_current_cmdline did not return to shell after C-c"

$TMUX set-option -g remain-on-exit on || fail "set remain-on-exit failed"
pane3=$($TMUX new-window -d -t fg: -P -F '#{pane_id}' 'true') ||
	fail "new-window remain-on-exit failed"
wait_for_output 1 $TMUX display-message -p -t "$pane3" '#{pane_dead}' ||
	fail "pane did not become dead"
dead_cmd=$($TMUX display-message -p -t "$pane3" '#{pane_current_cmdline}') ||
	fail "display dead pane_current_cmdline failed"
[ -z "$dead_cmd" ] ||
	fail "expected empty dead pane_current_cmdline, got '$dead_cmd'"

exit 0
