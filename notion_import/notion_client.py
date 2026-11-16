"""Minimal Notion API client for the notion-meeting-import skill. Standard library only.

Every endpoint, header and limit used here was checked against developers.notion.com
on 2026-11-16 (API version 2026-03-11):

  POST  /v1/pages                        reference/post-page
        parent: {"type": "data_source_id", "data_source_id": "..."}; children: max 100 blocks
  PATCH /v1/blocks/{block_id}/children   reference/patch-block-children
        max 100 children per request, up to two levels of nesting,
        returns the newly created first-level children (with ids)
  GET   /v1/blocks/{block_id}/children   reference/get-block-children (first level only, paginated)
  GET   /v1/data_sources/{id}            reference/retrieve-a-data-source
  Tabs (reference/block): a "tab" block whose direct children are paragraph blocks; each
        paragraph's rich_text is the tab label, its icon the tab icon, its children the content.
  Limits (reference/request-limits): rich text content 2000 characters, arrays 100
        elements, 1000 blocks and 500KB per request; HTTP 429/529 carry Retry-After (seconds).

Nothing else in the Notion API is used. Do not add endpoints without checking the docs.
"""
import json
import time
import urllib.error
import urllib.request
from typing import Any, Dict, List, Optional

API_ROOT = "https://api.notion.com"
NOTION_VERSION = "2026-03-11"
MAX_CHILDREN_PER_REQUEST = 100
MAX_BLOCKS_PER_REQUEST = 1000
MAX_TEXT_CHARS = 2000


class NotionError(Exception):
    pass


class NotionClient:
    def __init__(self, token: str):
        if not token:
            raise NotionError("NOTION_TOKEN is empty. Fill it in in .env.")
        self._token = token

    def _request(self, method: str, path: str, body: Optional[dict] = None) -> dict:
        data = json.dumps(body).encode("utf-8") if body is not None else None
        for attempt in range(6):
            request = urllib.request.Request(API_ROOT + path, data=data, method=method, headers={
                "Authorization": "Bearer " + self._token,
                "Notion-Version": NOTION_VERSION,
                "Content-Type": "application/json",
            })
            try:
                with urllib.request.urlopen(request, timeout=60) as response:
                    return json.loads(response.read().decode("utf-8"))
            except urllib.error.HTTPError as error:
                detail = error.read().decode("utf-8", "replace")
                if error.code in (429, 529) and attempt < 5:
                    time.sleep(int(error.headers.get("Retry-After") or 2))
                    continue
                raise NotionError("Notion %s %s failed with HTTP %s: %s" % (method, path, error.code, detail))
        raise NotionError("Notion %s %s kept being rate limited." % (method, path))

    def retrieve_data_source(self, data_source_id: str) -> dict:
        return self._request("GET", "/v1/data_sources/" + data_source_id)

    def create_page(self, data_source_id: str, properties: dict, children: List[dict]) -> dict:
        return self._request("POST", "/v1/pages", {
            "parent": {"type": "data_source_id", "data_source_id": data_source_id},
            "properties": properties,
            "children": children,
        })

    def list_children(self, block_id: str) -> List[dict]:
        """First-level children of a block, in order."""
        results: List[dict] = []
        cursor = None
        while True:
            path = "/v1/blocks/%s/children?page_size=100" % block_id
            if cursor:
                path += "&start_cursor=" + cursor
            response = self._request("GET", path)
            results.extend(response.get("results", []))
            if not response.get("has_more"):
                return results
            cursor = response.get("next_cursor")

    def append_children(self, block_id: str, children: List[dict]) -> List[dict]:
        """Appends blocks in order, split to respect the per-request limits. Returns the created first-level blocks."""
        created: List[dict] = []
        for batch in _batches(children):
            response = self._request("PATCH", "/v1/blocks/%s/children" % block_id, {"children": batch})
            created.extend(response.get("results", []))
        return created


def _count_blocks(block: dict) -> int:
    inner = block.get(block["type"], {}).get("children", [])
    return 1 + sum(_count_blocks(child) for child in inner)


def _batches(blocks: List[dict]) -> List[List[dict]]:
    batches: List[List[dict]] = []
    current: List[dict] = []
    total = 0
    for block in blocks:
        size = _count_blocks(block)
        if current and (len(current) >= MAX_CHILDREN_PER_REQUEST or total + size > MAX_BLOCKS_PER_REQUEST):
            batches.append(current)
            current, total = [], 0
        current.append(block)
        total += size
    if current:
        batches.append(current)
    return batches


# --- Block and property builders (shapes from reference/block and reference/page-property-values) ---

def rich_text(text: str) -> List[dict]:
    """Plain text as rich text objects of at most 2000 characters each."""
    pieces = [text[i:i + MAX_TEXT_CHARS] for i in range(0, len(text), MAX_TEXT_CHARS)] or [""]
    if len(pieces) > 100:
        raise NotionError("Text is too long for one block; split it into several blocks first.")
    return [{"type": "text", "text": {"content": piece}} for piece in pieces]


def block(kind: str, text: str, children: Optional[List[dict]] = None, **extra: Any) -> dict:
    """kind: heading_1, heading_2, heading_3, toggle, to_do, bulleted_list_item or paragraph."""
    body: Dict[str, Any] = {"rich_text": rich_text(text)}
    body.update(extra)
    if children:
        body["children"] = children
    return {"type": kind, kind: body}


def property_value(schema_type: str, value: str) -> dict:
    """Builds a page property value for the type the data source actually declares."""
    if schema_type == "title":
        return {"title": rich_text(value)}
    if schema_type == "rich_text":
        return {"rich_text": rich_text(value)}
    if schema_type == "select":
        return {"select": {"name": value}}
    if schema_type == "multi_select":
        return {"multi_select": [{"name": value}]}
    if schema_type == "status":
        return {"status": {"name": value}}
    if schema_type == "url":
        return {"url": value}
    raise NotionError("Property type '%s' is not handled by this client." % schema_type)
