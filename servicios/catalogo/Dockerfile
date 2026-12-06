# Microservicio "catalogo" de RetailAndino.
# Se construye desde la carpeta servicios/ para incluir el código común:
#   docker build -t retailandino/catalogo:1.0 -f servicios/catalogo/Dockerfile servicios
FROM python:3.12-slim

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_NO_CACHE_DIR=1

WORKDIR /app
COPY catalogo/requirements.txt .
RUN pip install -r requirements.txt

COPY comun/observabilidad.py catalogo/app.py ./

# Usuario sin privilegios (el pod también lo exige con runAsNonRoot)
RUN useradd --uid 10001 --no-create-home appuser
USER 10001

EXPOSE 8000
# Los workers de uvicorn se dejan en 1: la escala se hace con réplicas (HPA), no dentro del contenedor.
CMD ["uvicorn", "app:app", "--host", "0.0.0.0", "--port", "8000", "--workers", "1", "--no-access-log"]
