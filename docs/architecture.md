# Sơ đồ kiến trúc

## Luồng CI/CD GitOps

```mermaid
flowchart LR
  dev([Developer]) -->|PR| web[(product-web)]
  web -->|push/PR| ci[GitHub Actions<br/>ruff, pytest, build,<br/>smoke, Trivy]
  ci -->|push :SHA| hub[(Docker Hub)]
  ci -->|commit image tag<br/>deploy key| stg[overlays/staging<br/>product-gitops]
  ci -->|mở PR promote<br/>cùng digest| pr{{PR promote}}
  rm([Release Manager]) -->|approve + merge| pr
  pr --> prod[overlays/production<br/>product-gitops]

  subgraph cluster[K3s cluster]
    argo[Argo CD<br/>poll Git 60s]
    nsS[ns product-staging<br/>web x2 + postgres]
    nsP[ns product-prod<br/>Rollout canary x2 + postgres]
    kyv[Kyverno<br/>chặn latest, thiếu limits, image chưa ký]
  end

  stg -. pull .-> argo
  prod -. pull .-> argo
  argo -->|auto sync + self heal| nsS
  argo -->|auto sync khi merge| nsP
  kyv -. kiểm tra Pod .-> nsS
  kyv -. kiểm tra Pod .-> nsP
  hub -. pull image .-> nsS
  hub -. pull image .-> nsP
  argo -->|notifications| discord([Discord])
```

CI không có credential của cluster. Cluster tự kéo trạng thái từ Git (pull model).
Test hoặc Trivy lỗi thì CI dừng: không có image mới, repo GitOps giữ nguyên.

## Bố trí node

```mermaid
flowchart TB
  subgraph M1[M1 · k3s-server]
    cp[Control plane]
    argocd[Argo CD]
  end
  subgraph M2[M2 · k3s-worker-01<br/>product/app=true, product/db=true]
    w1[web pod staging/prod]
    pg[postgres staging + prod<br/>PVC local-path]
  end
  subgraph M3[M3 · k3s-worker-02<br/>product/app=true]
    w2[web pod staging/prod]
  end
  M1 --- M2
  M1 --- M3
```

Mỗi môi trường có 2 web pod, rải trên 2 worker bằng topology spread. Postgres chạy 1 instance trên worker-01.
