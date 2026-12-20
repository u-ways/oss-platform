"""CODEOWNERS rebuild, catalog-info.yaml edit and workload.yaml conversion (designs D7 and D11)."""

import pytest
from fakes import FIXTURES

from osp import descriptors
from osp.descriptors import DescriptorError

OWNERS = ["@u-ways"]


def test_default_rule_inserted_first() -> None:
    text = "# Owners of this repository.\n# Keep the default rule first.\n\n/docs/ @docs-writer\n"
    rebuilt = descriptors.rebuild_codeowners(text, OWNERS)
    assert rebuilt == "# Owners of this repository.\n# Keep the default rule first.\n\n* @u-ways\n/docs/ @docs-writer\n"
    assert descriptors.path_owner(rebuilt, "/docs/README.md") == ("@docs-writer",)
    assert descriptors.path_owner(rebuilt, "src/app.py") == ("@u-ways",)


@pytest.mark.parametrize(
    ("before", "after"),
    [
        ("* @old\n", "* @u-ways\n"),
        ("# c\n*   @old @older  # trailing\n/x/ @y\n", "# c\n*   @u-ways  # trailing\n/x/ @y\n"),
        ("  * @old\n", "  * @u-ways\n"),
        ("* @old\r\n/docs/ @w\r\n", "* @u-ways\r\n/docs/ @w\r\n"),
        ("", "* @u-ways\n"),
        ("# only a comment\n", "# only a comment\n* @u-ways\n"),
        ("# no newline", "# no newline\n* @u-ways\n"),
        ("* @u-ways\n", "* @u-ways\n"),
    ],
)
def test_codeowners_rebuild(before: str, after: str) -> None:
    assert descriptors.rebuild_codeowners(before, OWNERS) == after


def test_duplicate_owners_keep_the_first_spelling() -> None:
    assert descriptors.rebuild_codeowners("* @x\n", ["@Alice", "@alice", "@bob"]) == "* @Alice @bob\n"


@pytest.mark.parametrize("text", ["/docs/ @w\n* @old\n", "* @a\n/docs/ @w\n* @b\n"])
def test_misplaced_default_rule_is_refused(text: str) -> None:
    with pytest.raises(DescriptorError, match="osp will not move it") as info:
        descriptors.rebuild_codeowners(text, OWNERS)
    assert info.value.line in (2, 3)


def test_default_rule_problems() -> None:
    assert descriptors.default_rule_problems("* @a\n") == []
    assert descriptors.default_rule_problems("/docs/ @w\n") == [
        (1, "CODEOWNERS has no default rule `*`; it must be the first rule")
    ]
    assert descriptors.default_owners("/docs/ @w\n") is None
    assert descriptors.default_owners("# c\n* @a @b\n") == (("@a", "@b"), 2)


def test_team_owned_content_preserved() -> None:
    catalog = (FIXTURES / "app-repo" / "catalog-info.yaml").read_text().replace("fastapi-app-template", "orders-api")
    catalog = "---\n# The catalogue entity.\n" + catalog.replace("spec:\n", "spec:\n  # who runs it\n  system: shop\n")
    catalog = catalog.replace("  tags:", "  links:\n  - url: https://example.org/runbook\n    title: Runbook\n  tags:")
    edited = descriptors.edit_catalog(catalog, "orders-api", "group:default/payments", "u-ways/orders-api")
    before, after = catalog.splitlines(), edited.splitlines()
    changed = [(b, a) for b, a in zip(before, after, strict=True) if b != a]
    assert changed == [("  owner: group:default/platform", "  owner: group:default/payments")]
    assert "# who runs it" in edited and "system: shop" in edited and "tags: [python, fastapi]" in edited
    codeowners = "# Team-owned comment\n* @old\n/docs/ @docs-writer  # docs\n"
    rebuilt = descriptors.rebuild_codeowners(codeowners, OWNERS)
    assert rebuilt == "# Team-owned comment\n* @u-ways\n/docs/ @docs-writer  # docs\n"


def test_catalog_unchanged_when_already_right() -> None:
    catalog = (FIXTURES / "app-repo" / "catalog-info.yaml").read_text()
    assert (
        descriptors.edit_catalog(
            catalog, "fastapi-app-template", "group:default/platform", "u-ways/fastapi-app-template"
        )
        == catalog
    )


def test_catalog_values_keep_their_quotes_and_comments() -> None:
    catalog = (
        "metadata:\n  name: orders-api\n  annotations:\n    github.com/project-slug: 'u-ways/old'  # slug\n"
        'spec:\n  owner: "group:default/platform"   # owner\n'
    )
    edited = descriptors.edit_catalog(catalog, "orders-api", "group:default/payments", "u-ways/orders-api")
    assert edited == catalog.replace("u-ways/old", "u-ways/orders-api").replace("platform", "payments")


@pytest.mark.parametrize(
    ("before", "after"),
    [
        (
            "---\nmetadata:\n    name: orders-api\nspec:\n    links:\n        - url: x\n    owner: o\n",
            "---\nmetadata:\n    name: orders-api\n    annotations:\n"
            "        github.com/project-slug: u-ways/orders-api\n"
            "spec:\n    links:\n        - url: x\n    owner: group:default/payments\n",
        ),
        (
            "metadata:\n  name: orders-api\n  links:\n  - url: x\nspec:\n  type: service\n",
            "metadata:\n  name: orders-api\n  links:\n  - url: x\n  annotations:\n"
            "    github.com/project-slug: u-ways/orders-api\nspec:\n  type: service\n  owner: group:default/payments\n",
        ),
    ],
)
def test_missing_keys_are_added_in_the_files_own_layout(before: str, after: str) -> None:
    assert descriptors.edit_catalog(before, "orders-api", "group:default/payments", "u-ways/orders-api") == after


def test_catalog_slug_added_when_missing() -> None:
    catalog = (
        "apiVersion: backstage.io/v1alpha1\nkind: Component\nmetadata:\n  name: orders-api\n"
        "spec:\n  owner: group:default/platform\n"
    )
    edited = descriptors.edit_catalog(catalog, "orders-api", "group:default/payments", "u-ways/orders-api")
    assert descriptors.catalog_facts(edited) == ("orders-api", "group:default/payments", "u-ways/orders-api")


def test_catalog_of_another_app_is_a_conflict() -> None:
    catalog = (FIXTURES / "app-repo" / "catalog-info.yaml").read_text()
    with pytest.raises(DescriptorError, match="will not adopt"):
        descriptors.edit_catalog(catalog, "orders-api", "group:default/payments", "u-ways/orders-api")
    with pytest.raises(DescriptorError, match="not valid YAML"):
        descriptors.catalog_facts("a: [b\n")
    with pytest.raises(DescriptorError, match="not a mapping"):
        descriptors.catalog_facts("- a\n")


def test_template_descriptor_converts() -> None:
    text = (FIXTURES / "app-repo" / "workload.yaml").read_text()
    schema = (FIXTURES / "app-repo" / "docs/api/openapi.json").read_text()
    parts = descriptors.convert_workload(
        text, "fastapi-app-template", "http://issuer", "http://issuer/jwks", {"docs/api/openapi.json": schema}.get
    )
    assert parts.endpoints == {
        "http": {
            "type": "HTTP",
            "port": 8080,
            "visibility": ["external"],
            "displayName": "HTTP API",
            "schema": {"type": "openapi", "content": schema},
        }
    }
    assert parts.env == [
        {"key": "FAULT_EVERY", "value": "0"},
        {"key": "METRICS_ENABLED", "value": "true"},
        {"key": "OIDC_AUDIENCE", "value": "fastapi-app-template"},
        {"key": "OIDC_ISSUER", "value": "http://issuer"},
        {"key": "OIDC_JWKS_URL", "value": "http://issuer/jwks"},
    ]
    assert parts.warnings == []
    assert descriptors.http_port(parts.endpoints) == 8080


@pytest.mark.parametrize("path", ["/openapi.json", "../openapi.json", "docs/../../openapi.json", ""])
def test_schema_must_be_in_the_repository(path: str) -> None:
    with pytest.raises(DescriptorError, match="repository-relative"):
        descriptors.convert_workload(f"endpoints: [{{name: http, schemaFile: '{path}'}}]", "app", "i", "j")


def test_no_definition_supplied() -> None:
    parts = descriptors.convert_workload("endpoints: [{name: http, type: HTTP}]", "app", "i", "j")
    assert "schema" not in parts.endpoints["http"]


def test_missing_descriptor_uses_the_default_endpoint() -> None:
    parts = descriptors.convert_workload(None, "orders-api", "i", "j")
    assert parts.endpoints == {"http": {"type": "HTTP", "port": 8080, "visibility": ["external"]}}
    assert [e["key"] for e in parts.env] == ["OIDC_ISSUER", "OIDC_AUDIENCE", "OIDC_JWKS_URL"]


def test_secret_reference_and_warnings() -> None:
    text = (
        "endpoints:\n  - {name: api, type: HTTP, port: 9000, targetPort: 9000, basePath: /v1}\n"
        "configurations:\n  env:\n    - name: DB_PASSWORD\n      valueFrom: {secretKeyRef: {name: db, key: password}}\n"
        "    - name: EMPTY\n  files: [{name: f}]\ndependencies: {endpoints: []}\n"
    )
    parts = descriptors.convert_workload(text, "orders-api", "i", "j")
    assert parts.env[0] == {"key": "DB_PASSWORD", "valueFrom": {"secretKeyRef": {"name": "db", "key": "password"}}}
    assert parts.env[1] == {"key": "EMPTY", "value": ""}
    assert len(parts.warnings) == 2
    assert descriptors.http_port(parts.endpoints) == 9000
    assert descriptors.http_port({"a": {"port": 1}, "b": {"port": 2}}) == 8080


@pytest.mark.parametrize(
    "text",
    [
        "- a\n",
        "endpoints: {http: 1}\n",
        "endpoints:\n  - {type: HTTP}\n",
        "configurations: [1]\n",
        "configurations:\n  env:\n    - {value: x}\n",
    ],
)
def test_invalid_descriptors(text: str) -> None:
    with pytest.raises(DescriptorError):
        descriptors.convert_workload(text, "orders-api", "i", "j")
