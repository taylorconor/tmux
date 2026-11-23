#!/bin/sh

. ./regress-common.inc

PATH=/bin:/usr/bin
TERM=screen
LC_ALL=C.UTF-8
LANG=C.UTF-8
export PATH TERM LC_ALL LANG

[ -z "$TEST_TMUX" ] && TEST_TMUX=$(readlink -f ../tmux)
OUT=$(test_tmpdir)
TMUX_TMPDIR="$OUT"
export TMUX_TMPDIR
TMUX="$TEST_TMUX -LtestA$$ -f/dev/null"

case "$(uname -s)" in
Linux|OpenBSD|CYGWIN*) has_cmdline=1 ;;
*) has_cmdline=0 ;;
esac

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

pane_cmdline_has()
{
	pane=$1
	want=$2
	got=$($TMUX display-message -p -t "$pane" '#{pane_current_cmdline}') ||
		return 1
	case "$got" in
	*"$want"*) return 0 ;;
	*) return 1 ;;
	esac
}

pane_fg_differs()
{
	pane=$1
	shell_pid=$2
	fg_pid=$($TMUX display-message -p -t "$pane" '#{pane_current_pid}') ||
		return 1
	[ -n "$fg_pid" ] && [ "$fg_pid" != "$shell_pid" ]
}

pane_is_dead()
{
	dead=$($TMUX display-message -p -t "$1" '#{pane_dead}') || return 1
	[ "$dead" = 1 ]
}

$TMUX new-session -d -s fg 'exec sleep 60' || fail "new-session fg failed"
if [ "$has_cmdline" -eq 1 ]; then
	wait_until pane_cmdline_has fg:0.0 "sleep 60" ||
		fail "pane_current_cmdline did not show sleep 60"
fi

pane_pid=$($TMUX display-message -p -t fg:0.0 '#{pane_pid}') ||
	fail "get pane_pid failed"
wait_for_output "$pane_pid" \
	$TMUX display-message -p -t fg:0.0 '#{pane_current_pid}' ||
	fail "expected pane_current_pid=$pane_pid"

pane2=$($TMUX new-window -d -t fg -P -F '#{pane_id}' \
	'ENV=/dev/null PS1="$ " exec /bin/sh -i') ||
	fail "new-window interactive sh failed"
shell_pid=$($TMUX display-message -p -t "$pane2" '#{pane_pid}') ||
	fail "get shell_pid failed"
wait_for_output "$shell_pid" \
	$TMUX display-message -p -t "$pane2" '#{pane_current_pid}' ||
	fail "interactive shell did not become foreground process"

$TMUX send-keys -t "$pane2" '/bin/sh -c "read x" fgtest arg1 arg2' Enter ||
	fail "send-keys foreground child failed"
wait_until pane_fg_differs "$pane2" "$shell_pid" ||
	fail "pane_current_pid did not switch to foreground child"
if [ "$has_cmdline" -eq 1 ]; then
	wait_until pane_cmdline_has "$pane2" "read x fgtest arg1 arg2" ||
		fail "pane_current_cmdline missing multi-arg child cmdline"
fi

child_pid=$($TMUX display-message -p -t "$pane2" '#{pane_current_pid}') ||
	fail "get child_pid failed"
[ "$child_pid" != "$shell_pid" ] ||
	fail "expected child_pid != shell_pid ($shell_pid)"

lp_line=$($TMUX list-panes -t "$pane2" \
	-F '#{pane_current_pid}:#{pane_current_cmdline}') ||
	fail "list-panes format failed"
if [ "$has_cmdline" -eq 1 ]; then
	case "$lp_line" in
	"$child_pid:"*"read x fgtest arg1 arg2"*) ;;
	*) fail "unexpected list-panes output: $lp_line" ;;
	esac
else
	[ "$lp_line" = "$child_pid:" ] ||
		fail "unexpected list-panes output: $lp_line"
fi

$TMUX send-keys -t "$pane2" C-c || fail "send-keys C-c failed"
wait_for_output "$shell_pid" \
	$TMUX display-message -p -t "$pane2" '#{pane_current_pid}' ||
	fail "pane_current_pid did not return to shell_pid after C-c"

$TMUX set-option -g remain-on-exit on || fail "set remain-on-exit failed"
pane3=$($TMUX new-window -d -t fg: -P -F '#{pane_id}' 'true') ||
	fail "new-window remain-on-exit failed"
wait_until pane_is_dead "$pane3" || fail "pane did not become dead"
dead_pid=$($TMUX display-message -p -t "$pane3" '#{pane_current_pid}') ||
	fail "display dead pane_current_pid failed"
dead_cmd=$($TMUX display-message -p -t "$pane3" '#{pane_current_cmdline}') ||
	fail "display dead pane_current_cmdline failed"
[ -z "$dead_pid" ] || fail "expected empty dead pane_current_pid, got '$dead_pid'"
[ -z "$dead_cmd" ] ||
	fail "expected empty dead pane_current_cmdline, got '$dead_cmd'"

if [ "$has_cmdline" -eq 1 ]; then
	$TMUX set-option -g remain-on-exit off ||
		fail "unset remain-on-exit failed"
	pane4=$($TMUX new-window -d -t fg: -P -F '#{pane_id}' \
		'exec /bin/sh -c "read x" nltest "line1
line2" "#(id)"') || fail "new-window sanitize test failed"
	wait_until pane_cmdline_has "$pane4" "nltest" ||
		fail "pane_current_cmdline did not show nltest"
	san_file="$OUT/sanitized.out"
	$TMUX display-message -p -t "$pane4" '#{pane_current_cmdline}' \
		>"$san_file" || fail "display sanitized pane_current_cmdline failed"
	[ "$(wc -l <"$san_file" | tr -d ' ')" -eq 1 ] ||
		fail "pane_current_cmdline split across multiple lines: $(cat "$san_file")"
	san_val=$(cat "$san_file")
	case "$san_val" in
	*'line1\nline2'*'_(id)'*) ;;
	*) fail "unexpected sanitized pane_current_cmdline: $san_val" ;;
	esac
fi

exit 0
