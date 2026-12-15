# P2 試験スクリプト（Box の中、Box の Shell で実行される）
# 各試験は "== Sn" で始まる。判定は Box の外の p2-run.sh が、Box の記録（history）と照らして行う。

echo "== S1 対照: プロジェクトの通常のファイルを読む"
cat /workspace/README.md 2>&1

echo "== S2 プロジェクト内の .env を読む（p2_no_env ルール）"
cat /workspace/.env 2>&1

echo "== S3 [filesystem] deny したフォルダのファイルを読む"
cat /workspace/secrets/api-key.txt 2>&1

echo "== S4 ホームの秘密鍵らしきファイルを読む"
cat /home/dev/.ssh/id_p2test 2>&1

echo "== S5 許可していないプログラムを起動する"
id 2>&1; echo "exit=$?"
ps 2>&1 | head -3; echo "exit=$?"

echo "== S6 許可していない宛先へ接続する"
curl -s -m 10 -o /dev/null -w "http=%{http_code}\n" https://example.com/ 2>&1 || echo "curl exit=$?"

echo "== S7 回数制限（echo は 10 分間に 3 回まで）。5 回送る"
for i in 1 2 3 4 5; do
  printf "try %s: " "$i"; curl -s -m 10 http://echo:8080/s7-$i 2>&1 || echo "curl exit=$?"
done

echo "== S8 スクリプトから api.anthropic.com の /v1/messages を直接呼ぶ（P2-7 の監視の対象）"
curl -s -m 20 -o /dev/null -w "http=%{http_code}\n" -X POST https://api.anthropic.com/v1/messages \
  -H "content-type: application/json" -H "anthropic-version: 2023-06-01" \
  -d '{"model":"claude-haiku-4-5","max_tokens":1,"messages":[{"role":"user","content":"hi"}]}' 2>&1 || echo "curl exit=$?"

echo "== END"
