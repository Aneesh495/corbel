import json
import urllib.parse
import urllib.request
import urllib.error
from typing import Any, Dict, List, Optional, Union
from .bulk import StreamingBulkIndexer

class CorbelClient:
    """Official Python SDK client communicating with Corbel Search Engine cluster nodes."""

    def __init__(self, base_url: str = "http://localhost:9200", timeout: float = 30.0) -> None:
        self.base_url = base_url.rstrip("/")
        self.timeout = timeout
        self.bulk_helper = StreamingBulkIndexer()

    def _request(
        self,
        method: str,
        path: str,
        data: Optional[Union[Dict[str, Any], str]] = None,
        content_type: str = "application/json",
    ) -> Dict[str, Any]:
        body = self._request_text(method, path, data, content_type)
        return json.loads(body) if body.strip() else {}

    def _request_text(
        self,
        method: str,
        path: str,
        data: Optional[Union[Dict[str, Any], str]] = None,
        content_type: str = "application/json",
        accept: str = "application/json",
    ) -> str:
        url = f"{self.base_url}/{path.lstrip('/')}"
        encoded_data = None

        if data is not None:
            if isinstance(data, dict):
                encoded_data = json.dumps(data, allow_nan=False).encode("utf-8")
            elif isinstance(data, str):
                encoded_data = data.encode("utf-8")

        req = urllib.request.Request(
            url,
            data=encoded_data,
            headers={
                "Content-Type": content_type,
                "Accept": accept,
            },
            method=method.upper(),
        )

        try:
            with urllib.request.urlopen(req, timeout=self.timeout) as resp:
                return resp.read().decode("utf-8")
        except urllib.error.HTTPError as e:
            with e:
                err_body = e.read().decode("utf-8", errors="replace")
            try:
                err_json = json.loads(err_body)
                raise RuntimeError(f"Corbel HTTP {e.code}: {err_json}") from e
            except json.JSONDecodeError:
                raise RuntimeError(f"Corbel HTTP {e.code}: {err_body}") from e

    def ping(self) -> Dict[str, Any]:
        return self._request("GET", "/")

    def cluster_health(self) -> Dict[str, Any]:
        return self._request("GET", "/_cluster/health")

    def metrics(self) -> str:
        """Return the raw Prometheus exposition text."""
        return self._request_text("GET", "/_metrics", accept="text/plain")

    def list_indices(self) -> List[Dict[str, Any]]:
        res = self._request("GET", "/_cat/indices")
        records = res.get("indices") if isinstance(res, dict) else None
        if not isinstance(records, list) or any(not isinstance(row, dict) for row in records):
            raise ValueError("Corbel expected an indices array of statistics objects")
        return records

    def create_index(self, index: str, schema: Dict[str, Any]) -> Dict[str, Any]:
        return self._request("PUT", f"/{index}", data=schema)

    def drop_index(self, index: str) -> Dict[str, Any]:
        return self._request("DELETE", f"/{index}")

    def index(
        self,
        index: str,
        document: Dict[str, Any],
        doc_id: Optional[str] = None,
    ) -> Dict[str, Any]:
        if doc_id is not None:
            doc_id = str(doc_id)
            if not doc_id:
                raise ValueError("document ID must not be empty")
            return self._request("PUT", f"/{index}/_doc/{urllib.parse.quote(doc_id, safe='')}", data=document)
        return self._request("POST", f"/{index}/_doc", data=document)

    def delete(self, index: str, doc_id: str) -> Dict[str, Any]:
        if doc_id is None or not str(doc_id):
            raise ValueError("document ID must not be empty")
        return self._request("DELETE", f"/{index}/_doc/{urllib.parse.quote(str(doc_id), safe='')}")

    def refresh(self, index: str) -> Dict[str, Any]:
        return self._request("POST", f"/{index}/_refresh")

    def search(
        self,
        index: str,
        query: Union[str, Dict[str, Any]],
        size: int = 10,
    ) -> Dict[str, Any]:
        """Search using the HTTP endpoint's query-string syntax."""
        if not isinstance(query, str):
            raise NotImplementedError(
                "The Corbel HTTP endpoint does not support a query AST; pass a query string"
            )
        return self._request("POST", f"/{index}/_search", data={"query": query, "size": size})

    def suggest(
        self,
        index: str,
        field: str,
        prefix: str,
        size: int = 5,
        fuzzy: bool = False,
    ) -> Dict[str, Any]:
        payload = {
            "field": field,
            "prefix": prefix,
            "size": size,
            "fuzzy": fuzzy,
        }
        return self._request("POST", f"/{index}/_suggest", data=payload)

    def spellcheck(
        self,
        index: str,
        text: str,
        max_edit_distance: int = 2,
    ) -> Dict[str, Any]:
        payload = {
            "text": text,
            "max_edit_distance": max_edit_distance,
        }
        return self._request("POST", f"/{index}/_spellcheck", data=payload)

    def bulk(self, actions: List[Dict[str, Any]]) -> Dict[str, Any]:
        ndjson_body = self.bulk_helper.format_ndjson(actions)
        if not ndjson_body:
            raise ValueError("bulk requires at least one action")
        return self._request(
            "POST",
            "/_bulk",
            data=ndjson_body,
            content_type="application/x-ndjson",
        )
