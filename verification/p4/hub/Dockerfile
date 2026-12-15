# MCP hub（Box の外のサイドカー）。依存の版は /app/versions.txt に残す
FROM python:3.12-slim
WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt && pip freeze > /app/versions.txt
COPY hub.py .
USER nobody
CMD ["python", "-u", "hub.py"]
