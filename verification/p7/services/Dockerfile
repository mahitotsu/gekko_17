# P7 の Box の外のサービス（identity、llm-gateway、mcp-gateway）。同じイメージを別のコンテナ（別のプロセス）で動かす
FROM python:3.12-slim
WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt && pip freeze > /app/versions.txt
COPY common.py identity.py llm_gateway.py mcp_gateway.py ./
USER nobody
