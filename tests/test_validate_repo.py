"""Unit tests for validate_repo.py.

Each test copies the real repository to a temp folder, breaks one thing and
asserts the validator reports it. The first test proves the real repo is clean.
Run: python -m unittest discover -s tests -v
"""

import os
import re
import shutil
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(__file__))
import validate_repo  # noqa: E402

REPO = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))


class RepoCase(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.root = os.path.join(self.tmp, "repo")
        shutil.copytree(REPO, self.root, ignore=shutil.ignore_patterns(".git", ".terraform", "__pycache__"))

    def tearDown(self):
        shutil.rmtree(self.tmp)

    def edit(self, path, old, new, count=1):
        full = os.path.join(self.root, path)
        with open(full, encoding="utf-8") as handle:
            text = handle.read()
        self.assertIn(old, text, f"test setup: {old!r} not found in {path}")
        with open(full, "w", encoding="utf-8") as handle:
            handle.write(text.replace(old, new, count))

    def write(self, path, text):
        full = os.path.join(self.root, path)
        os.makedirs(os.path.dirname(full), exist_ok=True)
        with open(full, "w", encoding="utf-8") as handle:
            handle.write(text)

    def problems(self):
        return validate_repo.validate(self.root)

    def assertProblem(self, pattern):
        problems = self.problems()
        self.assertTrue(any(re.search(pattern, p) for p in problems),
                        f"expected a problem matching {pattern!r}, got:\n" + "\n".join(problems))


class TestRealRepo(RepoCase):
    def test_repository_is_clean(self):
        self.assertEqual(self.problems(), [])


class TestArgoCd(RepoCase):
    def test_unpinned_chart_version(self):
        self.edit("gitops/root/kyverno.yaml", "targetRevision: 3.10.0", "targetRevision: 3.*")
        self.assertProblem(r"chart kyverno must pin an exact version")

    def test_missing_values_file(self):
        self.edit("gitops/root/cert-manager.yaml", "values/cert-manager.yaml", "values/certmanager.yaml")
        self.assertProblem(r"values file gitops/platform/values/certmanager.yaml does not exist")

    def test_missing_source_path(self):
        self.edit("gitops/root/platform-config.yaml", "path: gitops/platform/config", "path: gitops/platform/configs")
        self.assertProblem(r"source path gitops/platform/configs does not exist")

    def test_unknown_project(self):
        self.edit("gitops/root/kyverno.yaml", "project: platform", "project: platfrom")
        self.assertProblem(r"project 'platfrom' is not defined")

    def test_destination_not_allowed_by_project(self):
        self.edit("gitops/root/kyverno.yaml", "namespace: kyverno", "namespace: kube-system")
        self.assertProblem(r"does not allow namespace 'kube-system'")

    def test_source_repo_not_allowed_by_project(self):
        self.edit("gitops/root/kyverno.yaml", "https://kyverno.github.io/kyverno/", "https://example.com/charts", count=1)
        self.assertProblem(r"does not allow source repo https://example.com/charts")

    def test_applicationset_generates_disallowed_namespace(self):
        shutil.copytree(os.path.join(self.root, "gitops/workloads/podinfo"),
                        os.path.join(self.root, "gitops/workloads/orders"))
        self.assertProblem(r"targets namespace 'orders', which the project does not allow")

    def test_non_integer_sync_wave(self):
        self.edit("gitops/root/kyverno.yaml", 'sync-wave: "1"', 'sync-wave: "first"')
        self.assertProblem(r"sync-wave must be an integer")

    def test_duplicate_yaml_key(self):
        self.edit("gitops/root/kyverno.yaml", "  project: platform\n", "  project: platform\n  project: workloads\n")
        self.assertProblem(r"duplicate key 'project'")


class TestKustomize(RepoCase):
    def test_missing_resource(self):
        self.edit("gitops/workloads/podinfo/base/kustomization.yaml", "  - pdb.yaml\n", "  - pdb.yaml\n  - quota.yaml\n")
        self.assertProblem(r"resource quota.yaml does not exist")

    def test_unreferenced_file(self):
        self.write("gitops/platform/config/stray.yaml", "apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: stray\n")
        self.assertProblem(r"stray.yaml is not referenced")

    def test_replacement_target_missing(self):
        self.edit("gitops/workloads/podinfo/overlays/dev/kustomization.yaml",
                  "spec.parameters.keyvaultName", "spec.parameters.vaultName")
        self.assertProblem(r"replacement target field spec.parameters.vaultName not present")

    def test_replacement_source_key_missing(self):
        self.edit("gitops/workloads/podinfo/overlays/dev/azure.env", "TENANT_ID=", "TENANT=")
        self.assertProblem(r"replacement source field data.TENANT_ID missing")


class TestWorkloadPolicies(RepoCase):
    DEPLOYMENT = "gitops/workloads/podinfo/base/deployment.yaml"

    def test_latest_tag(self):
        self.edit(self.DEPLOYMENT, "podinfo:6.7.1", "podinfo:latest")
        self.assertProblem(r"must use an explicit tag")

    def test_untagged_image_with_registry_port(self):
        self.edit(self.DEPLOYMENT, "ghcr.io/stefanprodan/podinfo:6.7.1", "registry.local:5000/podinfo")
        self.assertProblem(r"must use an explicit tag")

    def test_missing_memory_limit(self):
        self.edit(self.DEPLOYMENT, "            limits:\n              memory: 128Mi\n", "")
        self.assertProblem(r"needs requests.cpu, requests.memory and limits.memory")

    def test_missing_probe(self):
        self.edit(self.DEPLOYMENT, "          livenessProbe:", "          startupProbe:")
        self.assertProblem(r"needs readinessProbe and livenessProbe")

    def test_writable_root_filesystem(self):
        self.edit(self.DEPLOYMENT, "readOnlyRootFilesystem: true", "readOnlyRootFilesystem: false")
        self.assertProblem(r"readOnlyRootFilesystem")

    def test_replicas_with_hpa(self):
        self.edit(self.DEPLOYMENT, "  revisionHistoryLimit: 5\n", "  replicas: 3\n  revisionHistoryLimit: 5\n")
        self.assertProblem(r"omit spec.replicas")

    def test_namespace_without_restricted_psa(self):
        self.edit("gitops/workloads/podinfo/base/namespace.yaml", "enforce: restricted", "enforce: baseline")
        self.assertProblem(r"must enforce Pod Security 'restricted'")

    def test_missing_default_deny(self):
        self.edit("gitops/workloads/podinfo/base/networkpolicy.yaml",
                  "    - Ingress\n    - Egress\n---", "    - Ingress\n---")
        self.assertProblem(r"needs a default-deny NetworkPolicy")


class TestGatewayApi(RepoCase):
    ROUTE = "gitops/workloads/podinfo/base/httproute.yaml"

    def test_unknown_listener(self):
        self.edit(self.ROUTE, "sectionName: https", "sectionName: tls")
        self.assertProblem(r"has no listener 'tls'")

    def test_hostname_outside_listener(self):
        self.edit(self.ROUTE, "podinfo.lab.internal", "podinfo.example.com")
        self.assertProblem(r"does not match listener hostname")

    def test_namespace_not_labelled_for_gateway(self):
        self.edit("gitops/workloads/podinfo/base/namespace.yaml", 'platform.io/gateway-access: "true"',
                  'platform.io/gateway-access: "false"')
        self.assertProblem(r"lacks labels")

    def test_route_on_http_listener_from_other_namespace(self):
        self.edit(self.ROUTE, "sectionName: https", "sectionName: http")
        self.assertProblem(r"only accepts routes from its own namespace")


class TestApps(RepoCase):
    DEV = "gitops/apps/orders-api/sandbox/dev"

    def test_namespace_must_follow_the_convention(self):
        self.edit(f"{self.DEV}/kustomization.yaml", "namespace: orders-api-dev", "namespace: orders-dev")
        self.assertProblem(r"kustomization namespace must be 'orders-api-dev'")
        self.assertProblem(r"targets namespace 'orders-api-dev', but its kustomization sets 'orders-dev'")

    def test_image_must_be_promotable_by_the_pipeline(self):
        self.edit(f"{self.DEV}/deployment.yaml", "acrplaceholder.azurecr.io/orders-api:bootstrap",
                  "ghcr.io/someone/orders-api:1.0.0")
        self.assertProblem(r"cannot be promoted")

    def test_digest_image_is_accepted(self):
        self.edit(f"{self.DEV}/deployment.yaml", "acrplaceholder.azurecr.io/orders-api:bootstrap",
                  "acraksplatdevab12c.azurecr.io/orders-api@sha256:" + "a" * 64)
        self.assertEqual(self.problems(), [])

    def test_remote_base_must_be_pinned_to_a_tag(self):
        self.edit(f"{self.DEV}/kustomization.yaml", "?ref=v1.0.0", "?ref=main")
        self.assertProblem(r"must pin a release tag")

    def test_new_namespace_needs_project_approval(self):
        self.edit("gitops/root/projects.yaml", "      namespace: orders-api-prod\n", "")
        self.assertProblem(r"generated app for gitops/apps/orders-api/prod targets namespace 'orders-api-prod', "
                           r"which the project does not allow")

    def test_new_sandbox_branch_folder_is_checked(self):
        self.write("gitops/apps/orders-api/sandbox/uat/kustomization.yaml",
                   "apiVersion: kustomize.config.k8s.io/v1beta1\nkind: Kustomization\nnamespace: orders-api-uat\n"
                   "resources:\n  - namespace.yaml\n")
        self.assertProblem(r"orders-api/sandbox/uat: should pull the app's base")
        self.assertProblem(r"namespace.yaml must define Namespace 'orders-api-uat'")
        self.assertProblem(r"targets namespace 'orders-api-uat', which the project does not allow")

    def test_unexpected_folder_shape(self):
        self.write("gitops/apps/orders-api/staging/kustomization.yaml", "namespace: x\n")
        self.assertProblem(r"app folders hold only prod/ and sandbox/<branch>/")

    def test_pod_security_on_app_namespace(self):
        self.edit("gitops/apps/orders-api/prod/namespace.yaml", "enforce: restricted", "enforce: baseline")
        self.assertProblem(r"namespace orders-api-prod must enforce Pod Security 'restricted'")


class TestCrossLayer(RepoCase):
    def test_argocd_version_drift(self):
        self.edit("scripts/bootstrap-argocd.sh", 'ARGOCD_CHART_VERSION="10.20.9"', 'ARGOCD_CHART_VERSION="10.19.0"')
        self.assertProblem(r"ARGOCD_CHART_VERSION 10.19.0 !=")

    def test_script_reads_unknown_output(self):
        self.edit("scripts/render-workload-env.sh", "tf_output key_vault_name", "tf_output keyvault_name")
        self.assertProblem(r"reads Terraform output 'keyvault_name'")

    def test_workload_identity_without_service_account(self):
        self.edit("gitops/workloads/podinfo/base/serviceaccount.yaml", "name: podinfo", "name: podinfo-app")
        self.assertProblem(r"workload identity for podinfo/podinfo has no ServiceAccount")

    def test_legacy_kyverno_policy(self):
        self.write("gitops/platform/policies/legacy.yaml",
                   "apiVersion: kyverno.io/v1\nkind: ClusterPolicy\nmetadata:\n  name: legacy\nspec: {}\n")
        self.assertProblem(r"legacy kyverno.io/v1 policies no longer run")


if __name__ == "__main__":
    unittest.main()
