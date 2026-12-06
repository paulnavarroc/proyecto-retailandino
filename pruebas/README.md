# Módulo 4B · Escalabilidad y Tolerancia a Fallos

Políticas de escalado horizontal y vertical, prueba de carga "Cyber Wow" y prueba controlada de caída de un nodo. Todo deja evidencias en `evidencias\` y se ve en vivo en Grafana (http://127.0.0.1:8088/grafana/d/retailandino).

## Orden de ejecución

Con el clúster y el monitoreo arriba (`levantar.ps1` y `monitoreo.ps1`):

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\escalado.ps1            # 1. activa el HPA (una sola vez)
powershell -ExecutionPolicy Bypass -File .\scripts\prueba-carga.ps1        # 2. Cyber Wow (~9 min; -Corta = ~3 min)
powershell -ExecutionPolicy Bypass -File .\scripts\escalado-vertical.ps1   # 3. más CPU/RAM a PostgreSQL sin reiniciarlo
powershell -ExecutionPolicy Bypass -File .\scripts\prueba-caida.ps1        # 4. borra un pod y apaga un worker
```

## 1. Escalado horizontal (HPA) · `pruebas/hpa.yaml`

| | catalogo | carrito | pagos |
|---|---|---|---|
| Réplicas mínimas / máximas | 2 / 6 | 2 / 6 | 2 / 6 |
| Métrica | CPU promedio > 60 % de lo solicitado (100m) | igual | igual |

- **Subida rápida:** sin ventana de espera; puede duplicar réplicas cada 15 s. Un pico de Cyber Wow no avisa.
- **Bajada prudente:** espera 60 s de calma y quita 1 réplica cada 30 s, para no "rebotar". Por defecto Kubernetes espera 300 s; se acortó para que se vea en la demo.
- Las cuotas de `privada` se ampliaron (`k8s/01-cuotas.yaml`: 12 núcleos y 8 GiB de límite) para que quepan 3 APIs × 6 réplicas.
- `escalado.ps1` también mueve PostgreSQL, Redis y el almacenamiento de objetos al **control-plane**. Sus volúmenes son locales al nodo, así que si vivieran en un worker, apagar ese worker dejaría la tienda sin base de datos. Con esto los 2 workers quedan **sin estado** y cualquiera se puede apagar.

**Qué se espera ver:** en la prueba de carga, `catalogo` y `carrito` suben de 2 a 4-6 réplicas (en un ensayo con 80 clientes cada uno pedía unas 3 veces su CPU solicitada). `pagos` casi no usa CPU y se queda en 2: el HPA solo escala lo que lo necesita. Al terminar el pico, las réplicas bajan solas a 2.

## 2. Escalado vertical · `scripts/escalado-vertical.ps1`

Las APIs no guardan estado y escalan **horizontalmente**. La base de datos tiene un solo nodo que escribe en un único disco, así que escala **verticalmente**: más CPU y RAM para el mismo pod.

El script usa el redimensionamiento en caliente de Kubernetes (*in-place pod resize*, estándar desde la 1.33). Lleva `postgres-0` de 1 a 2 núcleos y de 512 MiB a 1 GiB **sin reiniciar el contenedor**: el contador de reinicios y la hora de inicio no cambian, y la tienda sigue respondiendo. Con `-Revertir` vuelve a los valores originales.

En producción esto se automatiza con el **Vertical Pod Autoscaler (VPA)**, que recomienda y aplica requests/limits según el consumo histórico. No se instaló porque, junto a un HPA por CPU sobre los mismos pods, ambos competirían por la misma métrica. La buena práctica es HPA para las APIs y VPA o ajuste manual para la base de datos.

## 3. Prueba de carga Cyber Wow · `pruebas/carga-cyberwow.js` (k6)

k6 corre en un contenedor de Docker conectado a la red de kind, así que no hay que instalar nada. Cada cliente virtual consulta el catálogo, agrega 1 a 3 productos al carrito y el 30 % paga.

| Etapa | Duración | Clientes |
|---|---|---|
| Día normal | 1 min | 10 |
| Arranca el Cyber Wow | 1 min | 10 → 80 |
| Pico sostenido | 3 min | 80 |
| Termina la campaña | 1 min | 80 → 10 |
| Calma (se ve bajar al HPA) | 2 min | 10 |

Objetivos de servicio: menos de 2 % de errores, p95 del catálogo < 800 ms y p95 del pago < 1,5 s. El script muestra cada 10 s la CPU y las réplicas de cada HPA y guarda:
`carga_<fecha>.txt` (todo), `carga_hpa_<fecha>.csv` (réplicas en el tiempo, para graficar en el informe) y `k6_<fecha>.txt/.json` (resultados de k6).

Opciones: `-Pico 120` para más clientes y `-Corta` para un ensayo de ~3 min.

## 4. Prueba controlada de fallo · `scripts/prueba-caida.ps1`

Una **sonda** hace una consulta de catálogo y un agregado al carrito cada 0,25 s durante toda la prueba, y anota cada resultado.

- **Fase A:** se borra una réplica de `carrito`. Kubernetes crea otra y el Service deja de enviarle tráfico a la que se fue.
- **Fase B:** se apaga con `docker stop` el worker que tiene más pods de la tienda: es como desenchufar el servidor. El script mide:
  1. cuándo Kubernetes detecta el nodo caído (~40-50 s, el periodo de gracia del controlador de nodos);
  2. cuándo todas las réplicas vuelven a estar listas en el nodo sano (los pods toleran 20 s un nodo caído antes de ser reprogramados).

  Luego vuelve a encender el nodo y redistribuye las réplicas.
- Al final calcula por fase la **disponibilidad vista por los clientes** y el **corte más largo**.

Nadie interviene a mano: el script solo provoca la falla y observa. Evidencias: `caida_<fecha>.txt` y `caida_sonda_<fecha>.csv`.

**Qué se espera ver:** en la fase A, prácticamente 0 fallas. En la fase B, mientras Kubernetes aún no sabe que el nodo cayó, una parte de las peticiones va a las réplicas muertas y falla. Por eso la disponibilidad baja durante ese tramo, aunque la tienda nunca se cae del todo, porque la otra réplica sigue atendiendo. Ese dato va en las conclusiones, con su mejora: reducir `node-monitor-grace-period`, agregar reintentos en el gateway o usar un service mesh.

## Para la demo en vivo

1. Abrir Grafana en pantalla completa (dashboard RetailAndino, rango "últimos 15 min").
2. `prueba-carga.ps1 -Corta`: se ven subir las réplicas en el panel "Réplicas por Deployment" y en "HPA".
3. `prueba-caida.ps1 -Fase nodo`: se ve caer la disponibilidad, aparece la alerta `NodoCaido` en Prometheus > Alerts y los pods se mudan en "Pods de la tienda por nodo".

## Evidencias para la bitácora

- `kubectl get hpa -n privada` antes, durante y después (está en `carga_<fecha>.txt`)
- Captura de Grafana durante el pico: réplicas subiendo, CPU y latencia
- Resumen de k6 (`k6_<fecha>.txt`) y gráfico de réplicas en el tiempo (`carga_hpa_<fecha>.csv`)
- `escalado_vertical_<fecha>.txt`: recursos antes y después, con 0 reinicios
- `caida_<fecha>.txt`: tiempos de detección y recuperación, y disponibilidad por fase
- Captura de Grafana y de Prometheus > Alerts durante la caída del nodo
