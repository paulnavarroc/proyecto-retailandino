"""
RetailAndino S.A.C. - Generador del dataset de prueba (Modulo 3: Big Data)

Genera tres archivos CSV con datos ficticios del caso empresarial:
  - tiendas.csv    40 tiendas fisicas + la tienda online (WEB)
  - productos.csv  catalogo de productos con su categoria y precio de lista
  - ventas.csv     transacciones de venta de un anio completo

El dataset incluye a proposito:
  - picos de venta en Cyber Wow, Black Friday y Navidad
  - pagos rechazados y algunos patrones sospechosos (montos atipicos,
    rafagas de intentos fallidos con la misma tarjeta y la misma tarjeta
    usada en dos ciudades distintas en pocos minutos)

Solo usa la libreria estandar de Python, asi que se puede ejecutar dentro
del contenedor spark-master o en la PC:

    python generar_dataset.py --filas 500000 --salida .
"""

import argparse
import csv
import os
import random
from datetime import datetime, timedelta

SEMILLA = 2026
ANIO = 2025

CIUDADES = [
    ("Lima", "Lima", 14), ("Arequipa", "Sur", 4), ("Trujillo", "Norte", 3),
    ("Chiclayo", "Norte", 3), ("Piura", "Norte", 3), ("Cusco", "Sur", 3),
    ("Huancayo", "Centro", 2), ("Ica", "Sur", 2), ("Iquitos", "Oriente", 2),
    ("Tacna", "Sur", 2), ("Cajamarca", "Norte", 2),
]  # 14+4+3+3+3+3+2+2+2+2+2 = 40 tiendas fisicas

CATALOGO = {
    "Electrohogar": [("Televisor LED 55", 1899.0), ("Refrigeradora 300L", 2299.0),
                     ("Lavadora 12kg", 1699.0), ("Microondas 25L", 389.0),
                     ("Licuadora", 159.0), ("Freidora de aire", 329.0),
                     ("Aspiradora", 449.0), ("Cocina 4 hornillas", 899.0)],
    "Tecnologia": [("Laptop 15 pulgadas", 2999.0), ("Smartphone gama media", 1199.0),
                   ("Tablet 10 pulgadas", 899.0), ("Audifonos inalambricos", 199.0),
                   ("Smartwatch", 549.0), ("Parlante bluetooth", 179.0),
                   ("Consola de videojuegos", 2499.0), ("Monitor 27 pulgadas", 999.0)],
    "Moda": [("Polo algodon", 39.9), ("Jean clasico", 129.9), ("Casaca", 199.9),
             ("Vestido", 159.9), ("Camisa formal", 99.9), ("Zapatillas urbanas", 249.9),
             ("Zapatos de vestir", 219.9), ("Polera", 89.9)],
    "Hogar": [("Juego de sabanas", 119.9), ("Edredon", 189.9), ("Set de ollas", 299.9),
              ("Vajilla 16 piezas", 149.9), ("Toallas x2", 59.9), ("Lampara de mesa", 79.9),
              ("Almohada", 49.9), ("Cortinas", 129.9)],
    "Belleza": [("Perfume 100ml", 289.0), ("Crema facial", 89.0), ("Secadora de cabello", 159.0),
                ("Plancha de cabello", 179.0), ("Set de maquillaje", 119.0), ("Protector solar", 59.0)],
    "Juguetes": [("Bloques de construccion", 199.0), ("Muneca", 89.0), ("Carro a control remoto", 149.0),
                 ("Juego de mesa", 79.0), ("Peluche", 49.0), ("Bicicleta infantil", 399.0)],
    "Deportes": [("Pelota de futbol", 69.0), ("Bicicleta montanera", 1299.0), ("Mancuernas 10kg", 159.0),
                 ("Colchoneta yoga", 59.0), ("Ropa deportiva", 99.0), ("Mochila", 129.0)],
}

# Campanias (fechas aproximadas). Multiplicador sobre las ventas de un dia normal.
CAMPANIAS = [
    ("Cyber Wow Abril", (4, 7), (4, 9), 3.0),
    ("Cyber Wow Julio", (7, 14), (7, 16), 3.0),
    ("Fiestas Patrias", (7, 25), (7, 29), 1.6),
    ("Cyber Wow Noviembre", (11, 3), (11, 5), 3.5),
    ("Black Friday", (11, 28), (11, 30), 4.0),
    ("Navidad", (12, 15), (12, 24), 2.5),
]

METODOS_TIENDA = [("EFECTIVO", 30), ("TARJETA_DEBITO", 25), ("TARJETA_CREDITO", 30), ("YAPE", 10), ("PLIN", 5)]
METODOS_WEB = [("TARJETA_DEBITO", 30), ("TARJETA_CREDITO", 55), ("YAPE", 10), ("PLIN", 5)]


def construir_tiendas():
    tiendas = []
    n = 1
    for ciudad, region, cantidad in CIUDADES:
        for i in range(cantidad):
            tiendas.append({
                "id_tienda": "T%02d" % n,
                "nombre_tienda": "RetailAndino %s %d" % (ciudad, i + 1),
                "ciudad": ciudad,
                "region": region,
                "canal": "TIENDA",
            })
            n += 1
    tiendas.append({"id_tienda": "WEB", "nombre_tienda": "RetailAndino Online",
                    "ciudad": "Lima", "region": "Online", "canal": "WEB"})
    return tiendas


def construir_productos():
    productos = []
    n = 1
    for categoria, items in CATALOGO.items():
        for nombre, precio in items:
            productos.append({"id_producto": "P%03d" % n, "nombre_producto": nombre,
                              "categoria": categoria, "precio_lista": precio})
            n += 1
    return productos


def peso_del_dia(fecha):
    """Peso relativo de ventas de un dia: fines de semana y campanias venden mas."""
    peso = 1.0
    if fecha.weekday() >= 5:
        peso *= 1.4
    for _, (m1, d1), (m2, d2), mult in CAMPANIAS:
        if datetime(ANIO, m1, d1) <= fecha <= datetime(ANIO, m2, d2):
            peso = max(peso, mult)
    return peso


def elegir(opciones):
    valores, pesos = zip(*opciones)
    return random.choices(valores, weights=pesos, k=1)[0]


def hora_aleatoria(fecha, canal):
    if canal == "WEB":
        hora = random.choices(range(24), weights=[2, 1, 1, 1, 1, 1, 2, 3, 4, 5, 6, 6,
                                                  6, 6, 5, 5, 5, 6, 7, 8, 9, 9, 7, 4])[0]
    else:
        hora = random.randint(10, 21)  # horario de tienda
    return fecha + timedelta(hours=hora, minutes=random.randint(0, 59), seconds=random.randint(0, 59))


def nueva_tarjeta():
    return "CARD-%07d" % random.randint(1, 2000000)


def main():
    parser = argparse.ArgumentParser(description="Genera el dataset de ventas de RetailAndino")
    parser.add_argument("--filas", type=int, default=500000, help="numero aproximado de transacciones")
    parser.add_argument("--salida", default=os.path.dirname(os.path.abspath(__file__)),
                        help="carpeta donde se escriben los CSV")
    args = parser.parse_args()
    random.seed(SEMILLA)
    os.makedirs(args.salida, exist_ok=True)

    tiendas = construir_tiendas()
    productos = construir_productos()

    with open(os.path.join(args.salida, "tiendas.csv"), "w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=list(tiendas[0].keys()))
        w.writeheader()
        w.writerows(tiendas)
    with open(os.path.join(args.salida, "productos.csv"), "w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=list(productos[0].keys()))
        w.writeheader()
        w.writerows(productos)

    # Peso de cada tienda: Lima y la web venden mas.
    pesos_tienda = []
    for t in tiendas:
        if t["canal"] == "WEB":
            pesos_tienda.append(18.0)
        elif t["ciudad"] == "Lima":
            pesos_tienda.append(1.6)
        else:
            pesos_tienda.append(1.0)

    # Popularidad: los productos baratos se venden mas y algunos son "estrella".
    pesos_producto = [random.uniform(0.5, 2.0) / float(p["precio_lista"]) ** 0.5 for p in productos]

    dias = [datetime(ANIO, 1, 1) + timedelta(days=i) for i in range(365)]
    pesos_dia = [peso_del_dia(d) for d in dias]
    suma = sum(pesos_dia)
    ventas_por_dia = [max(1, round(args.filas * p / suma)) for p in pesos_dia]

    tiendas_por_ciudad = {}
    for t in tiendas:
        if t["canal"] == "TIENDA":
            tiendas_por_ciudad.setdefault(t["ciudad"], []).append(t)

    columnas = ["id_transaccion", "fecha_hora", "id_tienda", "id_producto", "cantidad",
                "precio_unitario", "descuento", "total", "metodo_pago", "id_tarjeta", "estado"]
    contador = 0
    inyectadas = {"monto_atipico": 0, "rafaga_rechazos": 0, "viaje_imposible": 0}

    def fila(fecha_hora, tienda, producto, cantidad, metodo, tarjeta, estado, descuento=None):
        nonlocal contador
        contador += 1
        if descuento is None:
            descuento = 0.0
            if peso_del_dia(fecha_hora.replace(hour=0, minute=0, second=0)) > 1.5:
                descuento = random.choice([0.10, 0.15, 0.20, 0.30, 0.40])
            elif random.random() < 0.15:
                descuento = random.choice([0.05, 0.10])
        precio = float(producto["precio_lista"])
        total = round(precio * cantidad * (1 - descuento), 2)
        return [
            "TX%09d" % contador, fecha_hora.strftime("%Y-%m-%d %H:%M:%S"), tienda["id_tienda"],
            producto["id_producto"], cantidad, "%.2f" % precio, "%.2f" % descuento, "%.2f" % total,
            metodo, tarjeta, estado,
        ]

    with open(os.path.join(args.salida, "ventas.csv"), "w", newline="", encoding="utf-8") as f:
        w = csv.writer(f)
        w.writerow(columnas)
        for dia, n in zip(dias, ventas_por_dia):
            for _ in range(n):
                tienda = random.choices(tiendas, weights=pesos_tienda)[0]
                producto = random.choices(productos, weights=pesos_producto)[0]
                cantidad = random.choices([1, 2, 3, 4, 5], weights=[70, 18, 7, 3, 2])[0]
                metodo = elegir(METODOS_WEB if tienda["canal"] == "WEB" else METODOS_TIENDA)
                tarjeta = nueva_tarjeta() if metodo.startswith("TARJETA") else ""
                estado = "RECHAZADO" if (tarjeta and random.random() < 0.03) else "APROBADO"
                w.writerow(fila(hora_aleatoria(dia, tienda["canal"]), tienda, producto,
                                cantidad, metodo, tarjeta, estado))

                r = random.random()
                # 1) Monto atipico: compra de muchas unidades de un producto caro con tarjeta.
                if r < 0.0004:
                    caros = [p for p in productos if float(p["precio_lista"]) > 1500]
                    w.writerow(fila(hora_aleatoria(dia, "WEB"), tiendas[-1], random.choice(caros),
                                    random.randint(15, 40), "TARJETA_CREDITO", nueva_tarjeta(),
                                    "APROBADO", descuento=0.0))
                    inyectadas["monto_atipico"] += 1
                # 2) Rafaga de rechazos: la misma tarjeta falla varias veces en pocos minutos.
                elif r < 0.0008:
                    tarjeta_f = nueva_tarjeta()
                    inicio = hora_aleatoria(dia, "WEB")
                    prod = random.choice(productos)
                    intentos = random.randint(4, 7)
                    for k in range(intentos):
                        estado_k = "APROBADO" if k == intentos - 1 and random.random() < 0.5 else "RECHAZADO"
                        w.writerow(fila(inicio + timedelta(seconds=40 * k + random.randint(0, 30)),
                                        tiendas[-1], prod, 1, "TARJETA_CREDITO", tarjeta_f, estado_k))
                    inyectadas["rafaga_rechazos"] += 1
                # 3) Viaje imposible: misma tarjeta en dos ciudades lejanas en menos de 30 minutos.
                elif r < 0.0011:
                    tarjeta_f = nueva_tarjeta()
                    c1, c2 = random.sample(list(tiendas_por_ciudad.keys()), 2)
                    t1 = random.choice(tiendas_por_ciudad[c1])
                    t2 = random.choice(tiendas_por_ciudad[c2])
                    inicio = dia + timedelta(hours=random.randint(10, 20), minutes=random.randint(0, 30))
                    w.writerow(fila(inicio, t1, random.choice(productos), 1, "TARJETA_CREDITO", tarjeta_f, "APROBADO"))
                    w.writerow(fila(inicio + timedelta(minutes=random.randint(3, 25)), t2,
                                    random.choice(productos), 1, "TARJETA_CREDITO", tarjeta_f, "APROBADO"))
                    inyectadas["viaje_imposible"] += 1

    ruta = os.path.join(args.salida, "ventas.csv")
    print("Dataset generado en: %s" % os.path.abspath(args.salida))
    print("  tiendas.csv   : %d filas" % len(tiendas))
    print("  productos.csv : %d filas" % len(productos))
    print("  ventas.csv    : %d filas (%.1f MB)" % (contador, os.path.getsize(ruta) / 1e6))
    print("  casos sospechosos inyectados: %s" % inyectadas)


if __name__ == "__main__":
    main()
