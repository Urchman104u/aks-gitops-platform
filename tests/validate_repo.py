#!/usr/bin/env python3
"""Static checks for the GitOps tree that generic linters cannot do.

yamllint checks YAML style, kubeconform checks each manifest against its
schema. This script checks how the pieces fit together:

  * Argo CD: every Application points at a path, values file and AppProject
    that exist; chart versions are pinned; destinations and source repos are
    allowed by the project; the ApplicationSet generator matches real folders
    and the apps it generates are allowed by their project.
  * Kustomize: every referenced file exists, every file in a kustomize folder
    is referenced (except optional/), replacement targets exist.
  * Workloads: the same rules Kyverno enforces in the cluster (pinned image,
    requests/limits, probes, hardened securityContext) plus Pod Security
    "restricted" basics - so a bad manifest fails in the PR, not at sync.
  * Gateway API: every HTTPRoute attaches to a real Gateway listener whose
    hostname and namespace selector accept it.
  * CI-delivered apps (gitops/apps): each environment folder maps to the
    namespace its ApplicationSet will use, pulls the app's base at a release
    tag, and has an image line the delivery pipeline's Promote stage can
    rewrite (<acr>.azurecr.io/<service>:tag or @sha256:digest).
  * Cross-layer: the Argo CD chart version matches the bootstrap script,
    scripts only read Terraform outputs that exist, and every Terraform
    workload identity has a matching ServiceAccount.

Usage: python tests/validate_repo.py [repo_root]
Exit code 1 if any problem is found. Needs PyYAML.
"""

from __future__ import annotations

import fnmatch
import os
import re
import sys
from dataclasses import dataclass, field

import yaml

REPO_URL = "https://github.com/Urchman104u/aks-gitops-platform.git"
PLATFORM_NAMESPACES_EXCLUDED_FROM_POLICY = {
    "kube-system", "kube-public", "kube-node-lease", "argocd", "cert-manager",
    "envoy-gateway-system", "gateway-system", "kyverno",
}
PINNED_VERSION = re.compile(r"^v?\d+\.\d+\.\d+([-+][0-9A-Za-z.-]+)?$")
REMOTE_RESOURCE = re.compile(r"^(https://|http://|git@|ssh://|github\.com/)")
PINNED_REMOTE_REF = re.compile(r"[?&]ref=v\d+\.\d+\.\d+(&|$)")


class UniqueKeyLoader(yaml.SafeLoader):
    """SafeLoader that rejects duplicate mapping keys (YAML allows them silently)."""


def _construct_mapping(loader, node, deep=False):
    seen = set()
    for key_node, _ in node.value:
        key = loader.construct_object(key_node, deep=deep)
        if key in seen:
            raise yaml.constructor.ConstructorError(
                None, None, f"duplicate key {key!r}", key_node.start_mark)
        seen.add(key)
    return loader.construct_mapping(node, deep)


UniqueKeyLoader.add_constructor(
    yaml.resolver.BaseResolver.DEFAULT_MAPPING_TAG, _construct_mapping)


@dataclass
class Doc:
    path: str
    obj: dict

    @property
    def kind(self) -> str:
        return self.obj.get("kind", "")

    @property
    def name(self) -> str:
        return (self.obj.get("metadata") or {}).get("name", "")

    @property
    def namespace(self) -> str | None:
        return (self.obj.get("metadata") or {}).get("namespace")


@dataclass
class Report:
    problems: list[str] = field(default_factory=list)

    def add(self, where: str, message: str) -> None:
        self.problems.append(f"{where}: {message}")


# --------------------------------------------------------------------------- io
def read_text(path: str) -> str:
    with open(path, encoding="utf-8") as handle:
        return handle.read()


def rel(root: str, path: str) -> str:
    return os.path.relpath(path, root).replace(os.sep, "/")


def load_yaml_tree(root: str, report: Report) -> list[Doc]:
    docs: list[Doc] = []
    for base, dirs, files in os.walk(root):
        dirs[:] = [d for d in dirs if not d.startswith(".") and d not in {"node_modules", "build"}]
        for name in sorted(files):
            if not name.endswith((".yaml", ".yml")):
                continue
            path = os.path.join(base, name)
            try:
                with open(path, encoding="utf-8") as handle:
                    for obj in yaml.load_all(handle, Loader=UniqueKeyLoader):
                        if isinstance(obj, dict):
                            docs.append(Doc(rel(root, path), obj))
            except yaml.YAMLError as exc:
                report.add(rel(root, path), f"invalid YAML: {exc}")
    return docs


def manifests(docs: list[Doc], prefix: str) -> list[Doc]:
    return [d for d in docs if d.path.startswith(prefix) and "apiVersion" in d.obj and "kind" in d.obj]


# ------------------------------------------------------------------- argo cd
def app_sources(spec: dict) -> list[dict]:
    if "sources" in spec:
        return list(spec["sources"] or [])
    return [spec["source"]] if spec.get("source") else []


def project_allows_repo(project: dict, repo: str) -> bool:
    return any(fnmatch.fnmatch(repo, pattern) for pattern in project.get("sourceRepos", []))


def project_allows_destination(project: dict, namespace: str) -> bool:
    for dest in project.get("destinations", []):
        if fnmatch.fnmatch(namespace or "", dest.get("namespace", "")):
            return True
    return False


def check_application_spec(root: str, where: str, spec: dict, projects: dict[str, dict], report: Report,
                           *, templated: bool = False) -> None:
    project_name = spec.get("project")
    project = projects.get(project_name)
    if project is None:
        report.add(where, f"project {project_name!r} is not defined in an AppProject")

    destination = spec.get("destination") or {}
    namespace = destination.get("namespace", "")
    if destination.get("server") != "https://kubernetes.default.svc":
        report.add(where, "destination.server must be the in-cluster API")
    if project and not templated and not project_allows_destination(project, namespace):
        report.add(where, f"project {project_name!r} does not allow namespace {namespace!r}")

    for source in app_sources(spec):
        repo = source.get("repoURL", "")
        if project and not project_allows_repo(project, repo):
            report.add(where, f"project {project_name!r} does not allow source repo {repo}")
        if source.get("chart"):
            version = str(source.get("targetRevision", ""))
            if not PINNED_VERSION.match(version):
                report.add(where, f"chart {source['chart']} must pin an exact version, got {version!r}")
        elif repo == REPO_URL:
            if source.get("targetRevision") not in {"main", "HEAD"}:
                report.add(where, "git sources from this repo should track main")
            path = source.get("path")
            if path and not templated and not os.path.isdir(os.path.join(root, path)):
                report.add(where, f"source path {path} does not exist")
            if not path and not source.get("ref"):
                report.add(where, "git source needs a path or a ref")
        elif repo.startswith("https://github.com/"):
            report.add(where, f"unexpected Git repo {repo} (expected {REPO_URL})")

        for value_file in (source.get("helm") or {}).get("valueFiles", []):
            if value_file.startswith("$values/"):
                target = value_file[len("$values/"):]
                if not os.path.isfile(os.path.join(root, target)):
                    report.add(where, f"values file {target} does not exist")
            else:
                report.add(where, f"value file {value_file} should come from this repo via $values/")


def check_argocd(root: str, docs: list[Doc], report: Report) -> None:
    argo = [d for d in docs if str(d.obj.get("apiVersion", "")).startswith("argoproj.io/")]
    projects = {d.name: d.obj.get("spec", {}) for d in argo if d.kind == "AppProject"}
    if "bootstrap" not in projects:
        report.add("gitops/root", "AppProject 'bootstrap' (used by the root app) is missing")

    for doc in argo:
        where = f"{doc.path} ({doc.kind}/{doc.name})"
        if doc.kind in {"Application", "ApplicationSet", "AppProject"} and doc.namespace != "argocd":
            report.add(where, "Argo CD objects must live in the argocd namespace")
        wave = ((doc.obj.get("metadata") or {}).get("annotations") or {}).get("argocd.argoproj.io/sync-wave")
        if wave is not None and not re.fullmatch(r"-?\d+", str(wave)):
            report.add(where, f"sync-wave must be an integer string, got {wave!r}")

        if doc.kind == "Application":
            check_application_spec(root, where, doc.obj.get("spec", {}), projects, report)
        elif doc.kind == "ApplicationSet":
            check_applicationset(root, where, doc.obj.get("spec", {}), projects, report)


def check_applicationset(root: str, where: str, spec: dict, projects: dict[str, dict], report: Report) -> None:
    template = spec.get("template", {})
    check_application_spec(root, where, template.get("spec", {}), projects, report, templated=True)
    project = projects.get(template.get("spec", {}).get("project"))
    for generator in spec.get("generators", []):
        git = generator.get("git")
        if not git:
            continue
        for entry in git.get("directories", []):
            pattern = entry.get("path", "")
            matches = sorted(
                rel(root, os.path.join(base))
                for base, _, _ in os.walk(root)
                if fnmatch.fnmatch(rel(root, base), pattern)
            )
            if not matches:
                report.add(where, f"git generator path {pattern!r} matches no folder")
            namespace_template = (template.get("spec", {}).get("destination") or {}).get("namespace", "")
            for match in matches:
                namespace = render_path_template(namespace_template, match)
                if namespace is None:
                    report.add(where, f"cannot evaluate destination namespace {namespace_template!r}")
                    break
                if project and not project_allows_destination(project, namespace):
                    report.add(where, f"generated app for {match} targets namespace {namespace!r}, "
                                      "which the project does not allow")
                expected = _kustomize_namespace(os.path.join(match, "kustomization.yaml"))
                if expected and expected != namespace:
                    report.add(where, f"generated app for {match} targets namespace {namespace!r}, "
                                      f"but its kustomization sets {expected!r}")


def render_path_template(template: str, path: str) -> str | None:
    """Evaluates the git-directory generator expressions used in this repo."""
    segments = path.split("/")

    def segment(match: re.Match) -> str:
        index = int(match.group(1))
        return segments[index] if index < len(segments) else ""

    out = re.sub(r"\{\{\s*index \.path\.segments (\d+)\s*\}\}", segment, template)
    out = re.sub(r"\{\{\s*\.path\.basename\s*\}\}", segments[-1], out)
    out = re.sub(r"\{\{\s*\.path\.path\s*\}\}", path, out)
    return None if "{{" in out else out


# ----------------------------------------------------------------- kustomize
def check_kustomize(root: str, report: Report) -> None:
    for base, dirs, files in os.walk(os.path.join(root, "gitops")):
        if "kustomization.yaml" not in files:
            continue
        kdir = rel(root, base)
        with open(os.path.join(base, "kustomization.yaml"), encoding="utf-8") as handle:
            kust = yaml.load(handle, Loader=UniqueKeyLoader) or {}
        referenced = {"kustomization.yaml"}
        for entry in kust.get("resources", []):
            if REMOTE_RESOURCE.match(entry):
                if not PINNED_REMOTE_REF.search(entry):
                    report.add(kdir, f"remote resource {entry} must pin a release tag (?ref=vX.Y.Z)")
                continue
            target = os.path.normpath(os.path.join(base, entry))
            if os.path.isdir(target):
                if not os.path.isfile(os.path.join(target, "kustomization.yaml")):
                    report.add(kdir, f"resource folder {entry} has no kustomization.yaml")
            elif not os.path.isfile(target):
                report.add(kdir, f"resource {entry} does not exist")
            referenced.add(entry)
        for generator in kust.get("configMapGenerator", []) + kust.get("secretGenerator", []):
            for env_file in generator.get("envs", []) + generator.get("files", []):
                if not os.path.isfile(os.path.join(base, env_file)):
                    report.add(kdir, f"generator file {env_file} does not exist")
                referenced.add(env_file)
        for patch in kust.get("patches", []):
            if isinstance(patch, dict) and patch.get("path"):
                if not os.path.isfile(os.path.join(base, patch["path"])):
                    report.add(kdir, f"patch {patch['path']} does not exist")
                referenced.add(patch["path"])
        for name in files:
            if name.endswith((".yaml", ".yml", ".env")) and name not in referenced:
                report.add(kdir, f"{name} is not referenced by kustomization.yaml (move it to optional/ if intended)")
        check_replacements(root, base, kust, report)


def collect_kustomize_objects(base: str) -> list[dict]:
    """Objects produced by a kustomization (resources, recursively, plus generators)."""
    with open(os.path.join(base, "kustomization.yaml"), encoding="utf-8") as handle:
        kust = yaml.safe_load(handle) or {}
    objects: list[dict] = []
    for entry in kust.get("resources", []):
        target = os.path.normpath(os.path.join(base, entry))
        if os.path.isdir(target) and os.path.isfile(os.path.join(target, "kustomization.yaml")):
            objects += collect_kustomize_objects(target)
        elif os.path.isfile(target):
            with open(target, encoding="utf-8") as handle:
                objects += [o for o in yaml.safe_load_all(handle) if isinstance(o, dict)]
    for generator in kust.get("configMapGenerator", []):
        data = {}
        for env_file in generator.get("envs", []):
            path = os.path.join(base, env_file)
            if os.path.isfile(path):
                with open(path, encoding="utf-8") as handle:
                    for line in handle:
                        line = line.strip()
                        if line and not line.startswith("#") and "=" in line:
                            key, value = line.split("=", 1)
                            data[key] = value
        objects.append({"kind": "ConfigMap", "metadata": {"name": generator["name"]}, "data": data})
    return objects


def resolve_field(obj: dict, field_path: str) -> bool:
    parts = re.findall(r"\[([^\]]+)\]|([^.\[\]]+)", field_path)
    node = obj
    for bracketed, plain in parts:
        key = bracketed or plain
        if not isinstance(node, dict) or key not in node:
            return False
        node = node[key]
    return True


def check_replacements(root: str, base: str, kust: dict, report: Report) -> None:
    if not kust.get("replacements"):
        return
    kdir = rel(root, base)
    objects = collect_kustomize_objects(base)

    def find(kind: str, name: str) -> dict | None:
        return next((o for o in objects if o.get("kind") == kind and o.get("metadata", {}).get("name") == name), None)

    for replacement in kust["replacements"]:
        source = replacement.get("source", {})
        src = find(source.get("kind"), source.get("name"))
        if src is None:
            report.add(kdir, f"replacement source {source.get('kind')}/{source.get('name')} not found")
        elif not resolve_field(src, source.get("fieldPath", "")):
            report.add(kdir, f"replacement source field {source.get('fieldPath')} missing")
        for target in replacement.get("targets", []):
            select = target.get("select", {})
            obj = find(select.get("kind"), select.get("name"))
            if obj is None:
                report.add(kdir, f"replacement target {select.get('kind')}/{select.get('name')} not found")
                continue
            for field_path in target.get("fieldPaths", []):
                if not resolve_field(obj, field_path):
                    report.add(kdir, f"replacement target field {field_path} not present on "
                                     f"{select.get('kind')}/{select.get('name')}")


# ------------------------------------------------------------------ workloads
def image_is_pinned(image: str) -> bool:
    if "@sha256:" in image:
        return True
    last = image.rsplit("/", 1)[-1]
    return ":" in last and not image.endswith(":latest")


def check_workloads(docs: list[Doc], report: Report) -> None:
    workload_docs = manifests(docs, "gitops/workloads/")
    namespaces = {d.name: d for d in workload_docs if d.kind == "Namespace"}

    for doc in workload_docs:
        if doc.kind not in {"Deployment", "StatefulSet", "DaemonSet"}:
            continue
        where = f"{doc.path} ({doc.kind}/{doc.name})"
        pod = doc.obj.get("spec", {}).get("template", {}).get("spec", {})
        pod_sc = pod.get("securityContext") or {}
        if (pod_sc.get("seccompProfile") or {}).get("type") != "RuntimeDefault":
            report.add(where, "pod securityContext.seccompProfile.type must be RuntimeDefault (PSA restricted)")
        if pod.get("automountServiceAccountToken") is not False:
            report.add(where, "set automountServiceAccountToken: false unless the app calls the Kubernetes API")
        if doc.kind == "Deployment" and "replicas" in doc.obj.get("spec", {}):
            report.add(where, "omit spec.replicas when an HPA owns the replica count")
        for container in pod.get("containers", []):
            cwhere = f"{where} container {container.get('name')}"
            if not image_is_pinned(container.get("image", "")):
                report.add(cwhere, f"image {container.get('image')!r} must use an explicit tag (not latest) or digest")
            resources = container.get("resources") or {}
            requests, limits = resources.get("requests") or {}, resources.get("limits") or {}
            if "cpu" not in requests or "memory" not in requests or "memory" not in limits:
                report.add(cwhere, "needs requests.cpu, requests.memory and limits.memory")
            if doc.kind != "DaemonSet" and not (container.get("readinessProbe") and container.get("livenessProbe")):
                report.add(cwhere, "needs readinessProbe and livenessProbe")
            sc = container.get("securityContext") or {}
            if not (pod_sc.get("runAsNonRoot") is True or sc.get("runAsNonRoot") is True):
                report.add(cwhere, "must set runAsNonRoot: true")
            if sc.get("readOnlyRootFilesystem") is not True:
                report.add(cwhere, "must set readOnlyRootFilesystem: true")
            if sc.get("allowPrivilegeEscalation") is not False:
                report.add(cwhere, "must set allowPrivilegeEscalation: false")
            if "ALL" not in ((sc.get("capabilities") or {}).get("drop") or []):
                report.add(cwhere, "must drop ALL capabilities")

    for name, ns in namespaces.items():
        labels = (ns.obj.get("metadata") or {}).get("labels") or {}
        if labels.get("pod-security.kubernetes.io/enforce") != "restricted":
            report.add(ns.path, f"namespace {name} must enforce Pod Security 'restricted'")
        if name in PLATFORM_NAMESPACES_EXCLUDED_FROM_POLICY:
            report.add(ns.path, f"workload namespace {name} is excluded from Kyverno policies; rename it")
        same_folder = os.path.dirname(ns.path)
        policies = [d for d in workload_docs if d.kind == "NetworkPolicy" and os.path.dirname(d.path) == same_folder]
        default_deny = any(
            (p.obj.get("spec") or {}).get("podSelector") == {}
            and set((p.obj.get("spec") or {}).get("policyTypes", [])) >= {"Ingress", "Egress"}
            and not (p.obj.get("spec") or {}).get("ingress")
            and not (p.obj.get("spec") or {}).get("egress")
            for p in policies
        )
        if not default_deny:
            report.add(ns.path, f"namespace {name} needs a default-deny NetworkPolicy (Ingress and Egress)")


# ---------------------------------------------------------------------- apps
def app_environments(root: str) -> list[tuple[str, str, str]]:
    """(service, folder, expected namespace) for every gitops/apps environment."""
    envs = []
    apps_root = os.path.join(root, "gitops", "apps")
    if not os.path.isdir(apps_root):
        return envs
    for service in sorted(os.listdir(apps_root)):
        service_dir = os.path.join(apps_root, service)
        if not os.path.isdir(service_dir):
            continue
        for name in sorted(os.listdir(service_dir)):
            if name == "prod":
                envs.append((service, f"gitops/apps/{service}/prod", f"{service}-prod"))
            elif name == "sandbox":
                for branch in sorted(os.listdir(os.path.join(service_dir, "sandbox"))):
                    envs.append((service, f"gitops/apps/{service}/sandbox/{branch}", f"{service}-{branch.lower()}"))
            else:
                report_dir = f"gitops/apps/{service}/{name}"
                envs.append((service, report_dir, ""))
    return envs


def check_apps(root: str, report: Report) -> None:
    for service, folder, namespace in app_environments(root):
        if not namespace:
            report.add(folder, "app folders hold only prod/ and sandbox/<branch>/ (the template's layout)")
            continue
        full = os.path.join(root, folder)
        kust_path = os.path.join(full, "kustomization.yaml")
        if not os.path.isfile(kust_path):
            report.add(folder, "missing kustomization.yaml")
            continue
        with open(kust_path, encoding="utf-8") as handle:
            kust = yaml.safe_load(handle) or {}
        if kust.get("namespace") != namespace:
            report.add(folder, f"kustomization namespace must be {namespace!r} (pipeline + ApplicationSet convention)")

        remote = [r for r in kust.get("resources", []) if REMOTE_RESOURCE.match(r)]
        if not remote:
            report.add(folder, "should pull the app's base from its repo at a release tag")

        patches = [p.get("path") for p in kust.get("patches", []) if isinstance(p, dict)]
        if "deployment.yaml" not in patches:
            report.add(folder, "deployment.yaml (the pipeline-managed image) must be listed under patches")

        ns_docs = [d for d in _load_all(os.path.join(full, "namespace.yaml")) if d.get("kind") == "Namespace"]
        if not ns_docs or (ns_docs[0].get("metadata") or {}).get("name") != namespace:
            report.add(folder, f"namespace.yaml must define Namespace {namespace!r}")
        else:
            labels = (ns_docs[0].get("metadata") or {}).get("labels") or {}
            if labels.get("pod-security.kubernetes.io/enforce") != "restricted":
                report.add(folder, f"namespace {namespace} must enforce Pod Security 'restricted'")

        image_line = re.compile(
            rf"^[a-z0-9]{{5,50}}\.azurecr\.io/{re.escape(service)}(:[A-Za-z0-9_.-]+|@sha256:[a-f0-9]{{64}})$")
        deployments = [d for d in _load_all(os.path.join(full, "deployment.yaml")) if d.get("kind") == "Deployment"]
        containers = (((deployments[0].get("spec") or {}).get("template") or {}).get("spec") or {}).get(
            "containers", []) if deployments else []
        if not containers or containers[0].get("name") != service:
            report.add(folder, f"deployment.yaml must patch container {service!r} first (the rollout check reads containers[0])")
        elif not image_line.match(str(containers[0].get("image", ""))):
            report.add(folder, f"image {containers[0].get('image')!r} cannot be promoted: expected "
                               f"<acr>.azurecr.io/{service}:<tag> or @sha256:<digest>")


def _load_all(path: str) -> list[dict]:
    if not os.path.isfile(path):
        return []
    with open(path, encoding="utf-8") as handle:
        return [d for d in yaml.safe_load_all(handle) if isinstance(d, dict)]


# ----------------------------------------------------------------- gateway api
def listener_accepts_host(listener_host: str | None, route_host: str) -> bool:
    if not listener_host:
        return True
    if listener_host.startswith("*."):
        suffix = listener_host[1:]
        return route_host.endswith(suffix) and route_host.count(".") == listener_host.count(".")
    return listener_host == route_host


def check_gateway_routes(docs: list[Doc], report: Report) -> None:
    gateways = {(d.namespace, d.name): d for d in docs if d.kind == "Gateway" and d.path.startswith("gitops/")}
    namespaces = {d.name: d for d in docs if d.kind == "Namespace"}
    for route in (d for d in docs if d.kind == "HTTPRoute" and d.path.startswith("gitops/")):
        where = f"{route.path} (HTTPRoute/{route.name})"
        route_ns = route.namespace or _kustomize_namespace(route.path)
        for parent in (route.obj.get("spec") or {}).get("parentRefs", []):
            key = (parent.get("namespace") or route_ns, parent.get("name"))
            gateway = gateways.get(key)
            if gateway is None:
                report.add(where, f"parent Gateway {key[0]}/{key[1]} not found")
                continue
            listeners = {l["name"]: l for l in gateway.obj["spec"].get("listeners", [])}
            listener = listeners.get(parent.get("sectionName"))
            if parent.get("sectionName") and listener is None:
                report.add(where, f"Gateway {key[1]} has no listener {parent.get('sectionName')!r}")
                continue
            allowed = (listener or {}).get("allowedRoutes", {}).get("namespaces", {})
            mode = allowed.get("from", "Same")
            if mode == "Same" and route_ns != key[0]:
                report.add(where, f"listener {listener['name']} only accepts routes from its own namespace")
            if mode == "Selector":
                wanted = (allowed.get("selector") or {}).get("matchLabels", {})
                ns_doc = namespaces.get(route_ns)
                labels = ((ns_doc.obj.get("metadata") or {}).get("labels") or {}) if ns_doc else {}
                if any(labels.get(k) != v for k, v in wanted.items()):
                    report.add(where, f"namespace {route_ns} lacks labels {wanted} required by listener {listener['name']}")
            for host in (route.obj.get("spec") or {}).get("hostnames", []):
                if listener and not listener_accepts_host(listener.get("hostname"), host):
                    report.add(where, f"hostname {host} does not match listener hostname {listener.get('hostname')}")


def _kustomize_namespace(path: str) -> str | None:
    folder = os.path.dirname(path)
    kust_path = os.path.join(_ROOT, folder, "kustomization.yaml")
    if os.path.isfile(kust_path):
        with open(kust_path, encoding="utf-8") as handle:
            return (yaml.safe_load(handle) or {}).get("namespace")
    return None


# ---------------------------------------------------------------- cross-layer
def check_cross_layer(root: str, docs: list[Doc], report: Report) -> None:
    # 1. Argo CD chart version: bootstrap script == self-managed Application.
    script = os.path.join(root, "scripts", "bootstrap-argocd.sh")
    app = next((d for d in docs if d.kind == "Application" and d.name == "argocd"), None)
    if os.path.isfile(script) and app:
        match = re.search(r'^ARGOCD_CHART_VERSION="([^"]+)"', read_text(script), re.M)
        chart_versions = [s.get("targetRevision") for s in app_sources(app.obj["spec"]) if s.get("chart") == "argo-cd"]
        if not match or [match.group(1)] != chart_versions:
            report.add("scripts/bootstrap-argocd.sh",
                       f"ARGOCD_CHART_VERSION {match.group(1) if match else None} != gitops/root/argocd.yaml {chart_versions}")

    # 2. Scripts only read Terraform outputs that exist.
    outputs_tf = os.path.join(root, "terraform", "environments", "dev", "outputs.tf")
    if os.path.isfile(outputs_tf):
        declared = set(re.findall(r'^output\s+"([^"]+)"', read_text(outputs_tf), re.M))
        for name in sorted(os.listdir(os.path.join(root, "scripts"))):
            text = read_text(os.path.join(root, "scripts", name))
            used = set(re.findall(r"tf_output\s+([a-z_]+)", text))
            used |= set(re.findall(r"output\s+-(?:raw|json)\s+([a-z_]+)", text))
            for output in sorted(used - declared):
                report.add(f"scripts/{name}", f"reads Terraform output {output!r}, which is not declared")

    # 3. Every Terraform workload identity has a matching ServiceAccount.
    variables_tf = os.path.join(root, "terraform", "environments", "dev", "variables.tf")
    if os.path.isfile(variables_tf):
        text = read_text(variables_tf)
        block = re.search(r'variable "workloads" \{(.*?)\n\}', text, re.S)
        pairs = re.findall(r'namespace\s*=\s*"([^"]+)"\s*\n\s*service_account\s*=\s*"([^"]+)"', block.group(1)) if block else []
        service_accounts = {(_kustomize_namespace(d.path) or d.namespace, d.name)
                            for d in docs if d.kind == "ServiceAccount" and d.path.startswith("gitops/workloads/")}
        for namespace, sa in pairs:
            if (namespace, sa) not in service_accounts:
                report.add("terraform/environments/dev/variables.tf",
                           f"workload identity for {namespace}/{sa} has no ServiceAccount under gitops/workloads")
        for d in docs:
            if d.kind == "ServiceAccount" and d.path.startswith("gitops/workloads/"):
                annotations = (d.obj.get("metadata") or {}).get("annotations") or {}
                if "azure.workload.identity/client-id" not in annotations:
                    report.add(d.path, "ServiceAccount is missing azure.workload.identity/client-id")

    # 4. Kyverno 1.20 removed the legacy engine.
    for d in docs:
        if d.obj.get("apiVersion") == "kyverno.io/v1" and d.kind in {"ClusterPolicy", "Policy"}:
            report.add(d.path, "legacy kyverno.io/v1 policies no longer run on Kyverno 1.20; use policies.kyverno.io/v1")


_ROOT = "."


def validate(root: str) -> list[str]:
    global _ROOT
    _ROOT = root
    report = Report()
    docs = load_yaml_tree(root, report)
    check_argocd(root, [d for d in docs if d.path.startswith("gitops/")], report)
    check_kustomize(root, report)
    check_workloads(docs, report)
    check_apps(root, report)
    check_gateway_routes(docs, report)
    check_cross_layer(root, docs, report)
    return report.problems


def main(argv: list[str]) -> int:
    root = os.path.abspath(argv[1] if len(argv) > 1 else os.path.join(os.path.dirname(__file__), ".."))
    problems = validate(root)
    for problem in problems:
        print(f"::error::{problem}" if os.environ.get("GITHUB_ACTIONS") else f"ERROR {problem}")
    print(f"validate_repo: {len(problems)} problem(s)")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
