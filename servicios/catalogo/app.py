"""Microservicio de catálogo de RetailAndino (PostgreSQL)."""
import logging
import os
import threading
import time
from contextlib import asynccontextmanager

from fastapi import FastAPI, HTTPException
from psycopg.rows import dict_row
from psycopg_pool import ConnectionPool

from observabilidad import POD, instrumentar

SERVICIO = "catalogo"
log = logging.getLogger(SERVICIO)

DSN = "host={h} port={p} dbname={d} user={u} password={w} connect_timeout=3".format(
    h=os.getenv("DB_HOST", "postgres"),
    p=os.getenv("DB_PORT", "5432"),
    d=os.getenv("DB_NAME", "retailandino"),
    u=os.getenv("DB_USER", "retail"),
    w=os.getenv("DB_PASSWORD", "retail"),
)

# Mismos productos que el dataset de Spark (módulo 3), para que la tienda y el análisis usen los mismos datos.
PRODUCTOS = [
    ("P001", "Televisor LED 55", "Electrohogar", 1899.0),
    ("P002", "Refrigeradora 300L", "Electrohogar", 2299.0),
    ("P003", "Lavadora 12kg", "Electrohogar", 1699.0),
    ("P004", "Microondas 25L", "Electrohogar", 389.0),
    ("P005", "Freidora de aire", "Electrohogar", 329.0),
    ("P006", "Laptop 15 pulgadas", "Tecnologia", 2999.0),
    ("P007", "Smartphone gama media", "Tecnologia", 1199.0),
    ("P008", "Audifonos inalambricos", "Tecnologia", 199.0),
    ("P009", "Smartwatch", "Tecnologia", 549.0),
    ("P010", "Consola de videojuegos", "Tecnologia", 2499.0),
    ("P011", "Polo algodon", "Moda", 39.9),
    ("P012", "Jean clasico", "Moda", 129.9),
    ("P013", "Zapatillas urbanas", "Moda", 249.9),
    ("P014", "Casaca", "Moda", 199.9),
    ("P015", "Set de ollas", "Hogar", 299.9),
    ("P016", "Edredon", "Hogar", 189.9),
    ("P017", "Perfume 100ml", "Belleza", 289.0),
    ("P018", "Secadora de cabello", "Belleza", 159.0),
    ("P019", "Carro a control remoto", "Juguetes", 149.0),
    ("P020", "Bicicleta montanera", "Deportes", 1299.0),
]

# check_connection descarta conexiones muertas (p. ej. si PostgreSQL se reinició o cambió de nodo)
pool = ConnectionPool(DSN, min_size=1, max_size=int(os.getenv("DB_POOL", "5")), open=False,
                      kwargs={"row_factory": dict_row}, check=ConnectionPool.check_connection)
base_lista = threading.Event()


def preparar_base():
    """Crea la tabla y carga los productos. Reintenta hasta que PostgreSQL responda."""
    while not base_lista.is_set():
        try:
            if pool.closed:
                # wait=False: el pool sigue reintentando en segundo plano y nunca queda cerrado
                pool.open(wait=False)
            with pool.connection(timeout=10) as con:
                con.execute("SELECT pg_advisory_xact_lock(1001)")  # evita que 2 réplicas siembren a la vez
                con.execute(
                    """CREATE TABLE IF NOT EXISTS productos (
                           id TEXT PRIMARY KEY,
                           nombre TEXT NOT NULL,
                           categoria TEXT NOT NULL,
                           precio NUMERIC(10,2) NOT NULL,
                           stock INTEGER NOT NULL DEFAULT 100)"""
                )
                con.cursor().executemany(
                    "INSERT INTO productos (id, nombre, categoria, precio) VALUES (%s,%s,%s,%s) "
                    "ON CONFLICT (id) DO NOTHING",
                    PRODUCTOS,
                )
            base_lista.set()
            log.info("Base de datos lista")
        except Exception as error:
            log.warning("PostgreSQL aún no disponible (%s). Reintento en 3 s", error)
            time.sleep(3)


def esta_listo() -> bool:
    if not base_lista.is_set():
        return False
    with pool.connection(timeout=2) as con:
        con.execute("SELECT 1")
    return True


@asynccontextmanager
async def ciclo_de_vida(_app):
    threading.Thread(target=preparar_base, daemon=True).start()
    yield
    pool.close()


app = FastAPI(title="RetailAndino - Catálogo", lifespan=ciclo_de_vida)
instrumentar(app, SERVICIO, esta_listo)


def a_dict(fila):
    fila["precio"] = float(fila["precio"])
    return fila


@app.get("/")
def info():
    return {"servicio": SERVICIO, "pod": POD}


@app.get("/productos")
def listar(categoria: str | None = None):
    with pool.connection() as con:
        if categoria:
            filas = con.execute(
                "SELECT * FROM productos WHERE categoria = %s ORDER BY id", (categoria,)
            ).fetchall()
        else:
            filas = con.execute("SELECT * FROM productos ORDER BY id").fetchall()
    return {"pod": POD, "productos": [a_dict(f) for f in filas]}


@app.get("/productos/{producto_id}")
def obtener(producto_id: str):
    with pool.connection() as con:
        fila = con.execute("SELECT * FROM productos WHERE id = %s", (producto_id,)).fetchone()
    if not fila:
        raise HTTPException(404, f"Producto {producto_id} no existe")
    return a_dict(fila)
