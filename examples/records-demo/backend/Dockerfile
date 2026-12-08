FROM python:3.13-alpine
RUN pip install --no-cache-dir "pyjwt[crypto]==2.10.1"
WORKDIR /app
COPY app.py data.json ./
USER nobody
ENTRYPOINT ["python", "app.py"]
