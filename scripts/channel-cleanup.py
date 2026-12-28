#!/usr/bin/env python3
"""Delete superseded channel variants after a publish.

The publish job writes a manifest of the archives it uploaded. This script
enumerates the channel through GraphQL and, for every package in the manifest,
deletes the other variants with the same version and platform. The channel
does not keep superseded builds: lockfiles and exact build pins that reference
one are not supported.
"""

from __future__ import annotations

import argparse
import json
import os
import urllib.error
import urllib.request
from pathlib import Path

DEFAULT_GRAPHQL = "https://prefix.dev/api/graphql"
DEFAULT_MINT = "https://prefix.dev/api/oidc/mint_token"
PAGE_SIZE = 100
BATCH_SIZE = 100
# The newest manifest describes the channel's current fingerprints.
MANIFEST_PACKAGE = "devkit-manifest"

VARIANTS = """\
query($channel: String!, $name: String!, $limit: Int!, $page: Int!) {
  package(channelName: $channel, name: $name) {
    variants(limit: $limit, page: $page) {
      current
      pages
      page { filename platform version yankedReason hidden createdAt }
    }
  }
}
"""

DELETE = """\
mutation($channel: String!, $entries: [PackageVariantInput!]!) {
  batchDeletePackageVariants(channelName: $channel, entries: $entries)
}
"""


def token() -> str:
    """Return a bearer token, minting one from ambient CI OIDC if needed."""
    if os.environ.get("PREFIX_TOKEN"):
        return os.environ["PREFIX_TOKEN"]
    request_url = os.environ.get("ACTIONS_ID_TOKEN_REQUEST_URL")
    request_token = os.environ.get("ACTIONS_ID_TOKEN_REQUEST_TOKEN")
    if not request_url or not request_token:
        raise SystemExit(
            "error: set PREFIX_TOKEN or run in GitHub Actions with id-token: write"
        )
    request = urllib.request.Request(
        f"{request_url}&audience=prefix.dev",
        headers={"Authorization": f"Bearer {request_token}"},
    )
    with urllib.request.urlopen(request) as response:
        oidc = json.load(response)["value"]
    request = urllib.request.Request(
        os.environ.get("PREFIX_MINT_URL", DEFAULT_MINT),
        data=json.dumps({"token": oidc}).encode(),
        headers={"Content-Type": "application/json"},
    )
    with urllib.request.urlopen(request) as response:
        return response.read().decode()


def graphql(token_value: str, query: str, variables: dict) -> dict:
    request = urllib.request.Request(
        os.environ.get("PREFIX_GRAPHQL_URL", DEFAULT_GRAPHQL),
        data=json.dumps({"query": query, "variables": variables}).encode(),
        headers={
            "Authorization": f"Bearer {token_value}",
            "Content-Type": "application/json",
        },
    )
    try:
        with urllib.request.urlopen(request) as response:
            payload = json.load(response)
    except urllib.error.HTTPError as exc:
        raise SystemExit(
            f"error: GraphQL request failed: HTTP {exc.code}: "
            f"{exc.read().decode(errors='replace')[:500]}"
        ) from exc
    if payload.get("errors"):
        raise SystemExit(
            "error: GraphQL errors: " + json.dumps(payload["errors"])[:1000]
        )
    return payload["data"]


def variants(token_value: str, channel: str, name: str) -> list[dict]:
    # GraphQL includes hidden and yanked variants omitted from public repodata.
    # The API's page parameter is zero-based; page 1 is past a one-page result.
    result: list[dict] = []
    page = 0
    while True:
        data = graphql(
            token_value,
            VARIANTS,
            {"channel": channel, "name": name, "limit": PAGE_SIZE, "page": page},
        )
        package = data["package"]
        if package is None:
            return result
        page_result = package["variants"]
        result.extend(page_result["page"])
        if page + 1 >= page_result["pages"]:
            return result
        page += 1


def compute_stale(
    manifest: list[dict], variants_by_name: dict[str, list[dict]]
) -> list[dict]:
    """Return the variants superseded by the packages in the manifest.

    Only names in the manifest are eligible. Within one (name, version,
    platform), keep the manifest filenames and delete every other variant.
    Variants that are already yanked are left alone; this pass is for builds
    that a publish replaced.
    """
    keep: dict[tuple[str, str, str], set[str]] = {}
    for entry in manifest:
        key = (entry["name"], entry["version"], entry["subdir"])
        keep.setdefault(key, set()).add(entry["filename"])
    items: list[dict] = []
    for (name, version, platform), filenames in sorted(keep.items()):
        for variant in variants_by_name.get(name, []):
            if variant["platform"] != platform:
                continue
            # Compatibility packages can pin older versions exactly.
            if name != MANIFEST_PACKAGE and variant["version"] != version:
                continue
            if variant["filename"] in filenames:
                continue
            if variant["yankedReason"] is not None:
                continue
            items.append(
                {
                    "name": name,
                    "version": version,
                    "subdir": platform,
                    "filename": variant["filename"],
                }
            )
    items.sort(
        key=lambda item: (
            item["name"],
            item["version"],
            item["subdir"],
            item["filename"],
        )
    )
    return items


def batches(items: list[dict], size: int = BATCH_SIZE):
    for index in range(0, len(items), size):
        yield items[index : index + size]


def inputs(items: list[dict]) -> list[dict]:
    return [{"subdir": item["subdir"], "filename": item["filename"]} for item in items]


def delete(token_value: str, channel: str, items: list[dict]) -> None:
    for batch in batches(items):
        data = graphql(
            token_value,
            DELETE,
            {"channel": channel, "entries": inputs(batch)},
        )
        if data["batchDeletePackageVariants"] is not True:
            raise SystemExit("error: delete mutation returned false")


def write_summary(title: str, items: list[dict], kept: int) -> None:
    path = os.environ.get("GITHUB_STEP_SUMMARY")
    if not path:
        return
    lines = [
        f"## {title}",
        "",
        f"- Kept variants: {kept}",
        f"- Deleted: {len(items)}",
        "",
    ]
    if items:
        lines += [
            "| Package | Version | Platform | Filename |",
            "| --- | --- | --- | --- |",
        ]
        for item in items:
            lines.append(
                f"| `{item['name']}` | `{item['version']}` | "
                f"`{item['subdir']}` | `{item['filename']}` |"
            )
    with open(path, "a", encoding="utf-8") as stream:
        stream.write("\n".join(lines) + "\n")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--channel", required=True)
    parser.add_argument("--manifest", type=Path, required=True)
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()

    token_value = token()
    manifest = json.loads(args.manifest.read_text())["packages"]
    names = sorted({entry["name"] for entry in manifest})
    variants_by_name = {
        name: variants(token_value, args.channel, name) for name in names
    }
    items = compute_stale(manifest, variants_by_name)
    write_summary("Channel cleanup", items, kept=len(manifest))
    print(json.dumps({"count": len(items), "items": items}, indent=2))
    if not args.dry_run:
        delete(token_value, args.channel, items)


if __name__ == "__main__":
    main()
