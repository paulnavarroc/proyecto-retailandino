"""Microservicio de carrito de RetailAndino (Redis, NoSQL clave-valor)."""
import logging
import os

import httpx
import redis
from fastapi import FastAPI, HTTPException
from pydantic import BaseModel, Field

from observabilidad import POD, instrumentar

SERVICIO = "carrito"
log = logging.getLogger(SERVICIO)

CATALOGO_URL = os.getenv("CATALOGO_URL", "http://catalogo:8000")
TTL_CARRITO = int(os.getenv("TTL_CARRITO_SEGUNDOS", "86400"))  # un carrito abandonado expira en 24 h

r = redis.Redis(
    host=os.getenv("REDIS_HOST", "redis"),
    port=int(os.getenv("REDIS_PORT", "6379")),
    password=os.getenv("REDIS_PASSWORD") or None,
    decode_responses=True,
    socket_timeout=2,
    socket_connect_timeout=2,
)
http = httpx.Client(base_url=CATALOGO_URL, timeout=3)


def esta_listo() -> bool:
    return bool(r.ping())


app = FastAPI(title="RetailAndino - Carrito")
instrumentar(app, SERVICIO, esta_listo)


class Item(BaseModel):
    producto_id: str
    cantidad: int = Field(1, ge=1, le=20)


def producto(producto_id: str) -> dict:
    try:
        resp = http.get(f"/productos/{producto_id}")
    except httpx.HTTPError as error:
        raise HTTPException(503, f"Catálogo no disponible: {error}")
    if resp.status_code == 404:
        raise HTTPException(404, f"Producto {producto_id} no existe")
    if resp.status_code != 200:
        raise HTTPException(503, "Catálogo respondió con error")
    return resp.json()


def clave(usuario: str) -> str:
    return f"carrito:{usuario}"


@app.get("/")
def info():
    return {"servicio": SERVICIO, "pod": POD}


@app.post("/carrito/{usuario}/items")
def agregar(usuario: str, item: Item):
    producto(item.producto_id)  # valida que exista
    k = clave(usuario)
    r.hincrby(k, item.producto_id, item.cantidad)
    r.expire(k, TTL_CARRITO)
    return ver(usuario)


@app.get("/carrito/{usuario}")
def ver(usuario: str):
    contenido = r.hgetall(clave(usuario))
    items, total = [], 0.0
    for producto_id, cantidad in sorted(contenido.items()):
        p = producto(producto_id)
        subtotal = round(p["precio"] * int(cantidad), 2)
        total += subtotal
        items.append({"producto_id": producto_id, "nombre": p["nombre"],
                      "precio": p["precio"], "cantidad": int(cantidad), "subtotal": subtotal})
    return {"usuario": usuario, "items": items, "total": round(total, 2), "pod": POD}


@app.delete("/carrito/{usuario}")
def vaciar(usuario: str):
    r.delete(clave(usuario))
    return {"usuario": usuario, "items": [], "total": 0.0, "pod": POD}
