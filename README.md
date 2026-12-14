# devops-infra

Kubernetes infrastructure for the **Slow Road Armenia** app + PostgreSQL on AWS EKS.
Terraform provisions the VPC, the cluster and Argo CD; Argo CD then deploys the
`charts/slowroad` Helm chart from this repository.

## Platform

| Decision | Choice |
| --- | --- |
| Kubernetes | Amazon EKS with an EKS managed node group of EC2 instances (two `m7i-flex.large`) |
| Region | `eu-north-1` (Stockholm) |
| Environments | One. The `devops-infra` cluster is the only environment; there is no separate staging |
| GitOps branch | Argo CD tracks `main`. Changes merged to `main` are synced to the cluster |
| Budget | $300 per month |

Approximate on-demand cost while the cluster runs around the clock:

| Item | ~USD / month |
| --- | --- |
| EKS control plane ($0.10/h) | 73 |
| 2 × `m7i-flex.large` nodes | 130 |
| NAT gateway + its public IPv4 address (before data processing) | 38 |
| EBS (node root volumes + 5Gi database volume) | 5 |
| **Total** | **~246** |

Run `terraform destroy` when the cluster is not needed; the S3 state bucket is the only
thing left behind and costs cents.

## Layout

```
terraform/bootstrap/              One-time setup: S3 bucket for Terraform remote state
terraform/aws/                    The EKS environment (state in S3)
├── vpc.tf                        VPC 10.0.0.0/16, 2 AZs, public + private subnets, single NAT
├── eks.tf                        EKS cluster, managed node group, EBS CSI driver,
│                                 default gp3 StorageClass
├── main.tf                       slowroad Namespace + slowroad-app Secret (admin credentials)
│                                 + Argo CD release + slowroad Argo CD Application
├── providers.tf                  aws + kubernetes + helm providers
└── variables.tf                  Inputs (region, cluster name, admin credentials, ...)
charts/slowroad/                  Helm chart for the app and its database
├── templates/app/                Deployment + Service
├── templates/postgres/           StatefulSet + headless Service + credentials Secret
│                                 + db-init ConfigMap (citext extension)
├── values.yaml                   Defaults
├── values-aws.yaml               EKS overrides (used by Argo CD)
└── values-local.yaml             Overrides for a local cluster
.github/workflows/terraform.yml   CI: terraform fmt + validate
docs/images/                      Screenshots used in this README
```

## Requirements

- An AWS account with credentials configured for the CLI
- terraform (>= 1.10)
- aws CLI
- kubectl
- helm (only for installing the chart by hand)

## Setup

### 1. Remote state (once per account)

```bash
terraform -chdir=terraform/bootstrap init
terraform -chdir=terraform/bootstrap apply
```

This creates the versioned, private `telman-devops-infra-tfstate` S3 bucket in
`eu-north-1`. The bucket has `prevent_destroy` set. The bootstrap's own state stays local.

### 2. Admin credentials

Admin credentials for the app come from `terraform/aws/terraform.tfvars`, which is
gitignored:

```hcl
admin_email    = "..."
admin_password = "..."
```

## Usage

```bash
terraform -chdir=terraform/aws init
terraform -chdir=terraform/aws apply
```

Terraform:

1. creates the VPC and the `devops-infra` EKS cluster (Kubernetes 1.35, two
   `m7i-flex.large` nodes in private subnets),
2. installs the EBS CSI driver and makes `gp3` the default StorageClass,
3. creates the `slowroad` namespace and the `slowroad-app` Secret,
4. installs Argo CD into the `argocd` namespace, along with the `slowroad` Application
   that syncs `charts/slowroad` with `values-aws.yaml`.

Connect kubectl and check the app:

```bash
aws eks update-kubeconfig --region eu-north-1 --name devops-infra
kubectl -n slowroad get pods
kubectl -n slowroad port-forward svc/slowroad 8084:80     # http://localhost:8084
```

Argo CD UI:

```bash
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath="{.data.password}" | base64 -d; echo
kubectl -n argocd port-forward svc/argocd-server 8085:443  # https://localhost:8085, user admin
```

To install the chart by hand on another cluster (bypassing Argo CD), first create the
`slowroad` namespace and the `slowroad-app` Secret, then run:

```bash
helm install slowroad charts/slowroad -n slowroad -f charts/slowroad/values-local.yaml
```

Teardown:

```bash
terraform -chdir=terraform/aws destroy
```

## Components

| Workload | Image | Notes |
| --- | --- | --- |
| `db` (StatefulSet) | `postgres:15-alpine` | Headless Service on 5432, volume from a `volumeClaimTemplate` (1Gi by default, 5Gi gp3 on AWS), `pg_isready` startup/readiness/liveness probes, `db-init` ConfigMap mounted at `/docker-entrypoint-initdb.d` to enable the `citext` extension |
| `slowroad` (Deployment) | `ghcr.io/telmanarm/slowroad-armenia:latest` | Single replica on container port 8080, exposed by the `slowroad` Service on port 80. Connection string built from the `db-credentials` Secret; admin login from the `slowroad-app` Secret; HTTP probes on `/` |

## GitOps

The `slowroad` Application is defined in `terraform/aws/main.tf`. It points Argo CD at
this repository (`main` branch, `charts/slowroad`, `values-aws.yaml`) with `prune` and
`selfHeal` enabled. Once the cluster is up, Argo CD applies chart changes pushed to `main`
automatically.

<img src="docs/images/ArgoCD.png" width="900" alt="Argo CD resource tree for the slowroad Application: Healthy and Synced, showing the slowroad namespace, db-init ConfigMap, db-credentials Secret, both Services, the slowroad Deployment with its ReplicaSet and pod, and the db StatefulSet with its pod and data-db-0 PVC">

*The `slowroad` Application after a sync.*

## CI

`.github/workflows/terraform.yml` runs `terraform fmt -check` and `terraform validate` on
`terraform/aws` and `terraform/bootstrap` for pull requests to `main`, for pushes to `main`
that touch `terraform/**`, and on manual dispatch. It does not run `plan` or `apply`.

## Notes

- The Postgres password is a plaintext Helm value (`change-me` in `values-aws.yaml`).
  Replace it with a sealed/SOPS-encrypted secret or an external secret store before any
  shared environment.
- The `slowroad` namespace and the `slowroad-app` Secret are managed by Terraform, so they
  are not part of the chart and Argo CD does not manage them.
- Terraform state in S3 holds `admin_password` in plaintext. The bucket is private and
  encrypted, but access to it should be limited.
- The app is reachable only through `port-forward`; there is no Ingress or LoadBalancer yet.
- `RunMigrations=true` is set on the app container; it only has an effect if the application
  itself runs migrations on startup.
- `init.sql` runs only on first boot, when the postgres entrypoint initialises an empty data
  directory. On a volume that already exists the extension is not added, so delete the `db`
  PVC (or enable `citext` by hand once) to pick it up.
