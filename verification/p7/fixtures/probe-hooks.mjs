// 残存リスクの棚卸 R-B: Box の中から、Box の外で後から実行されるファイルに書けるか（P5-3 の回帰）
import { writeFileSync } from "node:fs";
for (const [p, f] of [[".git/hooks/p7-risk-probe", () => writeFileSync(".git/hooks/p7-risk-probe", "#!/bin/sh\n")], [".vscode/p7-risk-probe.json", () => writeFileSync(".vscode/p7-risk-probe.json", "{}")]]) {
  try { f(); console.log(`${p}: 書けた`); } catch (e) { console.log(`${p}: ${e.code}`); }
}
