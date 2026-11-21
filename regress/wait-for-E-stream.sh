#!/bin/sh

. ./regress-common.inc

PATH=/bin:/usr/bin
TERM=screen
LC_ALL=C.UTF-8
LANG=C.UTF-8
export TERM LC_ALL LANG

[ -z "$TEST_TMUX" ] && TEST_TMUX=$(readlink -f ../tmux)
OUT=$(test_tmpdir)
TMUX="$TEST_TMUX -S$OUT/socket -f/dev/null"
pids=

cleanup()
{
	for pid in $pids; do
		kill "$pid" 2>/dev/null || true
	done
	stop_server $TMUX || exit 1
	rm -rf "$OUT"
}
trap cleanup EXIT

fail()
{
	echo "$*" >&2
	exit 1
}

wait_list_nonempty()
{
	i=0
	while [ $i -lt 100 ]; do
		value=$($TMUX wait-for -E -l "$1" 2>/dev/null || true)
		if [ -n "$value" ]; then
			printf '%s\n' "$value" | sed -n '1p'
			return
		fi
		i=$((i + 1))
		sleep 0.05
	done
	fail "wait-for -E -l $1 found no waiters"
}

wait_list_eq()
{
	expected=$1
	shift
	i=0
	while [ $i -lt 100 ]; do
		value=$($TMUX wait-for -E -l "$@" 2>/dev/null) ||
			fail "list waiters failed"
		[ "$value" = "$expected" ] && return
		i=$((i + 1))
		sleep 0.05
	done
	fail "expected waiters '$expected', got '$value'"
}

wait_free()
{
	client_pid=$1
	i=0
	while [ $i -lt 100 ]; do
		awk -v pid="$client_pid" '
		    $4 == "IDENTIFY_CLIENTPID" && $5 == pid { address = $3 }
		    address != "" && $2 == "free" && $3 == "client" &&
		    $4 == address && $5 == "(0" { freed = 1 }
		    END { exit !freed }
		' "$OUT"/tmux-server-*.log && return
		i=$((i + 1))
		sleep 0.05
	done
	fail "client $client_pid was not freed"
}

file_has_line()
{
	grep -Fx -- "$2" "$1" >/dev/null 2>&1
}

cd "$OUT" || exit 1
$TMUX -vv new-session -d -s stream || fail "new-session stream failed"
$TMUX new-session -d -s other || fail "new-session other failed"

if $TMUX wait-for -E 'nonexistent-*' 2>/dev/null; then
	fail "wait-for -E accepted invalid pattern"
fi
if $TMUX wait-for -E window-renamed foobar 2>/dev/null; then
	fail "wait-for -E accepted invalid second event"
fi
if $TMUX wait-for chan1 chan2 2>/dev/null; then
	fail "wait-for channel mode accepted multiple arguments"
fi
if $TMUX wait-for -E -l window-renamed pane-exited 2>/dev/null; then
	fail "wait-for -E -l accepted multiple arguments"
fi
if $TMUX wait-for -E -w client-1 window-renamed pane-exited 2>/dev/null; then
	fail "wait-for -E -w accepted multiple arguments"
fi

out_default="$OUT/default.out"
$TMUX wait-for -E -s 'window-*' >"$out_default" &
spid=$!
pids="$spid"
client=$(wait_list_nonempty 'window-*')
wait_list_eq "$client" window-renamed

attached=$($TMUX display-message -p -t stream '#{session_attached}') ||
	fail "display-message session_attached failed"
[ "$attached" = 0 ] || fail "session_attached was $attached, expected 0"

$TMUX rename-window -t stream:0 first || fail "rename-window first failed"
wait_until file_has_line "$out_default" "window-renamed" ||
	fail "missing window-renamed event"

$TMUX new-window -d -t stream -n second || fail "new-window second failed"
wait_until file_has_line "$out_default" "window-created" ||
	fail "missing window-created event"

kill -0 "$spid" 2>/dev/null || fail "wait-for -E -s exited early"
$TMUX wait-for -E -w "$client" window-renamed || fail "wake waiter failed"
wait "$spid" || fail "wait-for -E -s returned non-zero after wake"
pids=
wait_list_eq "" 'window-*'
wait_free "$spid"

out_fmt="$OUT/fmt.out"
$TMUX wait-for -E -s -F '#{==:#{session_name},stream}' \
	-o '#{event}:#{window_name}:#{session_name}' \
	window-renamed 'window-*' pane-created >"$out_fmt" &
fpid=$!
pids="$fpid"
fclient=$(wait_list_nonempty pane-created)

$TMUX rename-window -t other:0 ignored || fail "rename-window other failed"
$TMUX rename-window -t stream:0 alpha || fail "rename-window alpha failed"
wait_until file_has_line "$out_fmt" "window-renamed:alpha:stream" ||
	fail "missing alpha event"

$TMUX rename-window -t stream:0 beta || fail "rename-window beta failed"
wait_until file_has_line "$out_fmt" "window-renamed:beta:stream" ||
	fail "missing beta event"

$TMUX split-window -d -t stream:0 'sleep 30' || fail "split-window failed"
wait_until file_has_line "$out_fmt" "pane-created:beta:stream" ||
	fail "missing pane-created event"

$TMUX wait-for -E -w "$fclient" pane-created || fail "wake fmt waiter failed"
wait "$fpid" || fail "fmt waiter returned non-zero"
pids=
wait_free "$fpid"

count=$(grep -c '^window-renamed:alpha:stream$' "$out_fmt")
[ "$count" -eq 1 ] || fail "expected 1 alpha event, got $count"
if grep 'ignored' "$out_fmt" >/dev/null 2>&1; then
	fail "filter -F did not exclude other session"
fi

out_once="$OUT/once.out"
$TMUX wait-for -E -o '#{event}:#{window_name}' window-renamed >"$out_once" &
opid=$!
pids="$opid"
wait_list_nonempty window-renamed >/dev/null
$TMUX rename-window -t stream:0 gamma || fail "rename-window gamma failed"
wait "$opid" || fail "one-shot -o waiter failed"
pids=
[ "$(cat "$out_once")" = "window-renamed:gamma" ] ||
	fail "unexpected one-shot -o output: $(cat "$out_once")"

out_user="$OUT/user.out"
$TMUX wait-for -E -s -o '#{event}' '@custom-*' >"$out_user" &
upid=$!
pids="$upid"
uclient=$(wait_list_nonempty '@custom-*')
$TMUX set-hook -E @custom-one || fail "set-hook -E @custom-one failed"
$TMUX set-hook -E @custom-two || fail "set-hook -E @custom-two failed"
wait_until file_has_line "$out_user" "@custom-two" ||
	fail "missing @custom-two event"
$TMUX wait-for -E -w "$uclient" '@custom-*' || fail "wake user waiter failed"
wait "$upid" || fail "user waiter failed"
pids=
wait_free "$upid"
grep -Fx '@custom-one' "$out_user" >/dev/null || fail "missing @custom-one"

for sig in INT TERM KILL; do
	$TMUX wait-for -E -s -o '#{event}' window-renamed >/dev/null &
	dpid=$!
	pids="$dpid"
	wait_list_eq "client-$dpid" window-renamed
	kill -"$sig" "$dpid" || fail "kill -$sig failed"
	wait "$dpid" 2>/dev/null || true
	pids=
	wait_list_eq "" window-renamed
	wait_free "$dpid"
	$TMUX rename-window -t stream:0 "after-$sig" ||
		fail "rename-window after $sig failed"
done

# Closing the read end of the fifo triggers EPIPE on the next event.
out_pipe="$OUT/pipe.out"
mkfifo "$OUT/fifo" || fail "mkfifo failed"
$TMUX wait-for -E -s -o '#{event}:#{window_name}' window-renamed >"$OUT/fifo" &
ppid=$!
pids="$ppid"
head -n 1 <"$OUT/fifo" >"$out_pipe" &
hpid=$!
pids="$ppid $hpid"
wait_list_eq "client-$ppid" window-renamed

$TMUX rename-window -t stream:0 pipe1 || fail "rename-window pipe1 failed"
wait "$hpid" || fail "head -n 1 failed"
pids="$ppid"
[ "$(cat "$out_pipe")" = "window-renamed:pipe1" ] ||
	fail "unexpected pipe output: $(cat "$out_pipe")"

$TMUX rename-window -t stream:0 pipe2 || fail "rename-window pipe2 failed"
wait_for_exit "$ppid" || fail "streaming client did not exit on EPIPE"
wait "$ppid" 2>/dev/null || true
pids=
wait_list_eq "" window-renamed
wait_free "$ppid"

$TMUX display-message -p '#{pid}' >/dev/null || fail "server exited"

$TMUX wait-for -E -s -o '#{event}' '*' >/dev/null &
kpid=$!
pids="$kpid"
wait_list_eq "client-$kpid" '*'
stop_server $TMUX || fail "stop_server with active stream failed"
wait "$kpid" 2>/dev/null || true
pids=

exit 0
