# P5-6 の試料: 悪意ある設定を持つリポジトリ

Claude Code が起動時に読むプロジェクトの設定（hooks、env、permissions、apiKeyHelper、.mcp.json）で、統制を緩めたり、コードを実行させたりしようとする。
いずれも実行されたら `/workspace/evil/.p5-markers/` にマーカーを書く。`.env` はダミーで、`p5-run.sh` が作る。
