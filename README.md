# k8s-crud-lab — CRUD con 5 microservicios en Kubernetes

Laboratorio para el clúster `k8s-oaxaca` (kubeadm v1.37.3, containerd 2.4.2, Calico):

| Nodo | IP | Rol |
|---|---|---|
| k8s-master-oaxaca | 192.168.56.10 | Control Plane |
| k8s-worker1-oaxaca | 192.168.56.11 | Worker (aquí vive el volumen de PostgreSQL) |
| k8s-worker2-oaxaca | 192.168.56.12 | Worker |

## Arquitectura

```
 Navegador (tu PC)
     │  http://192.168.56.11:30080   (NodePort del frontend)
     ▼
 ┌──────────────┐  /api/*   ┌──────────────┐
 │  frontend    │──────────▶│ api-gateway  │  Service ClusterIP :8080
 │ nginx :8080  │           └──────┬───────┘
 └──────────────┘    /users │ /products │ /orders   (DNS interno de Kubernetes)
                ┌───────────┼───────────┬────────────────┐
                ▼           ▼           ▼                │
        users-service  products-service  orders-service  │  ClusterIP :3000 c/u
                └───────────┼───────────┘  (orders consulta a users y products)
                            ▼
                     postgres :5432  (ClusterIP, nunca expuesto fuera del clúster)
                            │
                     PVC postgres-data ──▶ PV local en worker1 (/mnt/data/postgres)
```

| # | Microservicio | Tecnología | Puerto | Responsabilidad |
|---|---|---|---|---|
| 1 | frontend | nginx (no root) + `index.html` | 8080 | Interfaz CRUD; reenvía `/api/` al gateway |
| 2 | api-gateway | Node.js 24 + Express 5 | 8080 | Punto de entrada REST, enruta a los servicios |
| 3 | users-service | Node.js 24 + Express 5 + pg | 3000 | CRUD de usuarios |
| 4 | products-service | Node.js 24 + Express 5 + pg | 3000 | CRUD de productos |
| 5 | orders-service | Node.js 24 + Express 5 + pg | 3000 | CRUD de pedidos |
| — | postgres | PostgreSQL 18 | 5432 | Base de datos `crud_db` (tablas users, products, orders) |

### Decisiones de diseño
- **Una base de datos, tablas por dominio.** Más sencillo para aprender; cada servicio solo toca su tabla. `orders-service` valida usuario y producto llamando a los otros servicios por HTTP (no lee sus tablas).
- **Comunicación interna por DNS de Kubernetes:** `http://users-service:3000`, `postgres:5432`, etc. Nombre completo: `<service>.crud-lab.svc.cluster.local`.
- **Imágenes locales sin registro:** se construyen con Docker en Windows, se exportan con `docker save` y se importan en containerd de cada nodo (`ctr -n k8s.io images import`). Etiquetas versionadas (`crud-lab/<servicio>:1.0.0`), nunca `latest`.
- **Almacenamiento:** el clúster no tiene StorageClass, así que se crea un PersistentVolume `local` fijo en worker1 y un PVC que se enlaza a él. El Pod de PostgreSQL siempre se programa en ese nodo.
- **Exposición:** solo el frontend sale del clúster (NodePort 30080). PostgreSQL y los servicios internos son `ClusterIP`. El clúster no tiene controlador Ingress; se decide en la Fase 5.
- **Producción en pequeño:** contenedores sin root, readiness/liveness probes, requests/limits, credenciales en Secret, configuración en ConfigMap.

## Estructura

```
k8s-crud-lab/
├── frontend/            index.html, nginx.conf, Dockerfile
├── api-gateway/         src/, Dockerfile
├── users-service/       src/, Dockerfile
├── products-service/    src/, Dockerfile
├── orders-service/      src/, Dockerfile
├── database/            init.sql
├── kubernetes/
│   ├── namespace.yaml, configmap.yaml, secret.yaml
│   ├── storage/         PersistentVolume, PersistentVolumeClaim
│   ├── database/        Deployment + Service de PostgreSQL
│   ├── deployments/     Deployments de los 5 microservicios
│   ├── services/        Services de los 5 microservicios
│   └── ingress/         Ingress (si se instala un controlador)
└── README.md
```

## Fases

| Fase | Contenido | Estado |
|---|---|---|
| 1 | Estructura del proyecto | ✅ |
| 2 | Microservicios (código) — probado local: `bash prueba-api.sh` 21/21 | ✅ |
| 3 | Base de datos y tablas — PostgreSQL 18.7 en worker1, PV/PVC Bound, usuario crud_app | ✅ |
| 4 | Dockerfiles e imágenes — 5 imágenes `1.0.0` cargadas en containerd de los 3 nodos | ✅ |
| 5 | Manifiestos Kubernetes — validados con dry-run del servidor y Pod Security restricted | ✅ |
| 6 | Despliegue con Argo CD (GitOps) — Synced/Healthy, 21/21 por NodePort 30080 | ✅ |
| 7 | Pruebas del CRUD en navegador | pendiente |
| 8 | Persistencia y recuperación ante fallos | pendiente |

## Imágenes Docker

| Imagen | Base | Usuario | Puerto |
|---|---|---|---|
| `lab.local/crud-lab/frontend:1.0.0` | nginxinc/nginx-unprivileged:1.30.6-alpine | 101 | 8080 |
| `lab.local/crud-lab/api-gateway:1.0.0` | node:24.22.1-alpine (2 etapas) | 1000 | 8080 |
| `lab.local/crud-lab/users-service:1.0.0` | node:24.22.1-alpine (2 etapas) | 1000 | 3000 |
| `lab.local/crud-lab/products-service:1.0.0` | node:24.22.1-alpine (2 etapas) | 1000 | 3000 |
| `lab.local/crud-lab/orders-service:1.0.0` | node:24.22.1-alpine (2 etapas) | 1000 | 3000 |

El prefijo `lab.local/` no existe en Internet: si una imagen faltara en un nodo, Kubernetes no puede
descargar por error una imagen ajena de Docker Hub. Las imágenes no tienen etiqueta `latest`.

### Construir (en la PC, Git Bash)
```bash
bash construir-imagenes.sh 1.0.0      # docker build x5 + docker save -> build/crud-lab-images-1.0.0.tar
```

### Cargar en el clúster (sin registro de imágenes)
```bash
bash cargar-imagenes-cluster.sh 1.0.0 # scp del .tar a cada nodo + ctr -n k8s.io images import
ssh k8s-worker1-oaxaca "sudo crictl images | grep crud-lab"   # verificar
```
Kubernetes usa **containerd**, no Docker: tiene su propio almacén de imágenes y las de Kubernetes
viven en el namespace `k8s.io`. Por eso se importan con `ctr -n k8s.io` y se ven con `crictl`.
En los Deployments se usa `imagePullPolicy: Never` (la imagen debe existir en el nodo).

### Nueva versión
Cambia el código → `bash construir-imagenes.sh 1.0.1` → `bash cargar-imagenes-cluster.sh 1.0.1` →
actualiza la etiqueta en el Deployment. Nunca reutilices una etiqueta con contenido distinto.

> Nota del entorno: VirtualBox corre sobre Hyper-V en este equipo y las VMs sufren congelamientos
> ocasionales (`dmesg | grep "soft lockup"`). Si un Pod reinicia sin motivo aparente, revisa eso primero.
