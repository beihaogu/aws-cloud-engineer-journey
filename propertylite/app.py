import json
import os

import boto3
from flask import Flask, Response, request

app = Flask(__name__)

# Config comes from the ECS task definition (see week-12/ecs.tf).
TABLE_NAME = os.environ.get("PROPERTIES_TABLE", "Properties")
AWS_REGION = os.environ.get("AWS_REGION", "us-east-2")
APP_VERSION = os.environ.get("APP_VERSION", "dev")

_table = None


def table():
    # Created lazily so /health never depends on DynamoDB or credentials.
    global _table
    if _table is None:
        _table = boto3.resource("dynamodb", region_name=AWS_REGION).Table(TABLE_NAME)
    return _table


def as_json(payload, status=200):
    # DynamoDB returns numbers as decimal.Decimal, which json can't encode natively.
    return Response(json.dumps(payload, default=str), status=status, mimetype="application/json")


def load_properties():
    """Scan the whole Properties table, following pagination (LastEvaluatedKey)."""
    kwargs = {}
    items = []
    while True:
        resp = table().scan(**kwargs)
        items.extend(resp.get("Items", []))
        if "LastEvaluatedKey" not in resp:
            return items
        kwargs["ExclusiveStartKey"] = resp["LastEvaluatedKey"]


@app.route("/health")
def health():
    return as_json({"status": "ok", "version": APP_VERSION, "env": "prod"})


@app.route("/properties")
def list_properties():
    city = request.args.get("city")
    rows = load_properties()
    if city:  # same case-insensitive match as the CSV version
        rows = [r for r in rows if r.get("L_City", "").lower() == city.lower()]
    rows.sort(key=lambda r: r["L_ListingID"])
    return as_json(rows[:50])


@app.route("/properties/<listing_id>")
def get_property(listing_id):
    item = table().get_item(Key={"L_ListingID": listing_id}).get("Item")
    if not item:
        return as_json({"error": "not found"}, 404)
    return as_json(item)


if __name__ == "__main__":
    app.run(host="0.0.0.0", port=8080)
