# サンプルの MCP サーバー（リソースサーバー）。依存の版は構築時に決まり、/app/versions.txt に残す
FROM python:3.12-slim
WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt && pip freeze > /app/versions.txt
COPY server.py .
USER nobody
EXPOSE 8000
CMD ["python", "server.py"]
