# RetailAndino S.A.C. · Proyecto Final de Servicios Cloud

Prototipo híbrido/cloud que corre **todo en local, en una sola carpeta**:

- un clúster **Kubernetes** de 3 nodos (kind sobre Docker Desktop) con la tienda online separada en microservicios, bases de datos SQL y NoSQL, almacenamiento de objetos compatible con S3, balanceador de entrada y red segmentada en zona pública y privada;
- un clúster **Apache Spark** (1 Master + 2 Workers) que procesa las ventas del año;
- **monitoreo** con Prometheus y Grafana;
- **autoescalado, prueba de carga y prueba de caída**;

Cualquier persona con Windows 10/11 puede levantarlo siguiendo la **Guía paso a paso** de abajo. Cada paso es un solo comando de PowerShell y deja su evidencia en la carpeta `evidencias\`.

## Arquitectura

```
                 http://localhost:8088
                          │
   ┌──────────────────────┼───────────────────────────────────────────────┐
   │ Clúster kind "retailandino"  (control-plane + worker + worker2)     │
   │                      ▼                                               │
   │  ingress-nginx   [Ingress NGINX]  ← balanceador de entrada (capa 7)  │
   │                      │                                               │
   │  ZONA PÚBLICA   ┌────▼─────┐                                         │
   │  ns: publica    │ web x2   │  front + API gateway (nginx)            │
   │                 └────┬─────┘                                         │
   │ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─│─ NetworkPolicies ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ │
   │  ZONA PRIVADA        ▼                                               │
   │  ns: privada   catalogo x2 ◄── carrito x2 ◄── pagos x2   (capa: api) │
   │                    │              │           │     │                │
   │                    ▼              ▼           ▼     ▼                │
   │               PostgreSQL        Redis    PostgreSQL  Objetos S3      │
   │               (SQL, bloques)   (NoSQL)              (SeaweedFS)      │
   └──────────────────────────────────────────────────────────────────────┘
```

| Componente | Tecnología | Tipo de almacenamiento / rol |
|---|---|---|
| `web` | nginx (no root) | Front de la tienda y API gateway; única puerta desde la zona pública |
| `catalogo` | Python FastAPI | Productos y precios → PostgreSQL |
| `carrito` | Python FastAPI | Carritos por usuario → Redis (NoSQL clave-valor) |
| `pagos` | Python FastAPI | Cobra el carrito → PostgreSQL + comprobante JSON en objetos |
| `postgres` | PostgreSQL 16 | Base SQL sobre volumen persistente (almacenamiento en **bloques**) |
| `redis` | Redis 7.4 | Base **NoSQL** en memoria |
| `objetos` | SeaweedFS (API S3) | Almacenamiento de **objetos**, equivalente local de Amazon S3 |

Aparte, el **Módulo 3 (Big Data)** levanta un clúster **Apache Spark 3.5.3** (1 Master + 2 Workers + History Server) con Docker Compose, en la carpeta `spark/`. Procesa el lote anual de ventas (~500 mil transacciones) y detecta pagos sospechosos.

Cada microservicio expone `/metrics` (Prometheus), `/salud/vivo` y `/salud/listo`, y responde con la cabecera `X-Atendido-Por` (nombre del pod) para mostrar el balanceo.

## Cómo cumple los requisitos

| Requisito | Dónde está |
|---|---|
| Servicios empaquetados en contenedores Docker | `servicios/*/Dockerfile` (4 imágenes) |
| Cuota explícita de **CPU y RAM** | `resources.requests/limits` en cada contenedor (`k8s/1*.yaml`, `k8s/2*.yaml`, `k8s/30-web.yaml`) y `ResourceQuota` por zona (`k8s/01-cuotas.yaml`) |
| Cuota de **almacenamiento** | `ephemeral-storage` por contenedor, `requests.storage` y número de PVC en la `ResourceQuota`, `LimitRange` de PVC |
| Cuota de **red** | `NetworkPolicy` (`k8s/40-networkpolicies.yaml`): solo los puertos y orígenes permitidos |
| Orquestación con Deployments y réplicas | 2 réplicas de `web`, `catalogo`, `carrito` y `pagos`, repartidas entre los 2 workers |
| Balanceo de carga | Ingress NGINX (entrada) + Services `ClusterIP` (entre réplicas) |
| Recuperación automática | `livenessProbe`, `readinessProbe`, `startupProbe`; tolerancia de 20 s para reprogramar pods si cae un nodo |
| Procesamiento distribuido (Módulo 3) | `spark/`: clúster Spark en Docker Compose, job PySpark con DAG auditable |
| Monitoreo (Módulo 4A) | `monitoreo/`: Prometheus, Grafana, alertas |
| Escalado y tolerancia a fallos (Módulo 4B) | `pruebas/` y `scripts/escalado*.ps1`, `prueba-*.ps1` |
| Subred pública / privada (Módulo 1) | namespaces `publica` y `privada` + NetworkPolicies con "denegar todo" por defecto |
| Almacenamiento objetos / bloques / SQL / NoSQL (Módulo 1) | SeaweedFS S3 / PVC / PostgreSQL / Redis |

## Requisitos

| Qué | Para qué | Cómo instalarlo |
|---|---|---|
| Windows 10/11 con **WSL 2** | Lo necesita Docker Desktop | `wsl --install` (PowerShell como administrador) y reiniciar |
| **Docker Desktop** | Corre todos los contenedores (Kubernetes, Spark, k6) | `winget install Docker.DockerDesktop` |
| **kind** 0.24 o superior | Crea el clúster Kubernetes dentro de Docker | `winget install Kubernetes.kind` |
| **kubectl** | Maneja el clúster | `winget install Kubernetes.kubectl` |
| RAM para Docker | **6 GB** mínimo; **8 GB** para tener Kubernetes y Spark encendidos a la vez | Docker Desktop > Settings > Resources (con WSL 2: archivo `%UserProfile%\.wslconfig` con `memory=8GB`) |
| Disco libre | Imágenes y datos | Unos 10 GB |
| Puertos libres | 8088 (tienda, Grafana, Prometheus), 8080, 7077, 4040 y 18080 (Spark) | Ver "Problemas comunes" |

**No hace falta instalar** Python, Java, Spark, PostgreSQL, Redis ni k6: todo viene en imágenes de Docker que se descargan solas la primera vez (se necesita internet solo esa vez).

Después de instalar kind y kubectl, **cierra y vuelve a abrir PowerShell** para que los reconozca.

## Guía paso a paso

Abre **PowerShell** (no hace falta que sea como administrador) y entra a la carpeta del proyecto. Todos los comandos se ejecutan **desde la carpeta raíz** `proyecto-retailandino`:

```powershell
cd "C:\ruta\donde\copiaste\proyecto-retailandino"
```

> `-ExecutionPolicy Bypass` permite ejecutar los scripts del proyecto sin cambiar la configuración de seguridad de Windows. Si prefieres escribir menos, ejecuta una vez `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned` y luego basta con `.\scripts\levantar.ps1`.

### Paso 0 · Revisar que la PC esté lista (1 min)

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\requisitos.ps1
```

**Qué deberías ver:** una lista de `[OK]` (Docker encendido, RAM, kind, kubectl, puertos) y al final "Todo listo". Si sale `[FALTA]`, el mismo script dice el comando para arreglarlo.

### Paso 1 · Levantar la tienda en Kubernetes (5 a 10 min la primera vez)

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\levantar.ps1
```

Crea el clúster (1 control-plane + 2 workers), instala el Ingress NGINX, construye las 4 imágenes de los microservicios y despliega bases de datos y APIs.

**Qué deberías ver:** 7 pasos en celeste y al final la URL de la tienda. Abre **http://localhost:8088**: aparece la tienda con productos y el recuadro "¿Qué pod me atendió?", que cambia al recargar (balanceo entre réplicas).

### Paso 2 · Verificar la plataforma y la red (2 min)

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\verificar.ps1
```

**Qué deberías ver:** nodos `Ready`, pods repartidos entre `retailandino-worker` y `retailandino-worker2`, cuotas, NetworkPolicies, pruebas de segmentación (`OK` en lo permitido y en lo bloqueado), una compra completa con pago APROBADO y un pod borrado que Kubernetes recrea solo.
**Evidencia:** `evidencias\verificacion_<fecha>.txt`.

### Paso 3 · Monitoreo con Prometheus y Grafana (3 min)

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\monitoreo.ps1
powershell -ExecutionPolicy Bypass -File .\scripts\trafico.ps1      # simula clientes 2 min para que los gráficos se muevan
```

**Qué deberías ver:**
- Grafana en **http://127.0.0.1:8088/grafana/** con el dashboard "RetailAndino · Tienda online" (para ver no pide usuario; para editar: `admin` / `RetailAndino2026`).
- Prometheus en **http://127.0.0.1:8088/prometheus/targets**: todos los targets en `UP`. En *Alerts*, las 5 reglas de alerta.

**Evidencia:** `evidencias\monitoreo_<fecha>.txt`. Detalle en [monitoreo/README.md](monitoreo/README.md).

### Paso 4 · Activar el autoescalado (1 min, una sola vez)

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\escalado.ps1
```

Activa el HPA (2 a 6 réplicas al 60 % de CPU) para catálogo, carrito y pagos, y deja las bases de datos en el control-plane para que cualquier worker se pueda apagar.

**Qué deberías ver:** `kubectl get hpa -n privada` con 3 HPA y `TARGETS` con un porcentaje (si dice `<unknown>`, espera 1 minuto: metrics-server aún está juntando datos).

### Paso 5 · Prueba de carga "Cyber Wow" (9 min; 3 min con `-Corta`)

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\prueba-carga.ps1
```

k6 corre dentro de Docker y simula hasta 80 clientes a la vez. Deja Grafana abierto mientras tanto.

**Qué deberías ver:** cada 10 s la CPU y las réplicas de cada API. Catálogo y carrito suben de 2 hasta 6 réplicas en el pico y bajan solas al terminar; el porcentaje de errores de k6 queda en 0 %.
**Evidencia:** `evidencias\carga_<fecha>.txt`, `carga_hpa_<fecha>.csv` y `k6_<fecha>.txt/.json`.

### Paso 6 · Escalado vertical de la base de datos (1 min)

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\escalado-vertical.ps1
```

**Qué deberías ver:** PostgreSQL pasa a más CPU y RAM **sin reiniciarse** (la columna `RESTARTS` no cambia). Con `-Revertir` vuelve a los valores originales.
**Evidencia:** `evidencias\escalado_vertical_<fecha>.txt`.

### Paso 7 · Prueba de caída (unos 3 min)

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\prueba-caida.ps1
```

Fase A: borra una réplica. Fase B: apaga un worker completo (`docker stop`) y lo vuelve a encender. Una sonda consulta la tienda cada 0,25 s todo el tiempo.

**Qué deberías ver:** los pods del worker apagado se recrean en el otro worker; al final, el tiempo de recuperación de cada fase y la disponibilidad medida por la sonda.
**Evidencia:** `evidencias\caida_<fecha>.txt` y `caida_sonda_<fecha>.csv`. Detalle de los pasos 4 a 7 en [pruebas/README.md](pruebas/README.md).

### Paso 8 · Spark: procesamiento distribuido de ventas (3 a 8 min)

Spark es independiente de Kubernetes. Si Docker tiene menos de 8 GB de RAM, apaga antes el clúster de la tienda con `.\scripts\bajar.ps1`.

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\spark.ps1
```

Levanta Spark (1 Master + 2 Workers + History Server), genera el dataset (~500 mil ventas, solo la primera vez) y ejecuta el job con `spark-submit`.

**Qué deberías ver:**
- "OK: 2 workers registrados" y, en **http://localhost:8080**, 2 Workers `ALIVE`.
- Mientras corre, la Spark UI en **http://localhost:4040**: pestañas *Jobs*, *Stages* (DAG), *SQL* y *Executors* (2 executors).
- Al final: "Executors activos: 2" y "Tiempo total del job". La UI queda abierta 5 min para las capturas (`-Pausa 0` para no esperar).
- Después, el DAG sigue disponible en **http://localhost:18080** (History Server).

**Evidencia:** `evidencias\spark_job_<fecha>.txt` y los 5 resultados en `spark\salida\`. Detalle en [spark/README.md](spark/README.md).

### Paso 9 · Apagar todo

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\bajar.ps1           # borra el clúster kind y apaga Spark
powershell -ExecutionPolicy Bypass -File .\scripts\spark.ps1 -Apagar   # (solo Spark)
```

Las imágenes y las evidencias se conservan, así que la próxima vez todo levanta más rápido. Si cambias código de los servicios: `.\scripts\levantar.ps1 -Reconstruir`.

## Resumen de scripts

| Orden | Script | Módulo | Qué hace | Evidencia en `evidencias\` |
|---|---|---|---|---|
| 0 | `requisitos.ps1` | | Revisa Docker, RAM, kind, kubectl y puertos | |
| 1 | `levantar.ps1` | 1 y 2 | Clúster, imágenes y despliegue de la tienda | |
| 2 | `verificar.ps1` | 1 y 2 | Nodos, cuotas, red, compra, autorrecuperación | `verificacion_*.txt` |
| 3 | `monitoreo.ps1` / `trafico.ps1` | 4A | Prometheus + Grafana / clientes simulados | `monitoreo_*.txt` |
| 4 | `escalado.ps1` | 4B | HPA 2-6 réplicas | |
| 5 | `prueba-carga.ps1` | 4B | Cyber Wow con k6 | `carga_*`, `k6_*` |
| 6 | `escalado-vertical.ps1` | 4B | Más CPU/RAM a PostgreSQL en caliente | `escalado_vertical_*.txt` |
| 7 | `prueba-caida.ps1` | 4B | Caída de pod y de nodo | `caida_*` |
| 8 | `spark.ps1` | 3 | Clúster Spark + job PySpark | `spark_job_*.txt` |
| 9 | `bajar.ps1` | | Apaga y borra todo | |

## Comandos útiles para la demo

```powershell
kubectl get nodes                                   # 1 control-plane + 2 workers
kubectl get pods -n privada -o wide                 # réplicas repartidas entre nodos
kubectl get networkpolicy -A                        # firewall entre zonas
kubectl describe resourcequota -n privada           # cuotas en uso
kubectl get hpa -n privada -w                       # réplicas subiendo durante la carga

# Borrar una réplica y ver cómo Kubernetes la recrea sola
kubectl delete pod -n privada -l app=carrito --wait=false
kubectl get pods -n privada -l app=carrito -w

# Apagar un nodo completo (simula la caída de un servidor) y volver a encenderlo
docker stop retailandino-worker2
kubectl get pods -n privada -o wide -w              # en ~1 minuto los pods pasan al otro worker
docker start retailandino-worker2

# Spark
docker ps --filter name=spark                       # 4 contenedores de Spark
```

## Estructura del proyecto

```
proyecto-retailandino/
├── README.md                  Esta guía
├── kind/cluster.yaml          Clúster local: 1 control-plane + 2 workers, puerto 8088
├── plataforma/                Ingress NGINX para kind (v1.13.3, copiado del proyecto oficial)
├── k8s/                       Manifiestos de la aplicación (se aplican en orden numérico)
│   ├── 00-namespaces.yaml       zonas publica / privada
│   ├── 01-cuotas.yaml           ResourceQuota + LimitRange
│   ├── 02-secretos.yaml         credenciales de laboratorio
│   ├── 10-postgres.yaml  11-redis.yaml  12-objetos.yaml
│   ├── 20-catalogo.yaml  21-carrito.yaml  22-pagos.yaml
│   ├── 30-web.yaml  31-ingress.yaml
│   └── 40-networkpolicies.yaml
├── servicios/                 Código y Dockerfiles (comun/, catalogo/, carrito/, pagos/, web/)
├── red/                       Módulo 1: resumen de la red segmentada
├── spark/                     Módulo 3: docker-compose.yml, datos/generar_dataset.py, jobs/procesar_ventas.py
├── monitoreo/                 Módulo 4A: Prometheus, Grafana, metrics-server (kubectl apply -k monitoreo)
├── pruebas/                   Módulo 4B: hpa.yaml y carga-cyberwow.js (k6)
├── scripts/                   Los scripts .ps1 de la tabla de arriba
├── evidencias/                Se crea al ejecutar: salidas de todas las pruebas
```

## Problemas comunes

| Síntoma | Causa y solución |
|---|---|
| `no se puede cargar el archivo ... la ejecución de scripts está deshabilitada` | Usa `powershell -ExecutionPolicy Bypass -File ...` como en la guía. |
| `docker: error during connect` o "Docker no responde" | Docker Desktop está apagado. Ábrelo y espera "Engine running". |
| `kind` o `kubectl` "no se reconoce como nombre de un cmdlet" | Cierra y abre PowerShell después de instalarlos con winget. |
| `kind load docker-image` falla | El script ya reintenta con `docker save` + `kind load image-archive`. |
| Puerto 8088 ocupado | Cambia `hostPort` en `kind/cluster.yaml`, ejecuta `bajar.ps1` y vuelve a levantar. Puertos reservados por Hyper-V: `netsh int ipv4 show excludedportrange protocol=tcp`. |
| Puerto 8080 ocupado (Spark) | Cierra el programa que lo usa (otro servidor web, Jenkins, Tomcat) o cambia `"8080:8080"` por `"8090:8080"` en `spark/docker-compose.yml`. |
| Pods en `Pending` | Falta RAM en Docker Desktop. Revisa con `kubectl describe pod <nombre> -n privada`. |
| Spark dice "solo 1 worker registrado" o el job se queda en `WAITING` | Falta RAM. Apaga la tienda con `bajar.ps1` o sube la RAM de Docker a 8 GB. |
| `Conflict. The container name "/spark-master" is already in use` | Hay un Spark de otra carpeta. `spark.ps1` lo quita solo; a mano: `docker rm -f spark-master spark-worker-1 spark-worker-2 spark-history`. |
| Si las NetworkPolicies no bloquean (la prueba 9 de `verificar.ps1` sale `XX`) | kind antiguo. `winget upgrade Kubernetes.kind` (0.24 o más), `bajar.ps1` y volver a levantar. |
| `TARGETS <unknown>` en el HPA | metrics-server tarda 1 o 2 minutos en tener datos después de `monitoreo.ps1`. |

Las credenciales de `k8s/02-secretos.yaml` y de Grafana son de laboratorio. En una nube real irían en un gestor de secretos (AWS Secrets Manager).
