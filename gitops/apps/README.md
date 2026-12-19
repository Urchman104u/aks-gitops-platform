# gitops/apps: services delivered by CI

Each folder here is an environment of a service that a delivery pipeline
promotes into (the shared Azure Pipelines template's Promote stage):

```
gitops/apps/<service>/sandbox/<branch>/   ->  namespace <service>-<branch>   (ApplicationSet apps-sandbox)
gitops/apps/<service>/prod/               ->  namespace <service>-prod       (ApplicationSet apps-prod)
```

Every environment folder holds three files:

| File | Owned by | Purpose |
|---|---|---|
| `kustomization.yaml` | platform (reviewed PR) | Pulls the app's `deploy/base` **at a release tag**, sets the namespace and hostname |
| `namespace.yaml` | platform | Pod Security `restricted`, opt-in label for the shared Gateway |
| `deployment.yaml` | **the pipeline** | Only the image. Promote rewrites it to `<acr>.azurecr.io/<service>@sha256:<digest>` |

`gitops/workloads/` is different: platform-owned samples that people edit by hand.

Onboarding a new service: `docs/RUNBOOK.md`, section "Onboard an app".
