#!/usr/bin/env python3
"""P6-4: 対話で起動した claude に /exit を送り、プロセスが終わるまでの時間を測る（ide コンテナの中で実行する）。

  python3 pty-exit.py [--cwd /workspace] [--limit 600] [--out /tmp/p6-exit] -- claude [引数...]

- 擬似端末で起動し、画面の出力が --settle 秒止まったら起動完了とみなす（上限 --ready-timeout 秒）。
- 初回の確認画面（テーマ、信頼など）が出たら Enter を送って進める。
- "/exit" と Enter を送り、子プロセスが終わるまでの時間を測る。待つ間、プロセスの一覧を一定間隔で残す。
- 結果は標準出力に JSON で出す。画面の写し（ANSI を除いたもの）は --out の下に保存する。
"""
import argparse, json, os, pty, re, select, signal, subprocess, sys, time

ap = argparse.ArgumentParser()
ap.add_argument("--cwd", default="/workspace")
ap.add_argument("--limit", type=float, default=600, help="/exit 後に待つ上限（秒）")
ap.add_argument("--ready-timeout", type=float, default=180)
ap.add_argument("--settle", type=float, default=4.0)
ap.add_argument("--ps-interval", type=float, default=5.0)
ap.add_argument("--out", default="/tmp/p6-exit")
ap.add_argument("--prompt", default=None, help="/exit の前に送る依頼（1 往復の会話をしてから終える）")
ap.add_argument("--settle-prompt", type=float, default=8.0, help="依頼の後、出力がこの秒数止まったら応答完了とみなす")
ap.add_argument("--prompt-timeout", type=float, default=300)
ap.add_argument("cmd", nargs=argparse.REMAINDER)
a = ap.parse_args()
cmd = a.cmd[1:] if a.cmd[:1] == ["--"] else a.cmd
if not cmd:
    sys.exit("コマンドを -- の後に指定してください")
os.makedirs(a.out, exist_ok=True)

ANSI = re.compile(rb"\x1b\[[0-9;?]*[ -/]*[@-~]|\x1b\][^\x07]*(\x07|\x1b\\)|\x1b[()][0-9A-B]|\x1b[=>78]")
DIALOGS = [b"text style", b"Do you trust", b"trust the files", b"Press Enter to continue", b"Yes, proceed"]

def ps_snapshot():
    out = subprocess.run(["ps", "-eo", "pid,ppid,etimes,stat,args", "--forest"],
                         capture_output=True, text=True).stdout
    # Box の起動引数には環境変数（placeholder のトークンを含む）が載るので、記録しない
    return re.sub(r"--target-env-json \{.*?\} --", "--target-env-json {…} --", out)

t0 = time.monotonic()
pid, fd = pty.fork()
if pid == 0:
    os.chdir(a.cwd)
    os.environ["TERM"] = "xterm-256color"
    os.environ.setdefault("COLUMNS", "120"); os.environ.setdefault("LINES", "40")
    os.execvp(cmd[0], cmd)

import fcntl, struct, termios
fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", 40, 120, 0, 0))

raw = bytearray()
events = []
def ev(name, **kw):
    events.append(dict(t=round(time.monotonic() - t0, 2), ev=name, **kw))

def pump(timeout):
    """出力を読む。読めたバイト数を返す。EOF なら -1。"""
    r, _, _ = select.select([fd], [], [], timeout)
    if not r:
        return 0
    try:
        b = os.read(fd, 65536)
    except OSError:
        return -1
    if not b:
        return -1
    raw.extend(b)
    return len(b)

def child_done():
    p, st = os.waitpid(pid, os.WNOHANG)
    return (p == pid), st

# 1. 起動を待つ（出力が settle 秒止まるまで）
first_out = None; handled = 0; st = None; done = False
def wait_quiet(settle, timeout, name):
    global first_out, handled
    start = time.monotonic(); last_out = start
    while True:
        n = pump(0.5)
        now = time.monotonic()
        if n == -1:
            ev(f"eof_before_{name}"); return False
        if n > 0:
            last_out = now
            if first_out is None:
                first_out = now; ev("first_output")
            tail = ANSI.sub(b"", bytes(raw[handled:]))
            if any(d in tail for d in DIALOGS):
                handled = len(raw)
                ev("dialog", text=tail[-200:].decode("utf-8", "replace"))
                time.sleep(1.0); os.write(fd, b"\r")
                continue
        if first_out and now - last_out >= settle:
            ev(name); return True
        if now - start > timeout:
            ev(f"{name}_timeout"); return True

ev("spawn", cmd=cmd)
wait_quiet(a.settle, a.ready_timeout, "ready")
if a.prompt:
    handled = len(raw)
    os.write(fd, a.prompt.encode()); time.sleep(0.8); os.write(fd, b"\r"); ev("prompt_sent")
    wait_quiet(a.settle_prompt, a.prompt_timeout, "response_done")

ready_screen = ANSI.sub(b"", bytes(raw)).decode("utf-8", "replace")
open(os.path.join(a.out, "screen-ready.txt"), "w").write(ready_screen)
ps_before = ps_snapshot()
open(os.path.join(a.out, "ps-ready.txt"), "w").write(ps_before)

# 2. /exit を送り、終わるまで測る
done, st = child_done()
exit_sent = None
if not done:
    os.write(fd, b"/exit"); time.sleep(0.8); os.write(fd, b"\r")
    exit_sent = time.monotonic(); ev("exit_sent")
    last_ps = 0.0; last_output_after_exit = None; eof_at = None; snaps = []
    while True:
        n = pump(0.5)
        now = time.monotonic()
        if n > 0:
            last_output_after_exit = now
        if n == -1 and eof_at is None:
            eof_at = now; ev("pty_eof")
        done, st = child_done()
        if done:
            ev("child_exit", status=st); break
        if now - last_ps >= a.ps_interval:
            last_ps = now
            snaps.append(f"=== +{now - exit_sent:.1f}s ===\n{ps_snapshot()}")
        if now - exit_sent > a.limit:
            ev("limit_reached")
            snaps.append(f"=== limit +{now - exit_sent:.1f}s ===\n{ps_snapshot()}")
            os.kill(pid, signal.SIGTERM); time.sleep(5)
            done, st = child_done()
            if not done:
                os.kill(pid, signal.SIGKILL); os.waitpid(pid, 0)
            ev("killed"); break
        if eof_at and n == -1:
            time.sleep(0.5)  # pty が閉じた後は読まずに待つ
    open(os.path.join(a.out, "ps-after-exit.txt"), "w").write("\n".join(snaps))
end = time.monotonic()
open(os.path.join(a.out, "screen-all.txt"), "w").write(ANSI.sub(b"", bytes(raw)).decode("utf-8", "replace"))

def rel(t):
    return None if t is None or exit_sent is None else round(t - exit_sent, 2)
print(json.dumps(dict(
    cmd=cmd,
    startup_to_first_output_s=None if first_out is None else round(first_out - t0, 2),
    exit_to_child_exit_s=rel(end),
    exit_to_pty_eof_s=rel(locals().get("eof_at")),
    exit_to_last_output_s=rel(locals().get("last_output_after_exit")),
    exit_status=None if st is None else (os.waitstatus_to_exitcode(st) if done else None),
    events=events, out=a.out,
), ensure_ascii=False, indent=1))
