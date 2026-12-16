#!/usr/bin/env bash
# P6-3 ③: npm install、npm test、git commit の時間（ミリ秒）。Box の中と外で同じものを使う。カレントは sample-app
ms() { local s e; s=$(date +%s%N); "$@" >/dev/null 2>&1; local rc=$?; e=$(date +%s%N); echo "$1 $2: $(( (e - s) / 1000000 )) ms rc=$rc"; }
# --skip-install: npm install を測らない（Box の中では組織の設定で ask のため、開発者の承認が要る）
if [ "${1:-}" != "--skip-install" ]; then rm -rf node_modules; ms npm install --no-audit --no-fund; fi
ms npm test
echo "// bench $(date +%s%N)" >> src/duration.js
git add -A
ms git commit -qm "bench"
