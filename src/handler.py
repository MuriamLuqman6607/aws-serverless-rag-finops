import datetime
import json
import os
import time
import uuid
import boto3
from botocore.exceptions import ClientError

REGION = os.environ.get("AWS_REGION_NAME", "us-east-1")
KB_ID = os.environ["KNOWLEDGE_BASE_ID"]
MODEL_ARN = os.environ["MODEL_ARN"]
GUARDRAIL_ID = os.environ["GUARDRAIL_ID"]
GUARDRAIL_VERSION = os.environ.get("GUARDRAIL_VERSION", "DRAFT")
FINOPS_BUCKET = os.environ["FINOPS_BUCKET"]

bedrock_agent_rt = boto3.client("bedrock-agent-runtime", region_name=REGION)
bedrock_rt = boto3.client("bedrock-runtime", region_name=REGION)
s3 = boto3.client("s3", region_name=REGION)

# Approximate pricing per 1M tokens for Amazon Nova Micro (USD)
INPUT_RATE_PER_1M = 0.035
OUTPUT_RATE_PER_1M = 0.14


def _log_finops(record: dict) -> None:
    key = f"logs/run_{datetime.datetime.now(datetime.timezone.utc).strftime('%Y%m%d_%H%M%S')}_{uuid.uuid4().hex[:6]}.json"
    s3.put_object(
        Bucket=FINOPS_BUCKET,
        Key=key,
        Body=(json.dumps(record) + "\n").encode("utf-8"),
        ContentType="application/json",
    )


def lambda_handler(event, context):
    start = time.perf_counter()
    user_id = event.get("user_id", "demo_user")
    prompt = event.get("prompt", "")

    if not prompt:
        return {"statusCode": 400, "body": json.dumps({"error": "Missing 'prompt'"})}

    # 1. Pre-check input with Bedrock Guardrail
    guard_in = bedrock_rt.apply_guardrail(
        guardrailIdentifier=GUARDRAIL_ID,
        guardrailVersion=GUARDRAIL_VERSION,
        source="INPUT",
        content=[{"text": {"text": prompt}}],
    )
    latency_ms = int((time.perf_counter() - start) * 1000)

    if guard_in.get("action") == "GUARDRAIL_INTERVENED":
        blocked_msg = (
            guard_in.get("outputs", [{}])[0].get("text")
            or "Blocked by Bedrock Guardrail."
        )
        record = {
            "timestamp": datetime.datetime.now(datetime.timezone.utc).isoformat(),
            "user_id": user_id,
            "model_id": MODEL_ARN.split("/")[-1],
            "input_tokens": len(prompt) // 4,
            "output_tokens": 0,
            "cost_usd": 0.0,
            "latency_ms": latency_ms,
            "guardrail_action": "GUARDRAIL_INTERVENED",
        }
        _log_finops(record)
        return {"statusCode": 403, "body": json.dumps({"blocked": True, "reason": blocked_msg, "finops": record})}

    # 2. Query Bedrock Knowledge Base (RAG) with Guardrail attached
    try:
        resp = bedrock_agent_rt.retrieve_and_generate(
            input={"text": prompt},
            retrieveAndGenerateConfiguration={
                "type": "KNOWLEDGE_BASE",
                "knowledgeBaseConfiguration": {
                    "knowledgeBaseId": KB_ID,
                    "modelArn": MODEL_ARN,
                    "generationConfiguration": {
                        "guardrailConfiguration": {
                            "guardrailId": GUARDRAIL_ID,
                            "guardrailVersion": GUARDRAIL_VERSION,
                        }
                    },
                },
            },
        )
    except ClientError as exc:
        return {"statusCode": 502, "body": json.dumps({"error": str(exc)})}

    latency_ms = int((time.perf_counter() - start) * 1000)
    answer_text = resp.get("output", {}).get("text", "")

    # Estimate tokens from character length if metadata counts aren't returned directly
    est_in_tokens = max(1, len(prompt) // 4)
    est_out_tokens = max(1, len(answer_text) // 4)
    cost_usd = round(
        (est_in_tokens / 1_000_000) * INPUT_RATE_PER_1M
        + (est_out_tokens / 1_000_000) * OUTPUT_RATE_PER_1M,
        8,
    )

    citations = []
    for c in resp.get("citations", []):
        for ref in c.get("retrievedReferences", []):
            uri = ref.get("location", {}).get("s3Location", {}).get("uri")
            if uri and uri not in citations:
                citations.append(uri)

    record = {
        "timestamp": datetime.datetime.now(datetime.timezone.utc).isoformat(),
        "user_id": user_id,
        "model_id": MODEL_ARN.split("/")[-1],
        "input_tokens": est_in_tokens,
        "output_tokens": est_out_tokens,
        "cost_usd": cost_usd,
        "latency_ms": latency_ms,
        "guardrail_action": resp.get("guardrailAction", "NONE"),
    }
    _log_finops(record)

    return {
        "statusCode": 200,
        "body": json.dumps(
            {
                "answer": answer_text,
                "citations": citations,
                "finops": record,
            }
        ),
    }