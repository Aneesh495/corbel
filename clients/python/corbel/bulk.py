import json
from typing import Any, Dict, Iterable, List, Optional

class StreamingBulkIndexer:
    """Helper formatting and batching document records into Elasticsearch-compatible NDJSON streams."""

    def __init__(self, chunk_size: int = 500) -> None:
        self.chunk_size = chunk_size

    def chunk(self, items: Iterable[Any], batch_size: Optional[int] = None) -> Iterable[List[Any]]:
        """Yields successive slices of [items] of length [batch_size]."""
        size = self.chunk_size if batch_size is None else batch_size
        if isinstance(size, bool) or not isinstance(size, int) or size < 1:
            raise ValueError("batch size must be a positive integer")
        batch: List[Any] = []
        for item in items:
            batch.append(item)
            if len(batch) >= size:
                yield batch
                batch = []
        if batch:
            yield batch

    def format_ndjson(self, actions: Iterable[Dict[str, Any]]) -> str:
        """Serializes action dictionaries into two-line NDJSON format for the _bulk API."""
        lines: List[str] = []
        for item in actions:
            if not isinstance(item, dict):
                raise ValueError("bulk action must be a JSON object")
            op_type = item.get("_op_type", item.get("action", "index"))
            if op_type not in ("index", "create", "delete"):
                raise ValueError(f"unsupported bulk action: {op_type!r}")
            index_name = item.get("_index", item.get("index"))
            doc_id = item.get("_id")
            if doc_id is None:
                doc_id = item.get("id")
            if op_type == "delete" and (doc_id is None or str(doc_id) == ""):
                raise ValueError("bulk delete requires a document ID")
            if doc_id is not None and str(doc_id) == "":
                raise ValueError("document ID must not be empty")

            if not isinstance(index_name, str) or not index_name.strip():
                raise ValueError("bulk action requires a nonempty index name")

            meta: Dict[str, Any] = {"_index": index_name}
            if doc_id is not None: meta["_id"] = str(doc_id)

            lines.append(json.dumps({op_type: meta}, allow_nan=False))
            if op_type != "delete":
                source = item.get("_source")
                if source is None:
                    source = item.get("document")
                if source is None:
                    source = {}
                if not isinstance(source, dict):
                    raise ValueError("bulk document must be a JSON object")
                lines.append(json.dumps(source, allow_nan=False))

        return "\n".join(lines) + "\n" if lines else ""
