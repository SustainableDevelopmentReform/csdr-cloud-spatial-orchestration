#!/usr/bin/env python3
"""Minimal, dependency-free client for the Spatial Data Framework (SDF) REST API.

Standard library only (urllib). Python 3.11+.

Configuration (environment):
    SDF_BASE_URL   deployment origin, default https://data.dev.sd17.org (the reference deployment)
    SDF_API_KEY    optional API key, sent as x-api-key. Server-side use only; never ship it to a browser.
    SDF_ACTIVE_ORGANIZATION_ID  optional, sent as x-sdf-active-organization-id

Usage as a library:
    from sdf_client import SDFClient
    client = SDFClient.from_env()
    for product in client.iter_products():
        print(product["id"], product["name"])

Usage as a script:
    python3 -I examples/downstream/sdf_client.py --demo
    python3 -I examples/downstream/sdf_client.py --demo --product <product-id>
"""

from __future__ import annotations

import argparse
import email.utils
import hashlib
import json
import os
import random
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from collections.abc import Iterable, Iterator
from typing import Any

DEFAULT_BASE_URL = "https://data.dev.sd17.org"
API_PREFIX = "/api/v0"
RETRYABLE_STATUS = {408, 429, 500, 502, 503, 504}
USER_AGENT = "sdf-client-example/0.1 (+python-urllib)"


class SDFError(Exception):
    """A non-2xx response (after retries) or a malformed envelope."""

    def __init__(
        self,
        status: int | None,
        message: str,
        description: str | None = None,
        issues: list[dict[str, Any]] | None = None,
        url: str | None = None,
    ) -> None:
        self.status = status
        self.message = message
        self.description = description
        self.issues = issues or []
        self.url = url
        detail = f" ({description})" if description else ""
        if issues:
            detail += " issues=" + json.dumps(issues)
        super().__init__(f"HTTP {status} {message}{detail} [{url}]")


class SDFClient:
    def __init__(
        self,
        base_url: str = DEFAULT_BASE_URL,
        api_key: str | None = None,
        organization_id: str | None = None,
        timeout: float = 60.0,
        max_attempts: int = 4,
        retry_budget: float = 30.0,
    ) -> None:
        self.base_url = base_url.rstrip("/")
        self.api_key = api_key or None
        self.organization_id = organization_id or None
        self.timeout = timeout
        self.max_attempts = max_attempts
        self.retry_budget = retry_budget

    @classmethod
    def from_env(cls, **overrides: Any) -> "SDFClient":
        settings: dict[str, Any] = {
            "base_url": os.environ.get("SDF_BASE_URL", "").strip() or DEFAULT_BASE_URL,
            "api_key": os.environ.get("SDF_API_KEY", "").strip() or None,
            "organization_id": os.environ.get("SDF_ACTIVE_ORGANIZATION_ID", "").strip() or None,
        }
        settings.update({k: v for k, v in overrides.items() if v is not None})
        return cls(**settings)

    # ------------------------------------------------------------------ transport

    def _url(self, path: str, params: dict[str, Any] | None) -> str:
        url = f"{self.base_url}{API_PREFIX}{path}"
        if params:
            clean = {k: v for k, v in params.items() if v is not None and v != []}
            if clean:
                # doseq=True turns lists into repeated keys: indicatorId=a&indicatorId=b
                url += "?" + urllib.parse.urlencode(clean, doseq=True)
        return url

    def _headers(self, accept: str) -> dict[str, str]:
        headers = {"Accept": accept, "User-Agent": USER_AGENT}
        if self.api_key:
            headers["x-api-key"] = self.api_key
        if self.organization_id:
            headers["x-sdf-active-organization-id"] = self.organization_id
        return headers

    @staticmethod
    def _retry_after_seconds(value: str | None) -> float | None:
        if not value:
            return None
        value = value.strip()
        if value.isdigit():
            return float(value)
        try:
            when = email.utils.parsedate_to_datetime(value)
        except (TypeError, ValueError):
            return None
        return max(0.0, when.timestamp() - time.time())

    def _request(self, path: str, params: dict[str, Any] | None, accept: str) -> bytes:
        url = self._url(path, params)
        started = time.monotonic()
        attempt = 0
        while True:
            attempt += 1
            request = urllib.request.Request(url, headers=self._headers(accept), method="GET")
            retry_after: float | None = None
            try:
                with urllib.request.urlopen(request, timeout=self.timeout) as response:
                    return response.read()
            except urllib.error.HTTPError as exc:
                body = exc.read()
                if exc.code not in RETRYABLE_STATUS:
                    raise self._error_from_body(exc.code, body, url) from None
                retry_after = self._retry_after_seconds(exc.headers.get("Retry-After"))
                last_error: Exception = self._error_from_body(exc.code, body, url)
            except (urllib.error.URLError, TimeoutError, ConnectionError) as exc:
                last_error = SDFError(None, f"network error: {exc}", url=url)

            # Exponential backoff with full jitter, capped; Retry-After wins when present.
            delay = retry_after if retry_after is not None else random.uniform(0, min(8.0, 0.5 * 2 ** (attempt - 1)))
            elapsed = time.monotonic() - started
            if attempt >= self.max_attempts or elapsed + delay > self.retry_budget:
                raise last_error
            time.sleep(delay)

    @staticmethod
    def _error_from_body(status: int, body: bytes, url: str) -> SDFError:
        try:
            payload = json.loads(body)
        except (ValueError, UnicodeDecodeError):
            return SDFError(status, body[:200].decode("utf-8", "replace"), url=url)
        data = payload.get("data") if isinstance(payload, dict) else None
        issues = data.get("issues") if isinstance(data, dict) else None
        return SDFError(
            status,
            str(payload.get("message", "")),
            payload.get("description"),
            issues,
            url,
        )

    def get(self, path: str, params: dict[str, Any] | None = None) -> Any:
        """GET a JSON endpoint and return the envelope's `data` member."""
        body = self._request(path, params, "application/json")
        payload = json.loads(body)
        if not isinstance(payload, dict) or "data" not in payload:
            raise SDFError(None, "response is not a {statusCode, message, data} envelope", url=path)
        return payload["data"]

    def get_bytes(self, path: str, params: dict[str, Any] | None = None, accept: str = "*/*") -> bytes:
        return self._request(path, params, accept)

    def iter_pages(self, path: str, params: dict[str, Any] | None = None, size: int = 100) -> Iterator[dict[str, Any]]:
        """Yield every item of a paginated list endpoint, looping on pageCount.

        The server's default order (createdAt desc) is not unique for bulk-inserted rows, so
        unsorted pages can repeat and skip items. Sort by name unless the caller chose a sort,
        drop repeats, and fail loudly if the unique count does not match totalCount.
        """
        query = {"sort": "name", "order": "asc", **(params or {})}
        seen: set[str] = set()
        total = 0
        page = 1
        while True:
            data = self.get(path, {**query, "page": page, "size": size})
            total = int(data.get("totalCount") or 0)
            for item in data["data"]:
                key = item.get("id")
                if key in seen:
                    continue
                seen.add(key)
                yield item
            if page >= int(data.get("pageCount") or 0):
                break
            page += 1
        if len(seen) != total:
            raise SDFError(None, f"pagination returned {len(seen)} unique items but totalCount is {total}", url=path)

    # ------------------------------------------------------------------ resources

    def iter_products(self, **filters: Any) -> Iterator[dict[str, Any]]:
        """Filters: datasetId, geometriesId, indicatorId, productIds, search, hasRun, ..."""
        return self.iter_pages("/product", filters)

    def get_product(self, product_id: str) -> dict[str, Any]:
        return self.get(f"/product/{urllib.parse.quote(product_id, safe='')}")

    def resolve_main_run(self, product_id: str) -> dict[str, Any]:
        """Return a compact, citable summary of a product's current (main) run."""
        product = self.get_product(product_id)
        run = product.get("mainRun")
        if not product.get("mainRunId") or not run:
            raise SDFError(None, f"product {product_id} has no main run")
        provenance = run.get("provenanceJson") or {}
        geometries_run = run.get("geometriesRun") or {}
        summary = run.get("outputSummary") or {}
        # Consistency checks worth making before joining anything.
        if provenance.get("geometriesRunId") and provenance["geometriesRunId"] != geometries_run.get("id"):
            raise SDFError(None, f"product {product_id}: provenance geometriesRunId disagrees with mainRun.geometriesRun.id")
        return {
            "productId": product["id"],
            "productName": product["name"],
            "visibility": product.get("visibility"),
            "productRunId": run["id"],
            "datasetRunId": (run.get("datasetRun") or {}).get("id"),
            "geometriesId": (product.get("geometries") or {}).get("id"),
            "geometriesRunId": geometries_run.get("id"),
            "timePoints": summary.get("timePoints") or [],
            "outputCount": summary.get("outputCount"),
            "indicators": [
                {
                    "id": (i.get("indicator") or {}).get("id"),
                    "name": (i.get("indicator") or {}).get("name"),
                    "unit": (i.get("indicator") or {}).get("unit"),
                }
                for i in summary.get("indicators") or []
            ],
            "dataUrl": run.get("dataUrl"),
            "provenanceUrl": run.get("provenanceUrl"),
            "imageTag": run.get("imageTag"),
            "imageCode": run.get("imageCode"),
            "workflowDag": run.get("workflowDag") or provenance.get("workflowDag"),
            "consolePath": f"/console/product/run/{run['id']}",
        }

    def export_product_outputs(
        self,
        product_run_id: str,
        indicator_ids: Iterable[str] | str | None = None,
        geometry_output_ids: Iterable[str] | str | None = None,
        time_points: Iterable[str] | str | None = None,
    ) -> list[dict[str, Any]]:
        """Flat, unpaginated values. Filter server-side: unfiltered exports can be large."""
        params = {
            "indicatorId": _as_list(indicator_ids),
            "geometryOutputId": _as_list(geometry_output_ids),
            "timePoint": _as_list(time_points),
        }
        return self.get(f"/product-run/{urllib.parse.quote(product_run_id, safe='')}/outputs/export", params)["data"]

    def iter_geometry_outputs(self, geometries_run_id: str, size: int = 100, **filters: Any) -> Iterator[dict[str, Any]]:
        """Attributes only (id, name, properties); no geometry. Paginated."""
        return self.iter_pages(f"/geometries-run/{urllib.parse.quote(geometries_run_id, safe='')}/outputs", filters, size)

    def export_geometries(self, geometries_run_id: str, geometry_output_ids: Iterable[str] | str | None = None) -> list[dict[str, Any]]:
        """Unpaginated [{id, name, properties, geometry}] with GeoJSON geometry. Filter for anything large."""
        params = {"geometryOutputIds": _as_list(geometry_output_ids)}
        return self.get(f"/geometries-run/{urllib.parse.quote(geometries_run_id, safe='')}/outputs/export", params)["data"]

    def geometry_tile(self, geometries_run_id: str, z: int, x: int, y: int) -> bytes:
        """One Mapbox Vector Tile (binary)."""
        path = f"/geometries-run/{urllib.parse.quote(geometries_run_id, safe='')}/outputs/mvt/{z}/{x}/{y}"
        return self.get_bytes(path, accept="application/vnd.mapbox-vector-tile")

    def list_indicators(self, type_: str = "all") -> list[dict[str, Any]]:
        return list(self.iter_pages("/indicator", {"type": type_}, size=100))


def _as_list(value: Iterable[str] | str | None) -> list[str]:
    if value is None:
        return []
    if isinstance(value, str):
        return [value]
    return list(value)


def run_fingerprint(products: Iterable[dict[str, Any]]) -> str:
    """Stable short hash of the (productId, mainRunId) set. Changes when any main run moves."""
    basis = "|".join(sorted(f"{p['id']}:{p['mainRunId']}" for p in products))
    return hashlib.sha256(basis.encode()).hexdigest()[:24]


def s3_to_https(s3_url: str) -> str:
    """s3://bucket/key -> https://bucket.s3.amazonaws.com/key (works for public-read buckets)."""
    parsed = urllib.parse.urlparse(s3_url)
    if parsed.scheme != "s3":
        return s3_url
    return f"https://{parsed.netloc}.s3.amazonaws.com{parsed.path}"


def _demo(client: SDFClient, product_id: str | None) -> int:
    print(f"Base URL: {client.base_url}  (API key: {'set' if client.api_key else 'not set, anonymous'})")
    products = list(client.iter_products())
    print(f"\nProducts readable by this caller: {len(products)}")
    for p in products:
        print(f"  {p['id']}  {p.get('visibility', '?'):<8} mainRun={p.get('mainRunId')}  {p['name']}")
    if not products:
        print("No products. Anonymous callers only see `global` products, and only if the deployment allows anonymous access.")
        return 1
    print(f"\nRun fingerprint of this product set: {run_fingerprint(products)}")

    chosen = product_id or products[0]["id"]
    summary = client.resolve_main_run(chosen)
    print(f"\nMain run of {summary['productName']}:")
    for key in ("productId", "productRunId", "datasetRunId", "geometriesRunId", "outputCount", "timePoints", "dataUrl", "provenanceUrl", "imageCode"):
        print(f"  {key:<16} {summary[key]}")
    print(f"  {'indicators':<16} " + ", ".join(f"{i['id']} ({i['unit']})" for i in summary["indicators"]))
    print(f"  {'workflowDag':<16} {len(summary['workflowDag'] or [])} step(s)")
    print(f"  {'console':<16} {client.base_url}{summary['consolePath']}")

    first_area = next(client.iter_geometry_outputs(summary["geometriesRunId"], size=1), None)
    if first_area and summary["indicators"]:
        indicator = summary["indicators"][0]["id"]
        rows = client.export_product_outputs(summary["productRunId"], indicator_ids=indicator, geometry_output_ids=first_area["id"])
        print(f"\nValues for '{first_area['name']}' ({first_area['id']}), indicator {indicator}:")
        for row in sorted(rows, key=lambda r: r["timePoint"]):
            print(f"  {row['timePoint'][:10]}  {row['value']}")
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--demo", action="store_true", help="list products and summarise one product's main run")
    parser.add_argument("--product", help="product id to summarise (default: first listed)")
    parser.add_argument("--base-url", help="override SDF_BASE_URL")
    args = parser.parse_args(argv)
    if not args.demo:
        parser.print_help()
        return 0
    client = SDFClient.from_env(base_url=args.base_url)
    try:
        return _demo(client, args.product)
    except SDFError as exc:
        print(f"error: {exc}", file=sys.stderr)
        if exc.status in (403, 404):
            print("hint: 404 means missing or not readable by this caller (private resource); "
                  "403 'Anonymous public access is disabled' means the deployment requires a key.", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
