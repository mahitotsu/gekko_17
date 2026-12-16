# P8 の一時的な変種: box-claude（ラッパー）を書き換える。ide のコンテナの中で root で実行する
#   python3 patch-wrapper.py <wrapper> <guard 0|1> <c2 0|1|2> <guard のフォルダ>
#   guard=1: Box を起動する前に、git-guard のフォルダを PATH から外す（Box の中では本物の /usr/bin/git を使う）
#   c2=1:    [filesystem] のブロックに deny_write（.git/hooks、.vscode）を足し、起動の前に .vscode を作る
#            （optional = true のフォルダは、無いと黙って外されるため）
#   c2=2:    deny_write に .vscode と、ワークスペースの中のすべての .git フォルダ（入れ子のリポジトリを含む）を入れる。
#            起動のたびに列挙する（deny_write はフォルダしか書けず、ワイルドカードもないため）
import sys

p, guard, c2, gdir = sys.argv[1:5]
s = open(p).read()
if guard == "1":
    old = 'cd "$root"\nexec box run'
    assert old in s, "wrapper の書き換え箇所（exec box run）が見つからない"
    strip = f'PATH=$(printf "%s" "$PATH" | tr : "\\n" | grep -vx "{gdir}" | paste -sd: -); export PATH\n'
    s = s.replace(old, strip + old, 1)
if c2 == "1":
    old = 'f"deny = {json.dumps(secrets)}\\n# <<< box-claude <<<\\n")'
    new = ('f"deny = {json.dumps(secrets)}\\n" '
           '"deny_write = [{ path = \\"${{ workspace }}/.git/hooks\\", optional = true }, '
           '{ path = \\"${{ workspace }}/.vscode\\", optional = true }]\\n" '
           '"# <<< box-claude <<<\\n")')
    assert old in s, "wrapper の書き換え箇所（deny）が見つからない"
    s = s.replace(old, new)
    old2 = 'exec 9>"$PROFILE_TOML.lock"; flock 9'
    assert old2 in s, "wrapper の書き換え箇所（lock）が見つからない"
    s = s.replace(old2, 'mkdir -p "$root/.vscode"\n' + old2, 1)
if c2 == "2":
    old = 'exec 9>"$PROFILE_TOML.lock"; flock 9'
    assert old in s, "wrapper の書き換え箇所（lock）が見つからない"
    enum = ('mkdir -p "$root/.vscode"\n'
            'BOX_CLAUDE_PROTECT=$( { printf "%s\\n" "$root/.vscode"; '
            'find "$root" \\( -name node_modules -prune \\) -o \\( -type d -name .git -print -prune \\); } | sort -u)\n'
            'export BOX_CLAUDE_PROTECT\n')
    s = s.replace(old, enum + old, 1)
    old = "import json, re, sys\npath, secrets = sys.argv[1], sys.argv[2:]"
    assert old in s, "wrapper の書き換え箇所（python の import）が見つからない"
    s = s.replace(old, "import json, os, re, sys\npath, secrets = sys.argv[1], sys.argv[2:]", 1)
    old = 'f"deny = {json.dumps(secrets)}\\n# <<< box-claude <<<\\n")'
    new = ('f"deny = {json.dumps(secrets)}\\n" '
           'f"deny_write = {json.dumps([l for l in os.environ.get(\'BOX_CLAUDE_PROTECT\', \'\').splitlines() if l])}\\n" '
           '"# <<< box-claude <<<\\n")')
    assert old in s, "wrapper の書き換え箇所（deny）が見つからない"
    s = s.replace(old, new)
open(p, "w").write(s)
