# Módulo 1 · Red Virtual Segmentada

Diseño de red del prototipo. El detalle completo, con los diagramas de topología, flujo de datos y su equivalente en AWS, está en [`docs/arquitectura/`](../docs/arquitectura/README.md).

| Zona | Implementación en el prototipo | Equivalente en AWS |
|---|---|---|
| Borde | Ingress NGINX (namespace `ingress-nginx`), único punto de entrada por el puerto 8088 | Application Load Balancer + AWS WAF |
| Subred pública | Namespace `publica`: front `web` y API gateway | Subred pública de la VPC |
| Subred privada (aplicación) | Namespace `privada`, capa `api`: `catalogo`, `carrito`, `pagos` | Subred privada con EKS |
| Subred privada (datos) | Namespace `privada`, capa `datos`: PostgreSQL, Redis y objetos S3 | Subred privada con RDS y ElastiCache; S3 por VPC endpoint |
| Firewall | `k8s/40-networkpolicies.yaml`: denegar todo por defecto y abrir solo internet → ingress → web → APIs → datos | Security Groups y Network ACL |

La prueba 9 de `scripts/verificar.ps1` comprueba que los flujos permitidos responden y que los no permitidos quedan bloqueados.
