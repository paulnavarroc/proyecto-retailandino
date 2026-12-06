"""Microservicio de pagos de RetailAndino.

PostgreSQL (SQL) guarda el registro del pago y el almacenamiento de objetos
compatible con S3 (SeaweedFS) guarda el comprobante en JSON.
"""
import json
import logging
import os
import random
import threading
import time
import uuid
from contextlib import asynccontextmanager
from datetime import datetime, timezone

import boto3
import httpx
from botocore.config import Config
from fastapi import FastAPI, HTTPException
from psycopg.rows import dict_row
from psycopg_pool import ConnectionPool
from pydantic import BaseModel, Field

from observabilidad import POD, instrumentar

SERVICIO = "pagos"
log = logging.getLogger(SERVICIO)

CARRITO_URL = os.getenv("CARRITO_URL", "http://carrito:8000")
BUCKET = os.getenv("S3_BUCKET", "comprobantes")
TASA_RECHAZO = float(os.getenv("TASA_RECHAZO", "0.05"))  # simula rechazos del banco

DSN = "host={h} port={p} dbname={d} user={u} password={w} connect_timeout=3".format(
    h=os.getenv("DB_HOST", "postgres"),
    p=os.getenv("DB_PORT", "5432"),
    d=os.getenv("DB_NAME", "retailandino"),
    u=os.getenv("DB_USER", "retail"),
    w=os.getenv("DB_PASSWORD", "retail"),
)
# check_connection descarta conexiones muertas (p. ej. si PostgreSQL se reinició o cambió de nodo)
pool = ConnectionPool(DSN, min_size=1, max_size=int(os.getenv("DB_POOL", "5")), open=False,
                      kwargs={"row_factory": dict_row}, check=ConnectionPool.check_connection)
s3 = boto3.client(
    "s3",
    endpoint_url=os.getenv("S3_ENDPOINT", "http://objetos:8333"),
    aws_access_key_id=os.getenv("S3_ACCESS_KEY"),
    aws_secret_access_key=os.getenv("S3_SECRET_KEY"),
    region_name="us-east-1",
    config=Config(connect_timeout=2, read_timeout=5, retries={"max_attempts": 2}),
)
http = httpx.Client(base_url=CARRITO_URL, timeout=5)
dependencias_listas = threading.Event()


def preparar():
    """Crea la tabla de pagos y el bucket de comprobantes. Reintenta hasta lograrlo."""
    while not dependencias_listas.is_set():
        try:
            if pool.closed:
                # wait=False: el pool sigue reintentando en segundo plano y nunca queda cerrado
                pool.open(wait=False)
            with pool.connection(timeout=10) as con:
                con.execute("SELECT pg_advisory_xact_lock(1002)")
                con.execute(
                    """CREATE TABLE IF NOT EXISTS pagos (
                           id TEXT PRIMARY KEY,
                           usuario TEXT NOT NULL,
                           monto NUMERIC(12,2) NOT NULL,
                           metodo TEXT NOT NULL,
                           estado TEXT NOT NULL,
                           comprobante TEXT,
                           atendido_por TEXT,
                           creado_en TIMESTAMPTZ NOT NULL DEFAULT now())"""
                )
            try:
                s3.head_bucket(Bucket=BUCKET)
            except Exception:
                s3.create_bucket(Bucket=BUCKET)
            dependencias_listas.set()
            log.info("PostgreSQL y almacenamiento de objetos listos")
        except Exception as error:
            log.warning("Dependencias aún no disponibles (%s). Reintento en 3 s", error)
            time.sleep(3)


def esta_listo() -> bool:
    if not dependencias_listas.is_set():
        return False
    with pool.connection(timeout=2) as con:
        con.execute("SELECT 1")
    return True


@asynccontextmanager
async def ciclo_de_vida(_app):
    threading.Thread(target=preparar, daemon=True).start()
    yield
    pool.close()


app = FastAPI(title="RetailAndino - Pagos", lifespan=ciclo_de_vida)
instrumentar(app, SERVICIO, esta_listo)


class SolicitudPago(BaseModel):
    usuario: str
    metodo: str = Field("TARJETA_CREDITO", pattern="^(TARJETA_CREDITO|TARJETA_DEBITO|YAPE|PLIN)$")


@app.get("/")
def info():
    return {"servicio": SERVICIO, "pod": POD}


@app.post("/pagos")
def pagar(solicitud: SolicitudPago):
    try:
        resp = http.get(f"/carrito/{solicitud.usuario}")
        resp.raise_for_status()
    except httpx.HTTPError as error:
        raise HTTPException(503, f"Carrito no disponible: {error}")
    carrito = resp.json()
    if not carrito["items"]:
        raise HTTPException(400, "El carrito está vacío")

    pago_id = "PAY-" + uuid.uuid4().hex[:12].upper()
    estado = "RECHAZADO" if random.random() < TASA_RECHAZO else "APROBADO"
    comprobante = {
        "pago_id": pago_id,
        "fecha": datetime.now(timezone.utc).isoformat(),
        "usuario": solicitud.usuario,
        "metodo": solicitud.metodo,
        "estado": estado,
        "items": carrito["items"],
        "total": carrito["total"],
        "atendido_por": POD,
    }
    clave = None
    if estado == "APROBADO":
        clave = f"{datetime.now(timezone.utc):%Y/%m/%d}/{pago_id}.json"
        s3.put_object(Bucket=BUCKET, Key=clave, Body=json.dumps(comprobante, ensure_ascii=False).encode(),
                      ContentType="application/json")
    with pool.connection() as con:
        con.execute(
            "INSERT INTO pagos (id, usuario, monto, metodo, estado, comprobante, atendido_por) "
            "VALUES (%s,%s,%s,%s,%s,%s,%s)",
            (pago_id, solicitud.usuario, carrito["total"], solicitud.metodo, estado, clave, POD),
        )
    if estado == "APROBADO":
        http.delete(f"/carrito/{solicitud.usuario}")
    log.info("Pago %s de %s por S/ %.2f: %s", pago_id, solicitud.usuario, carrito["total"], estado)
    return {**comprobante, "comprobante": clave and f"s3://{BUCKET}/{clave}"}


@app.get("/pagos")
def listar(usuario: str | None = None, limite: int = 20):
    with pool.connection() as con:
        if usuario:
            filas = con.execute("SELECT * FROM pagos WHERE usuario=%s ORDER BY creado_en DESC LIMIT %s",
                                (usuario, limite)).fetchall()
        else:
            filas = con.execute("SELECT * FROM pagos ORDER BY creado_en DESC LIMIT %s", (limite,)).fetchall()
    for f in filas:
        f["monto"] = float(f["monto"])
    return {"pod": POD, "pagos": filas}


@app.get("/pagos/{pago_id}/comprobante")
def comprobante(pago_id: str):
    with pool.connection() as con:
        fila = con.execute("SELECT comprobante FROM pagos WHERE id=%s", (pago_id,)).fetchone()
    if not fila or not fila["comprobante"]:
        raise HTTPException(404, "Comprobante no encontrado")
    obj = s3.get_object(Bucket=BUCKET, Key=fila["comprobante"])
    return json.loads(obj["Body"].read())
