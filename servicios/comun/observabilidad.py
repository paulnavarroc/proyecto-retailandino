"""Piezas comunes de los microservicios de RetailAndino.

- Métricas Prometheus en /metrics (peticiones, latencia, errores) para el módulo 4A.
- Cabecera X-Atendido-Por con el nombre del pod: sirve para ver el balanceo de carga.
- Endpoints de salud /salud/vivo (liveness) y /salud/listo (readiness).
"""
import logging
import os
import socket
import time
from typing import Callable

from fastapi import FastAPI, Request, Response
from fastapi.responses import JSONResponse
from prometheus_client import CONTENT_TYPE_LATEST, Counter, Histogram, generate_latest

POD = os.getenv("POD_NAME", socket.gethostname())

logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s %(levelname)s [%(name)s] [pod=" + POD + "] %(message)s",
)

PETICIONES = Counter(
    "http_requests_total",
    "Peticiones HTTP atendidas",
    ["servicio", "metodo", "ruta", "codigo"],
)
LATENCIA = Histogram(
    "http_request_duration_seconds",
    "Latencia de las peticiones HTTP",
    ["servicio", "metodo", "ruta"],
    buckets=(0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2.5, 5),
)

RUTAS_INTERNAS = {"/metrics", "/salud/vivo", "/salud/listo"}


def instrumentar(app: FastAPI, servicio: str, listo: Callable[[], bool]) -> None:
    """Agrega métricas, cabecera del pod y endpoints de salud a la app."""

    @app.middleware("http")
    async def medir(request: Request, call_next):
        inicio = time.perf_counter()
        try:
            respuesta = await call_next(request)
            codigo = respuesta.status_code
        except Exception:
            codigo = 500
            raise
        finally:
            ruta = getattr(request.scope.get("route"), "path", "desconocida")
            if ruta not in RUTAS_INTERNAS:
                PETICIONES.labels(servicio, request.method, ruta, str(codigo)).inc()
                LATENCIA.labels(servicio, request.method, ruta).observe(
                    time.perf_counter() - inicio
                )
        respuesta.headers["X-Atendido-Por"] = POD
        return respuesta

    @app.get("/metrics", include_in_schema=False)
    def metricas():
        return Response(generate_latest(), media_type=CONTENT_TYPE_LATEST)

    @app.get("/salud/vivo", include_in_schema=False)
    def vivo():
        return {"estado": "vivo", "servicio": servicio, "pod": POD}

    @app.get("/salud/listo", include_in_schema=False)
    def listo_endpoint():
        try:
            ok = listo()
        except Exception as error:  # dependencia caída
            logging.getLogger(servicio).warning("No listo: %s", error)
            ok = False
        if ok:
            return {"estado": "listo", "servicio": servicio, "pod": POD}
        return JSONResponse({"estado": "no listo", "servicio": servicio, "pod": POD}, status_code=503)
