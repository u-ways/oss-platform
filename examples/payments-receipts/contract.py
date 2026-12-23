"""A deliberately small AsyncAPI 3 profile shared by publication, publisher and worker."""

import json
from pathlib import Path
import re
import sys

DOCUMENT = Path(__file__).with_name("asyncapi.yaml")
SUBJECT = "payments.receipt.requested.v1"


def decode(raw: bytes) -> dict:
    def unique(pairs):
        result = dict(pairs)
        if len(result) != len(pairs):
            raise ValueError("duplicate key")
        return result

    return json.loads(raw.decode("utf-8"), object_pairs_hook=unique)


def fields(obj, *names):
    if not isinstance(obj, dict) or obj.keys() != set(names):
        raise ValueError("unexpected fields")


def validate(payload, schema):
    fields(payload, *schema["required"])
    for name, prop in schema["properties"].items():
        if not isinstance(payload[name], str) or not re.fullmatch(prop["pattern"], payload[name]):
            raise ValueError("invalid synthetic identifier")


def request(request_id: str) -> dict:
    return {"requestId": request_id, "paymentId": "payment-" + request_id.removeprefix("receipt-")}


def message(document: dict) -> dict:
    return document["channels"]["receipts"]["messages"]["ReceiptRequested"]


def description(value):
    if not isinstance(value, str) or not 0 < len(value) <= 512:
        raise ValueError("expected a short description")


def load(path: Path = DOCUMENT) -> dict:
    # JSON is a YAML subset. Accept just this local shape, including two exact
    # references. Nothing in the file is interpreted as a path or a URL.
    with path.open("rb") as source:
        raw = source.read(8193)
    if len(raw) > 8192:
        raise ValueError("receipt contract is too large")
    document = decode(raw)
    fields(document, "asyncapi", "info", "channels", "operations")
    info = document["info"]
    fields(info, "title", "version", "description")
    description(info["description"])
    if document["asyncapi"] != "3.0.0" or info["title"] != "Payment receipts":
        raise ValueError("expected Payment receipts in AsyncAPI 3.0.0")
    if not isinstance(info["version"], str) or not re.fullmatch(r"1\.[0-9]+\.[0-9]+", info["version"]):
        raise ValueError("expected a version for the v1 channel")
    if document["operations"] != {
        "requestReceipt": {
            "action": "send",
            "channel": {"$ref": "#/channels/receipts"},
            "messages": [{"$ref": "#/channels/receipts/messages/ReceiptRequested"}],
        }
    }:
        raise ValueError("expected a local send operation")
    fields(document["channels"], "receipts")
    channel = document["channels"]["receipts"]
    fields(channel, "address", "messages")
    fields(channel["messages"], "ReceiptRequested")
    msg = message(document)
    fields(msg, "name", "contentType", "payload", "examples")
    if channel["address"] != SUBJECT or msg["name"] != "ReceiptRequested" or msg["contentType"] != "application/json":
        raise ValueError("invalid receipt channel or message")
    schema = msg["payload"]
    fields(schema, "type", "additionalProperties", "required", "properties")
    if schema["type"] != "object" or schema["additionalProperties"] is not False or schema["required"] != ["requestId", "paymentId"]:
        raise ValueError("expected a closed receipt object")
    fields(schema["properties"], *schema["required"])
    for prop in schema["properties"].values():
        fields(prop, "type", "pattern", "description")
        description(prop["description"])
        # Only bounded, anchored synthetic identifiers, never arbitrary regexps.
        pattern = prop["pattern"]
        if prop["type"] != "string" or not isinstance(pattern, str) or not re.fullmatch(r"\^[a-z]+-\[0-9a-f\]\{16\}\$", pattern):
            raise ValueError("invalid identifier schema")
    validate(request("receipt-" + "0" * 16), schema)
    if not isinstance(msg["examples"], list) or len(msg["examples"]) != 1:
        raise ValueError("expected one receipt example")
    example = msg["examples"][0]
    fields(example, "payload")
    validate(example["payload"], schema)
    return document


if __name__ == "__main__":
    if len(sys.argv) > 2:
        sys.exit("expected one receipt contract")
    try:
        load(Path(sys.argv[1]) if len(sys.argv) > 1 else DOCUMENT)
    except (OSError, ValueError, RecursionError) as error:
        sys.exit(f"invalid receipt contract ({type(error).__name__})")
